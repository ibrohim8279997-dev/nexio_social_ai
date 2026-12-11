import Foundation

/// What can be measured from a track. The AI never hears the track: it is given these numbers and the file name.
public struct AudioFeatures: Codable, Sendable, Equatable {
    public var durationSeconds: Double
    /// Average level in dBFS (0 is the loudest possible, quieter tracks are more negative).
    public var loudnessDb: Double
    /// Spread between quiet and loud passages; a flat, steady track has a small value.
    public var dynamicRangeDb: Double
    /// nil when no steady beat was found.
    public var tempoBpm: Int?

    public init(durationSeconds: Double, loudnessDb: Double, dynamicRangeDb: Double, tempoBpm: Int?) {
        self.durationSeconds = durationSeconds; self.loudnessDb = loudnessDb; self.dynamicRangeDb = dynamicRangeDb; self.tempoBpm = tempoBpm
    }

    /// calm, medium or energetic, from the level and the beat.
    public var energy: String {
        let level = loudnessDb > -14 ? 2 : loudnessDb > -22 ? 1 : 0
        let beat = (tempoBpm ?? 0) >= 120 ? 1 : 0
        let score = level + beat
        return score >= 3 ? "energetic" : score >= 1 ? "medium" : "calm"
    }
}

public enum AudioAnalysis {
    private static let block = 128

    /// `samples` are mono, -1...1. Works on any sample rate; the first 90 seconds are enough and are what callers pass.
    public static func analyze(samples: [Float], sampleRate: Double, durationSeconds: Double) -> AudioFeatures {
        guard samples.count >= block * 8, sampleRate > 0 else {
            return AudioFeatures(durationSeconds: durationSeconds, loudnessDb: -90, dynamicRangeDb: 0, tempoBpm: nil)
        }
        // RMS per small block: a coarse loudness envelope that is also the beat signal.
        var env: [Float] = []
        env.reserveCapacity(samples.count / block)
        var i = 0
        while i + block <= samples.count {
            var sum: Float = 0
            for j in i..<(i + block) { sum += samples[j] * samples[j] }
            env.append((sum / Float(block)).squareRoot())
            i += block
        }
        let meanSquare = env.reduce(0) { $0 + $1 * $1 } / Float(env.count)
        let loudness = 20 * log10(max(meanSquare.squareRoot(), 1e-6))

        let dbs = env.map { 20 * log10(max($0, 1e-6)) }.filter { $0 > -70 }.sorted()
        let range = dbs.count > 20 ? Double(dbs[Int(Double(dbs.count) * 0.95)] - dbs[Int(Double(dbs.count) * 0.10)]) : 0

        return AudioFeatures(durationSeconds: durationSeconds, loudnessDb: Double(loudness), dynamicRangeDb: range,
                             tempoBpm: tempo(env: env, envRate: sampleRate / Double(block)))
    }

    /// Autocorrelation of the onset signal; the strongest repeat between 60 and 180 BPM, folded into 70...160.
    static func tempo(env: [Float], envRate: Double) -> Int? {
        guard env.count > 200 else { return nil }
        var onset = [Float](repeating: 0, count: env.count)
        for k in 1..<env.count { onset[k] = max(0, env[k] - env[k - 1]) }
        let mean = onset.reduce(0, +) / Float(onset.count)
        for k in 0..<onset.count { onset[k] -= mean }
        let zero = onset.reduce(0) { $0 + $1 * $1 }
        guard zero > 1e-9 else { return nil }

        let minLag = max(Int(envRate * 60 / 180), 2), maxLag = min(Int(envRate * 60 / 60), onset.count / 2)
        guard minLag < maxLag else { return nil }
        var best = 0, bestValue: Float = 0
        for lag in minLag...maxLag {
            var sum: Float = 0
            for k in lag..<onset.count { sum += onset[k] * onset[k - lag] }
            if sum > bestValue { bestValue = sum; best = lag }
        }
        // Random noise reaches about 0.1 by chance; a real beat repeats far more strongly than that.
        guard best > 0, bestValue / zero > 0.2 else { return nil }
        var bpm = 60 * envRate / Double(best)
        while bpm < 70 { bpm *= 2 }
        while bpm > 160 { bpm /= 2 }
        return Int(bpm.rounded())
    }
}

public struct MusicCandidate: Sendable, Equatable {
    public var id: Int64
    public var name: String
    public var features: AudioFeatures
    public init(id: Int64, name: String, features: AudioFeatures) { self.id = id; self.name = name; self.features = features }
}

public struct MusicChoice: Sendable, Equatable {
    public var id: Int64; public var reason: String
    public init(id: Int64, reason: String) { self.id = id; self.reason = reason }
}

/// Asks the Video agent to pick one of the owner's own tracks. The agent works from numbers and names, and says so.
public enum MusicAdvisor {
    public static let system = """
    You are the Video agent of NEXIO SOCIAL AI. You help pick background music for a short social video from the owner's own library.
    You cannot hear audio. You only see the measured numbers and file names listed; never claim to have listened. Choose the track whose \
    measured energy, tempo and length best fit the video's goal and mood, and say briefly why in the owner's language.
    """

    public static func prompt(brief: String, videoSeconds: Int, candidates: [MusicCandidate]) -> String {
        var out = "Video goal and mood:\n<brief>\n\(brief)\n</brief>\nVideo length: \(videoSeconds) seconds.\n\nTracks in the owner's library (measured, not listened to):\n"
        for c in candidates {
            let tempo = c.features.tempoBpm.map { "\($0) BPM" } ?? "no steady beat found"
            out += "- id \(c.id): \"\(c.name)\", \(Int(c.features.durationSeconds.rounded())) s, \(tempo), level \(Int(c.features.loudnessDb.rounded())) dBFS, energy \(c.features.energy)\n"
        }
        out += "\nAnswer with JSON only: {\"id\": <one id from the list>, \"reason\": \"one or two sentences\"}"
        return out
    }

    /// Only an id that was actually offered is accepted; anything else is no answer.
    public static func parse(_ text: String, allowed: Set<Int64>) -> MusicChoice? {
        guard let json = LenientJson.parse(text) as? [String: Any] else { return nil }
        let raw = json["id"]
        let id: Int64? = (raw as? NSNumber)?.int64Value ?? (raw as? String).flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) }
        guard let id, allowed.contains(id) else { return nil }
        return MusicChoice(id: id, reason: (json["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }
}
