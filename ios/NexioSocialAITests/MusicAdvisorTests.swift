import Testing
import Foundation
import NexioDomain

struct MusicAdvisorTests {
    /// A click on every beat over silence, at a given tempo.
    private func clicks(bpm: Double, seconds: Double = 30, rate: Double = 11025) -> [Float] {
        var s = [Float](repeating: 0, count: Int(seconds * rate))
        let step = rate * 60 / bpm
        var t = 0.0
        while Int(t) + 200 < s.count { for k in 0..<200 { s[Int(t) + k] = 0.8 * sin(Float(k) * 0.4) * Float(1 - Double(k) / 200) }; t += step }
        return s
    }

    @Test(arguments: [90.0, 120.0, 140.0])
    func aSteadyBeatIsFoundWithinAFewBpm(_ bpm: Double) {
        let f = AudioAnalysis.analyze(samples: clicks(bpm: bpm), sampleRate: 11025, durationSeconds: 30)
        let found = Double(f.tempoBpm ?? 0)
        #expect(abs(found - bpm) <= 4, "found \(found) for \(bpm)")
    }

    @Test func noiseHasNoSteadyBeatAndSilenceIsVeryQuiet() {
        var generator = SystemRandomNumberGenerator()
        for trial in 0..<25 {   // many different noises: a chance beat must not appear in any of them
            let noise = (0..<(11025 * 20)).map { _ in Float.random(in: -0.3...0.3, using: &generator) }
            #expect(AudioAnalysis.analyze(samples: noise, sampleRate: 11025, durationSeconds: 20).tempoBpm == nil, "noise \(trial)")
        }
        let quiet = AudioAnalysis.analyze(samples: [Float](repeating: 0, count: 11025 * 5), sampleRate: 11025, durationSeconds: 5)
        #expect(quiet.loudnessDb < -60 && quiet.tempoBpm == nil)
    }

    @Test func louderTracksMeasureLouder() {
        func tone(_ amp: Float) -> [Float] { (0..<(11025 * 5)).map { amp * sin(Float($0) * 0.05) } }
        let soft = AudioAnalysis.analyze(samples: tone(0.05), sampleRate: 11025, durationSeconds: 5)
        let loud = AudioAnalysis.analyze(samples: tone(0.7), sampleRate: 11025, durationSeconds: 5)
        #expect(loud.loudnessDb > soft.loudnessDb + 15)
    }

    @Test func tooShortAudioIsHandledNotCrashed() {
        let f = AudioAnalysis.analyze(samples: [0.1, 0.2], sampleRate: 11025, durationSeconds: 0.1)
        #expect(f.tempoBpm == nil)
    }

    @Test func energyLabelFollowsLevelAndBeat() {
        #expect(AudioFeatures(durationSeconds: 60, loudnessDb: -30, dynamicRangeDb: 5, tempoBpm: 80).energy == "calm")
        #expect(AudioFeatures(durationSeconds: 60, loudnessDb: -10, dynamicRangeDb: 5, tempoBpm: 130).energy == "energetic")
    }

    private let tracks = [MusicCandidate(id: 7, name: "Slow piano", features: AudioFeatures(durationSeconds: 90, loudnessDb: -28, dynamicRangeDb: 8, tempoBpm: 70)),
                          MusicCandidate(id: 9, name: "Club beat", features: AudioFeatures(durationSeconds: 120, loudnessDb: -9, dynamicRangeDb: 5, tempoBpm: 128))]

    @Test func thePromptListsOnlyMeasuredFactsAndAdmitsItCannotHear() {
        let p = MusicAdvisor.prompt(brief: "Cosy autumn coffee promo", videoSeconds: 15, candidates: tracks)
        #expect(p.contains("id 7") && p.contains("70 BPM") && p.contains("id 9") && p.contains("128 BPM") && p.contains("15 seconds"))
        #expect(p.contains("not listened to") && MusicAdvisor.system.contains("cannot hear audio"))
    }

    @Test func onlyAnOfferedTrackIsAccepted() {
        let allowed: Set<Int64> = [7, 9]
        #expect(MusicAdvisor.parse(#"Sure! {"id": 7, "reason": "Calm and cosy."}"#, allowed: allowed) == MusicChoice(id: 7, reason: "Calm and cosy."))
        #expect(MusicAdvisor.parse(#"{"id": "9", "reason": ""}"#, allowed: allowed)?.id == 9)
        #expect(MusicAdvisor.parse(#"{"id": 42, "reason": "x"}"#, allowed: allowed) == nil)    // not in the library
        #expect(MusicAdvisor.parse("I like the piano.", allowed: allowed) == nil)
    }
}
