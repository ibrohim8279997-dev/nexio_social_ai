import Foundation
import AVFoundation
import NexioDomain

/// Reads the first seconds of a track as mono samples so it can be measured. The file is only read.
enum AudioDecoder {
    static func features(of url: URL, maxSeconds: Double = 90, sampleRate: Double = 11025) async throws -> AudioFeatures {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw AiException(.invalidRequest, Msg.photoUnreadable()) }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: min(maxSeconds, max(duration, 1)), preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: sampleRate,
        ])
        guard reader.canAdd(output) else { throw AiException(.invalidRequest, Msg.photoUnreadable()) }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? AiException(.invalidRequest, Msg.photoUnreadable()) }
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            chunk.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            samples.append(contentsOf: chunk)
        }
        return AudioAnalysis.analyze(samples: samples, sampleRate: sampleRate, durationSeconds: duration)
    }
}

/// Records the owner's own voice. The microphone is asked for only when recording starts.
@MainActor
final class VoiceRecorder: NSObject, ObservableObject, AVAudioPlayerDelegate {
    enum State { case idle, recording, recorded, playing, denied, failed(String) }
    static let maxSeconds: TimeInterval = 300

    @Published var state = State.idle
    @Published var level: Float = 0          // 0...1 while recording
    @Published var elapsed: TimeInterval = 0

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var ticker: Task<Void, Never>?
    private(set) var fileURL: URL?

    func start() async {
        guard await AVAudioApplication.requestRecordPermission() else { state = .denied; return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString).m4a")
            let r = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000])
            r.isMeteringEnabled = true
            guard r.record(forDuration: Self.maxSeconds) else { state = .failed(""); return }
            recorder = r; fileURL = url; state = .recording; elapsed = 0
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard let self, let r = self.recorder, r.isRecording else { self?.finishIfStopped(); return }
                    r.updateMeters()
                    self.level = max(0, min(1, (r.averagePower(forChannel: 0) + 50) / 50))
                    self.elapsed = r.currentTime
                }
            }
        } catch { state = .failed(error.localizedDescription) }
    }

    private func finishIfStopped() { if case .recording = state { state = .recorded; level = 0 } }

    func stop() { ticker?.cancel(); recorder?.stop(); elapsed = recorder?.currentTime ?? elapsed; recorder = nil; level = 0; state = .recorded; deactivate() }

    func togglePlayback() {
        if case .playing = state { player?.stop(); state = .recorded; return }
        guard let url = fileURL, let p = try? AVAudioPlayer(contentsOf: url) else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        p.delegate = self; player = p
        if p.play() { state = .playing }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { Task { @MainActor in self.state = .recorded } }

    /// Throws the take away.
    func discard() {
        ticker?.cancel(); recorder?.stop(); player?.stop(); recorder = nil; player = nil
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil; state = .idle; elapsed = 0; level = 0; deactivate()
    }

    private func deactivate() { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
}
