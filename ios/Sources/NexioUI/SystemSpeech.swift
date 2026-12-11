import Foundation
import AVFoundation
import NaturalLanguage
import NexioDomain

/// Reads text aloud with the voices built into iOS: free, offline, no key and no provider. The voice is chosen from the language
/// the text is written in, so Russian text is read in Russian. The best installed voice for the language is used; more voices
/// can be added in Settings > Accessibility > Spoken Content > Voices.
struct SystemSpeechSynthesizer: LocalSpeechSynthesizer {
    func speak(text: String) async throws -> GeneratedSpeech {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw AiException(.invalidRequest, Self.noAudio) }
        let voice = try Self.voice(for: clean)
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("speech-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try await Self.render(clean, voice: voice, to: url)
        guard let bytes = try? Data(contentsOf: url), bytes.count > 1_000 else { throw AiException(.server, Self.noAudio) }
        return GeneratedSpeech(bytes: bytes, mimeType: "audio/wav")
    }

    /// The installed voice with the best quality for the language of the text. Uzbek written in Cyrillic is read with a Russian voice.
    static func voice(for text: String) throws -> AVSpeechSynthesisVoice {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let detected = recognizer.dominantLanguage?.rawValue ?? "en"
        let cyrillic = text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
        let language = detected == "uz" && cyrillic ? "ru" : detected
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language) }
        // Best quality first; among equals a male Russian voice ("Yuri") is preferred, as the presenter is usually a man's narration.
        func rank(_ v: AVSpeechSynthesisVoice) -> Int { v.quality.rawValue * 2 + (language == "ru" && v.name.contains("Yuri") ? 1 : 0) }
        if let best = voices.max(by: { rank($0) < rank($1) }) { return best }
        throw AiException(.invalidRequest, localized(
            "This phone has no voice for the language of the text (\(language)). Add one in Settings > Accessibility > Spoken Content > Voices.",
            "На этом телефоне нет голоса для языка текста (\(language)). Добавьте его в Настройки > Универсальный доступ > Устный контент > Голоса.",
            uz: "Bu telefonda matn tili (\(language)) uchun ovoz yo'q. Uni Sozlamalar > Maxsus imkoniyatlar > Og'zaki kontent > Ovozlar bo'limida qo'shing."))
    }

    /// A calmer reading than the default: a little slower and lower, with a pause at the end, so it sounds less hurried and less robotic.
    static func calm(_ utterance: AVSpeechUtterance, voice: AVSpeechSynthesisVoice) -> AVSpeechUtterance {
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
        utterance.pitchMultiplier = 0.94
        utterance.postUtteranceDelay = 0.3
        return utterance
    }

    private static var noAudio: String {
        localized("The phone's voice made no sound for this text.", "Голос телефона не произнёс этот текст.", uz: "Telefon ovozi bu matnni o'qiy olmadi.")
    }

    /// Writes the speech to a WAV file. It ends when the synthesizer sends its empty last buffer or reports it finished; a stuck
    /// synthesizer is stopped after 120 seconds.
    private static func render(_ text: String, voice: AVSpeechSynthesisVoice, to url: URL) async throws {
        let utterance = SystemSpeechSynthesizer.calm(AVSpeechUtterance(string: text), voice: voice)
        let capture = Capture(url: url)
        let synthesizer = AVSpeechSynthesizer()
        let delegate = Finisher(capture)
        synthesizer.delegate = delegate
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            capture.start(continuation)
            synthesizer.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 { capture.finish(nil); return }
                capture.append(pcm)
            }
            Task { try? await Task.sleep(for: .seconds(120)); capture.finish(AiException(.server, noAudio)) }
        }
        synthesizer.stopSpeaking(at: .immediate)
        withExtendedLifetime(delegate) {}
    }

    /// Collects the buffers of one speech into a file and resumes the caller exactly once.
    private final class Capture: @unchecked Sendable {
        private let url: URL
        private let lock = NSLock()
        private var file: AVAudioFile?
        private var continuation: CheckedContinuation<Void, Error>?
        private var failure: Error?
        private var finished = false
        init(url: URL) { self.url = url }

        func start(_ c: CheckedContinuation<Void, Error>) { lock.lock(); continuation = c; lock.unlock() }

        func append(_ buffer: AVAudioPCMBuffer) {
            lock.lock(); defer { lock.unlock() }
            guard !finished else { return }
            do {
                if file == nil { file = try AVAudioFile(forWriting: url, settings: buffer.format.settings) }
                try file?.write(from: buffer)
            } catch { failure = error }
        }

        func finish(_ error: Error?) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let wrote = file != nil
            file = nil   // closing the file completes the WAV header
            let c = continuation; continuation = nil
            let problem = error ?? failure ?? (wrote ? nil : AiException(.server, SystemSpeechSynthesizer.noAudio))
            lock.unlock()
            if let problem { c?.resume(throwing: problem) } else { c?.resume() }
        }
    }

    private final class Finisher: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        private let capture: Capture
        init(_ capture: Capture) { self.capture = capture }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { capture.finish(nil) }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { capture.finish(nil) }
    }
}

/// Plays the phone's free voice out loud, so the owner can hear on this phone exactly what will be added to a video.
enum VoiceCheck {
    nonisolated(unsafe) private static let synthesizer = AVSpeechSynthesizer()

    /// Starts speaking `text` and returns what is speaking it ("Milena, basic quality"); throws when the phone has no voice for the language.
    static func play(_ text: String) throws -> String {
        let voice = try SystemSpeechSynthesizer.voice(for: text)
        let utterance = SystemSpeechSynthesizer.calm(AVSpeechUtterance(string: text), voice: voice)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio); try? session.setActive(true)
        synthesizer.stopSpeaking(at: .immediate)
        synthesizer.speak(utterance)
        let quality: String
        switch voice.quality {
        case .premium: quality = localized("premium quality", "премиум качество", uz: "premium sifat")
        case .enhanced: quality = localized("enhanced quality", "улучшенное качество", uz: "yaxshilangan sifat")
        default: quality = localized("basic quality, it sounds robotic: download a Premium or Enhanced Russian voice (Yuri) in Settings > Accessibility > Spoken Content > Voices > Русский", "базовое качество, звучит роботом: скачайте голос Premium или Enhanced (Yuri) в Настройки > Универсальный доступ > Устный контент > Голоса > Русский", uz: "oddiy sifat, robotdek eshitiladi: Sozlamalar > Maxsus imkoniyatlar > Og'zaki kontent > Ovozlar > Русский bo'limidan Premium yoki Enhanced (Yuri) ovozini yuklab oling")
        }
        return "\(voice.name), \(quality)"
    }
}
