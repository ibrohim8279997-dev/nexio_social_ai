import UIKit
import Vision
import CoreImage

/// Lifts the person out of a photo and throws the background away, on this phone (Apple's Vision framework; nothing is sent anywhere).
/// When several people or things are found, the largest one is kept.
enum PersonCutout {
    /// A tightly cropped picture of the person on a transparent background, or nil when no subject was found or this phone cannot do it.
    static func cutout(_ image: UIImage) async -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: cg)
            guard (try? handler.perform([request])) != nil, let result = request.results?.first, !result.allInstances.isEmpty,
                  let best = largestInstance(in: result) else { return nil }
            guard let buffer = try? result.generateMaskedImage(ofInstances: IndexSet(integer: best), from: handler, croppedToInstancesExtent: true) else { return nil }
            let context = CIContext()
            guard let out = context.createCGImage(CIImage(cvPixelBuffer: buffer), from: CIImage(cvPixelBuffer: buffer).extent) else { return nil }
            return UIImage(cgImage: out)
        }.value
    }

    /// The label of the instance that covers the most pixels.
    private static func largestInstance(in result: VNInstanceMaskObservation) -> Int? {
        let mask = result.instanceMask
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { return result.allInstances.first }
        let width = CVPixelBufferGetWidth(mask), height = CVPixelBufferGetHeight(mask), stride = CVPixelBufferGetBytesPerRow(mask)
        var counts: [UInt8: Int] = [:]
        for y in 0..<height {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width where row[x] != 0 { counts[row[x], default: 0] += 1 }
        }
        return counts.max { $0.value < $1.value }.map { Int($0.key) } ?? result.allInstances.first
    }
}
