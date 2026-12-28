import Foundation
import FluidAudio
import os

private let logger = Logger(subsystem: "com.jordiboehme.roger", category: "MeetingPipeline")

/// The shared meeting transcription pipeline: per-track ASR → optional
/// diarization (with the same flat fallbacks the finalisation always had) →
/// merge → per-paragraph post-processing. Used by finalisation (tracks as
/// m4a files) and by live screenshot checkpoints (tracks as samples read
/// from the CAF chunks mid-recording).
///
/// Per-track failures degrade instead of failing the run: a track that can't
/// be transcribed is logged and skipped, a failed diarization falls back to
/// flat speaker labels. The only throw is `CancellationError`, checked at
/// stage boundaries so a cancelled checkpoint job exits promptly.
struct MeetingTranscriptionPipeline: Sendable {
    let engine: TranscriptionEngine
    let diarization: DiarizationService

    struct Config: Sendable {
        let diarizeMic: Bool
        let diarizeSystem: Bool
        let language: SpeechLanguage.Choice
        let preset: DictationPreset
        /// Runs the preset's AI steps per paragraph. Only logs with system
        /// audio pass one; meetings pass none and stay fully on-device.
        var llmService: (any LLMService)? = nil
        /// Who Teams marked as speaking. Gives the voices of the system track
        /// their names; nil leaves them "Other N".
        var teamsSpeakers: TeamsSpeakerTimeline? = nil
    }

    enum TrackSource: Sendable {
        case file(URL)
        case samples([Float])
        case absent
    }

    struct Output: Sendable {
        let paragraphs: [MeetingTranscriptMerger.Paragraph]
        let language: String?
        let diarizationFailed: Bool
        /// What `teamsSpeakers` said about each voice, for the debug log.
        var speakerMatches: [TeamsSpeakerTimeline.Match] = []
    }

    /// `progress` spans 0-1 across all stages and may fire from any thread.
    /// `breaks` are screenshot offsets where paragraphs must end.
    func run(
        mic: TrackSource,
        system: TrackSource,
        config: Config,
        breaks: [Double] = [],
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Output {
        var micInput: MeetingTranscriptMerger.MicInput = .none
        var systemSegments: [SpeakerSegment] = []
        var diarizationFailed = false

        let micTrack = try await transcribe(mic, language: config.language, trackName: "mic")
        if let micTrack {
            progress?(0.25)
            if config.diarizeMic, let segments = try await speakers(in: micTrack, trackName: "mic", progress: { progress?(0.25 + $0 * 0.25) }) {
                micInput = .diarized(segments)
            } else {
                diarizationFailed = config.diarizeMic
                micInput = .flat(SpeakerAligner.segment(tokens: micTrack.tokenTimings))
            }
        }
        try Task.checkCancellation()
        progress?(0.5)

        // Other people speak on the system track, so the user's main language is no hint there.
        let systemTrack = try await transcribe(system, language: .init(pinned: config.language.pinned), trackName: "system")
        if let systemTrack {
            progress?(0.75)
            if config.diarizeSystem, let segments = try await speakers(in: systemTrack, trackName: "system", progress: { progress?(0.75 + $0 * 0.25) }) {
                systemSegments = segments
            } else {
                diarizationFailed = diarizationFailed || config.diarizeSystem
                systemSegments = Self.fallbackOtherSegments(tokens: systemTrack.tokenTimings)
            }
        }
        try Task.checkCancellation()

        // Merge + post-process. Cleanup runs per-paragraph so dedup and
        // filler removal stay scoped to a single speaker. AI steps run only
        // when a caller passes an `llmService` (logs with system audio);
        // meetings pass none and use a preset without AI steps.
        let matches = config.teamsSpeakers?.matches(for: systemSegments) ?? []
        let names = matches.compactMap { match in match.name.map { (match.voice, $0) } }
        let mergedParagraphs = MeetingTranscriptMerger.merge(
            mic: micInput,
            systemSpeakerSegments: systemSegments,
            breaks: breaks,
            systemNames: Dictionary(names, uniquingKeysWith: { first, _ in first })
        )

        let languageCode = micTrack?.result.detectedLanguage ?? systemTrack?.result.detectedLanguage
        let languageHint = SpeechLanguage.promptName(for: languageCode)

        let postProcessor = PostProcessor()
        var paragraphs: [MeetingTranscriptMerger.Paragraph] = []
        for paragraph in mergedParagraphs {
            try Task.checkCancellation()
            let cleaned: String
            do {
                cleaned = try await postProcessor.process(
                    paragraph.text,
                    preset: config.preset,
                    language: languageHint,
                    llmService: config.llmService
                )
            } catch {
                // AI declined or failed: keep the deterministic steps for this paragraph.
                logger.warning("Paragraph post-processing failed (\(config.preset.name, privacy: .public)): \(error.localizedDescription, privacy: .public) - using the non-AI steps")
                cleaned = (try? await postProcessor.process(
                    paragraph.text,
                    preset: config.preset.withoutAI,
                    language: languageHint,
                    llmService: nil
                )) ?? paragraph.text
            }
            let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            paragraphs.append(MeetingTranscriptMerger.Paragraph(
                speaker: paragraph.speaker,
                startTime: paragraph.startTime,
                text: trimmed
            ))
        }

        progress?(1.0)
        return Output(
            paragraphs: paragraphs,
            language: languageCode,
            diarizationFailed: diarizationFailed,
            speakerMatches: matches
        )
    }

    /// ASR for one track. Nil when the track is absent or its transcription
    /// failed (logged) — the run continues with the other track.
    private func transcribe(
        _ source: TrackSource,
        language: SpeechLanguage.Choice,
        trackName: String
    ) async throws -> TranscriptionEngine.DetailedTranscriptionResult? {
        try Task.checkCancellation()
        do {
            switch source {
            case .absent:
                return nil
            case .file(let url):
                return try await engine.transcribeFileDetailed(url: url, language: language)
            case .samples(let samples):
                return try await engine.transcribeSamplesDetailed(samples, language: language)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.warning("\(trackName, privacy: .public) transcription failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Speaker segments of one track. Nil when diarization failed (logged):
    /// the caller then uses one label for the whole track.
    private func speakers(
        in track: TranscriptionEngine.DetailedTranscriptionResult,
        trackName: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [SpeakerSegment]? {
        do {
            return try await diarization.speakerSegments(
                samples: track.audioSamples,
                tokens: track.tokenTimings,
                progress: { progress(min(1, max(0, $0))) }
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.warning("\(trackName, privacy: .public) diarization failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Builds a single-speaker ("S0") segment list from the ASR token timings
    /// so the merger labels the whole system track "Other 1" when diarization
    /// is off or failed.
    static func fallbackOtherSegments(tokens: [TokenTiming]) -> [SpeakerSegment] {
        SpeakerAligner.segment(tokens: tokens).map { seg in
            SpeakerSegment(speakerId: "S0", startTime: seg.startTime, endTime: seg.endTime, text: seg.text)
        }
    }
}
