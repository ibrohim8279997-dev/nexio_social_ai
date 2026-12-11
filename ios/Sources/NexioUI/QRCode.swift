import SwiftUI
import UIKit
import AVFoundation
import CoreImage.CIFilterBuiltins

enum QRCode {
    /// A sharp black-on-white QR image; the quiet zone is part of the picture.
    static func image(for text: String, scale: CGFloat = 8) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8); filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) else { return nil }
        let context = CIContext()
        guard let cg = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// AVCaptureSession is thread-safe for start and stop; this carries it across the actor boundary.
private final class SessionBox: @unchecked Sendable { let value = AVCaptureSession() }

/// Camera preview that reports the first QR code it reads. The camera is asked for only when this view appears.
struct QRScannerView: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    var onDenied: () -> Void

    func makeUIViewController(context: Context) -> ScannerController { ScannerController(onCode: onCode, onDenied: onDenied) }
    func updateUIViewController(_ controller: ScannerController, context: Context) {}

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        private let session = SessionBox()
        private var preview: AVCaptureVideoPreviewLayer?
        private var reported = false
        let onCode: (String) -> Void, onDenied: () -> Void

        init(onCode: @escaping (String) -> Void, onDenied: @escaping () -> Void) { self.onCode = onCode; self.onDenied = onDenied; super.init(nibName: nil, bundle: nil) }
        required init?(coder: NSCoder) { nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            Task { @MainActor in
                guard await AVCaptureDevice.requestAccess(for: .video), let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device) else { onDenied(); return }
                let output = AVCaptureMetadataOutput()
                guard session.value.canAddInput(input), session.value.canAddOutput(output) else { onDenied(); return }
                session.value.addInput(input); session.value.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: .main); output.metadataObjectTypes = [.qr]
                let layer = AVCaptureVideoPreviewLayer(session: session.value); layer.videoGravity = .resizeAspectFill
                layer.frame = view.bounds; view.layer.addSublayer(layer); preview = layer
                let box = session; Task.detached { box.value.startRunning() }
            }
        }
        override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); preview?.frame = view.bounds }
        override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); let box = session; Task.detached { box.value.stopRunning() } }

        nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue
            // The output was set up with the main queue, so this runs on the main actor.
            MainActor.assumeIsolated {
                guard !reported, let text else { return }
                reported = true; onCode(text)
            }
        }
    }
}
