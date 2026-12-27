import AVFoundation
import Foundation
import FluidAudio
import os

private let logger = Logger(subsystem: "com.jordiboehme.roger", category: "Transcription")

/// User-facing snapshot of model download/compile progress. Mapped from
/// FluidAudio's `DownloadProgress` here so coordinators and views never
/// see FluidAudio types.
struct ModelSetupProgress: Sendable, Equatable {
    let fraction: Double
    let stage: String
}

/// On-device speech-to-text via FluidAudio's Cohere Transcribe 2 Nano (CoreML,
/// runs on the Apple Neural Engine). Transcription is batch: the caller
/// captures the whole audio buffer and hands it over on stop. `CoherePipeline`
/// is an actor, so this is a thin lifecycle wrapper that maps Roger's language
/// codes and results.
final class TranscriptionEngine: @unchecked Sendable {
    /// Set once during `setup`, then read-only: a single writer before use.
    private var models: CoherePipeline.LoadedModels?
    private let pipeline = CoherePipeline()
    /// Folder that holds one subfolder per model. Tests pass their own.
    private let modelsRoot: URL

    init(modelsRoot: URL = MLModelConfigurationUtils.defaultModelsDirectory()) {
        self.modelsRoot = modelsRoot
    }

    struct TranscriptionResult: Sendable {
        let text: String
        let detectedLanguage: String?
    }

    /// Returned by `transcribeFileDetailed` — carries the ASR token timings and
    /// the decoded audio so the caller can run diarization without re-loading
    /// or re-transcribing the file.
    struct DetailedTranscriptionResult: Sendable {
        let result: TranscriptionResult
        let tokenTimings: [TokenTiming]
        let audioSamples: [Float]
    }

    var isReady: Bool { models != nil }

    /// The single multilingual model Roger uses: 14 languages, 450M parameters.
    static let model: CohereAsrConfig.Model = .transcribe2Nano
    static let modelName = "Cohere Transcribe 2 Nano"
    static var repo: Repo { model.repo }
    /// Every word as spoken. What gets cleaned up is up to the preset.
    static let transcriptMode: CohereAsrConfig.TranscriptMode = .verbatim

    /// Folders of models earlier Roger versions downloaded. Removed once the
    /// current model is loaded, so an upgrade never leaves an unused model behind.
    static let legacyModelFolders = [AsrModelVersion.v3, .ultra].map {
        AsrModels.defaultCacheDirectory(for: $0).lastPathComponent
    }

    /// Downloads (first launch) and loads the model. A damaged download is
    /// removed and fetched again once.
    func setup(progressHandler: @Sendable @escaping (ModelSetupProgress) -> Void) async throws {
        guard models == nil else { return }
        let directory = modelsRoot.appendingPathComponent(Self.repo.folderName, isDirectory: true)
        models = try await ModelHub.loadWithRecovery(
            Self.repo,
            directory: modelsRoot,
            requiredFiles: ModelNames.CohereTranscribe.requiredModelsNanoWithWordTimestamps,
            progressHandler: { progress in
                progressHandler(ModelSetupProgress(
                    fraction: progress.fractionCompleted,
                    stage: Self.stageDescription(for: progress.phase)
                ))
            },
            load: {
                progressHandler(ModelSetupProgress(fraction: 0.9, stage: "Optimizing for Neural Engine…"))
                return try await CoherePipeline.loadModels(
                    encoderDir: directory, decoderDir: directory, vocabDir: directory, model: Self.model
                )
            }
        )
        logger.info("\(Self.modelName, privacy: .public) ready")
        Self.removeLegacyModels(in: modelsRoot)
    }

