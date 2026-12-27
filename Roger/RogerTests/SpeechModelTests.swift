import FluidAudio
import Foundation
import Testing
@testable import Roger

struct SpeechModelTests {
    @Test func thePresetLanguageWins() {
        let choice = SpeechLanguage.Choice(pinned: "en", main: "de")
        #expect(choice.named(forSeconds: 2) == "en")
        #expect(choice.named(forSeconds: 20) == "en")
    }

    @Test func theMainLanguageHelpsShortDictationsOnly() {
        let choice = SpeechLanguage.Choice(main: "de")
        #expect(choice.named(forSeconds: 2) == "de")
        #expect(choice.named(forSeconds: 4) == nil)
        #expect(SpeechLanguage.Choice.automatic.named(forSeconds: 2) == nil)
    }

    /// The main language is a hint. An English sentence stays English, or the
    /// AI steps would be told to keep it in German.
    @Test func theLanguageComesFromTheText() {
        #expect(SpeechLanguage.detect(in: "Yes, do that please.", main: "de") == "en")
        #expect(SpeechLanguage.detect(in: "Ja, mach das bitte.", main: "en") == "de")
        #expect(SpeechLanguage.detect(in: "今天天气很好。", main: nil) == "zh")
        #expect(SpeechLanguage.detect(in: "", main: "de") == nil)
    }

    /// Parakeet knew Swedish, the current model does not.
    @Test func aDroppedLanguageBecomesAutomatic() {
        #expect(SpeechLanguage.supported("sv") == nil)
        #expect(SpeechLanguage.supported("de") == "de")
        #expect(SpeechLanguage.supported(nil) == nil)
        #expect(SpeechLanguage.all.count == 14)
    }

    @Test func oldModelsGoAndEverythingElseStays() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("roger-models-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let current = TranscriptionEngine.repo.folderName
        for folder in ["parakeet-tdt-0.6b-v3", "parakeet-ultra", "speaker-diarization", current] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        TranscriptionEngine.removeLegacyModels(in: root)
        let left = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        #expect(left == ["cohere-transcribe-2.0-nano", "speaker-diarization"])
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(current).path))
    }

    /// Runs the real model. Off unless the environment names a folder with the
    /// model and one with recordings:
    /// TEST_RUNNER_ROGER_SPEECH_MODELS and TEST_RUNNER_ROGER_SPEECH_AUDIO.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ROGER_SPEECH_MODELS"] != nil))
    func realModel() async throws {
        let env = ProcessInfo.processInfo.environment
        let engine = TranscriptionEngine(modelsRoot: URL(fileURLWithPath: env["ROGER_SPEECH_MODELS"]!))
        try await engine.setup { _ in }
        let audio = URL(fileURLWithPath: env["ROGER_SPEECH_AUDIO"]!)
        var report = ""
        for file in try FileManager.default.contentsOfDirectory(at: audio, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) where file.pathExtension == "wav" {
            for language in [nil, "de", "en"] as [String?] {
                let start = Date()
                let detailed = try await engine.transcribeFileDetailed(url: file, language: .init(pinned: language))
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                report += "\(file.lastPathComponent) [\(language ?? "auto")] \(ms) ms: \(detailed.result.text)\n"
                let rebuilt = SpeakerAligner.segment(tokens: detailed.tokenTimings, gapThreshold: 1000).map(\.text).joined()
                #expect(rebuilt == detailed.result.text)
            }
        }
        try report.write(to: audio.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
    }
}