    /// Deletes models Roger no longer uses. Only called after the current
    /// model loaded, so a failed download never costs the old one.
    static func removeLegacyModels(in root: URL) {
        for folder in legacyModelFolders {
            let dir = root.appendingPathComponent(folder, isDirectory: true)
            guard FileManager.default.fileExists(atPath: dir.path) else { continue }
            do {
                try FileManager.default.removeItem(at: dir)
                logger.notice("Removed legacy model at \(dir.path, privacy: .public)")
            } catch {
                logger.error("Failed to remove legacy model at \(dir.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func stageDescription(for phase: DownloadPhase) -> String {
        switch phase {
        case .listing:
            return "Preparing download…"
        case .downloading(let completed, let total):
            return "Downloading model - file \(min(completed + 1, max(total, 1))) of \(total)"
        case .compiling:
            return "Optimizing for Neural Engine…"
        }
    }

    func uninstall() async {
        models = nil
        ModelHub.clearCache(for: Self.repo, directory: modelsRoot)
        logger.info("\(Self.modelName, privacy: .public) removed")
        Self.removeLegacyModels(in: modelsRoot)
    }

    // MARK: - Transcription

    /// Transcribes a captured 16 kHz mono buffer (dictation, batch-on-release).
    func transcribe(_ samples: [Float], language: SpeechLanguage.Choice) async throws -> TranscriptionResult {
        Self.makeResult(from: try await run(samples, language: language), language: language)
    }

    /// Transcribes a file and returns token timings + decoded samples so the
    /// caller can diarize (file transcription, meeting tracks) off the same data.
    func transcribeFileDetailed(url: URL, language: SpeechLanguage.Choice) async throws -> DetailedTranscriptionResult {
        try await transcribeSamplesDetailed(AudioFileLoader.load16kMono(url), language: language)
    }

    /// Same as `transcribeFileDetailed` for callers that assembled the 16 kHz
    /// mono samples themselves (meeting checkpoints reading CAF chunks
    /// mid-recording).
    func transcribeSamplesDetailed(_ samples: [Float], language: SpeechLanguage.Choice) async throws -> DetailedTranscriptionResult {
        let output = try await run(samples, language: language)
        let result = Self.makeResult(from: output, language: language)
        return DetailedTranscriptionResult(
            result: result,
            tokenTimings: TranscriptTimings.complete(
                output.tokenTimings ?? [], text: result.text, duration: Self.seconds(of: samples)
            ),
            audioSamples: samples
        )
    }

    // MARK: - Helpers

    /// Silent windows are skipped: the model can make up words for them.
    /// Very fast speech can fill a 35 s window before its end. Then the audio
    /// runs again in shorter pieces cut at pauses, so nothing is lost.
    private func run(_ samples: [Float], language: SpeechLanguage.Choice) async throws -> CoherePipeline.TranscriptionResult {
        guard let models else { throw TranscriptionError.engineNotReady }
        let named = language.named(forSeconds: Self.seconds(of: samples)).flatMap(CohereAsrConfig.Language.init(rawValue:))
        // Overlapping windows lose sentences in Japanese and Chinese. FluidAudio
        // cuts at pauses only when the language is named, so the main language counts too.
        let expected = language.pinned ?? language.main
        let cutsAtPauses = expected == "ja" || expected == "zh"
        let result = try await pipeline.transcribeLong(
            audio: samples, models: models, language: named, transcriptMode: Self.transcriptMode,
            chunking: cutsAtPauses ? .pauseAligned() : .automatic, skipSilentWindows: true
        )
        guard result.cappedWindows > 0 else { return result }
        logger.notice("\(result.cappedWindows, privacy: .public) windows were too dense, transcribing in shorter pieces")
        // One window is never cut, so pad a short recording past it.
        let missing = CohereAsrConfig.maxSamples + 1 - samples.count
        let retry: CoherePipeline.TranscriptionResult
        do {
            retry = try await pipeline.transcribeLong(
                audio: missing > 0 ? samples + [Float](repeating: 0, count: missing) : samples,
                models: models, language: named, transcriptMode: Self.transcriptMode,
                chunking: .pauseAligned(maxSeconds: 20), skipSilentWindows: true
            )
        } catch where !(error is CancellationError) {
            // The first pass misses words at most, so it is better than nothing.
            logger.error("The second pass failed: \(error.localizedDescription, privacy: .public)")
            return result
        }
        if retry.cappedWindows > 0 {
            logger.error("\(retry.cappedWindows, privacy: .public) pieces are still too dense, words can be missing")
        }
        return retry
    }

    private static func seconds(of samples: [Float]) -> Double {
        Double(samples.count) / Double(CohereAsrConfig.sampleRate)
    }

    private static func makeResult(from result: CoherePipeline.TranscriptionResult, language: SpeechLanguage.Choice) -> TranscriptionResult {
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return TranscriptionResult(
            text: text,
            detectedLanguage: language.pinned ?? SpeechLanguage.detect(in: text, main: language.main)
        )
    }
}

enum TranscriptionError: LocalizedError {
    case engineNotReady

    var errorDescription: String? {
        switch self {
        case .engineNotReady:
            return "Speech recognition model not loaded. Check Settings to download it."
        }
    }
}
