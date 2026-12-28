import Foundation
import os

private let logger = Logger(subsystem: "com.jordiboehme.roger", category: "TeamsMeeting")

/// Watches the Teams window while a meeting is recorded: who is marked as
/// speaking and what is shared. Experimental, see Settings > Experimental.
/// Whatever goes wrong here never touches the recording.
actor TeamsMeetingObserver {
    struct Options: Sendable, Equatable {
        var names: Bool
        var sharedScreens: Bool

        var isOn: Bool { names || sharedScreens }
    }

    /// Saves an image and returns its file name, nil when it was not saved.
    typealias SaveImage = @Sendable (_ png: Data, _ capturedAt: Date) async -> String?

    private static let lookInterval = 0.5
    private static let noCallInterval = 2.0
    private static let imageInterval = 2.0
    private static let saveInterval = 30.0
    /// At most this share of the time is spent on reading the tiles again.
    private static let readingShare = 0.2
    /// Under `TeamsSpeakerTimeline.longestStep`, so one slow look leaves no gap.
    private static let longestPause = 1.8
    private static let mostImages = 200
    /// The shared area can be missing in single looks while Teams redraws.
    private static let shareEndDelay = 3.0
    /// Structures are written at most this often, so they cover the whole meeting.
    private static let structureInterval = 20.0

    private let folder: URL
    private let startedAt: Date
    private let options: Options
    private let reader: TeamsWindowReader
    private let capturer = SharedScreenCapturer()
    private let saveImage: SaveImage

    private var parser = TeamsCallParser()
    private var timeline = TeamsSpeakerTimeline()
    private var detector = SharedScreenChangeDetector()
    private var log: TeamsDebugLog
    private var loop: Task<Void, Never>?

    private var lastState: String?
    private var lastSpeakers: [String]?
    /// Each layout is written once, also when Teams flips between two.
    private var writtenLayouts: Set<String> = []
    private var lastStructure: Double?
    private var lastSharedSeen: Double?
    private var isSharing = false
    private var lastImageLook = -Double.infinity
    private var lastSave = 0.0
    private var lastProblem: String?
    private var lastDecision: String?
    private var imageCount = 0
    private var looks = 0
    private var readingSeconds = 0.0
    private var fullLooks = 0
    private var fullSeconds = 0.0

    init(folder: URL, startedAt: Date, options: Options, reader: TeamsWindowReader = TeamsWindowReader(), saveImage: @escaping SaveImage) {
        self.folder = folder
        self.startedAt = startedAt
        self.options = options
        self.reader = reader
        self.saveImage = saveImage
        log = TeamsDebugLog(folder: folder)
    }

    func start() {
        guard loop == nil else { return }
        let info = Bundle.main.infoDictionary
        log.write("start", "Roger \(info?["CFBundleShortVersionString"] as? String ?? "?"), \(ProcessInfo.processInfo.operatingSystemVersionString), names \(options.names ? "on" : "off"), shared screens \(options.sharedScreens ? "on" : "off"), screen recording \(SharedScreenCapturer.isAllowed ? "allowed" : "not allowed")", at: now)
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let pause = await self?.look() else { return }
                try? await Task.sleep(for: .seconds(pause))
            }
        }
    }

    /// Ends the watching and leaves the timeline on disk.
    func stop() async {
        guard let loop else { return }
        loop.cancel()
        reader.cancel()
        await loop.value
        self.loop = nil
        await reader.finish()
        saveTimeline()
        let quick = looks == 0 ? 0 : Int(readingSeconds / Double(looks) * 1000)
        let full = fullLooks == 0 ? 0 : Int(fullSeconds / Double(fullLooks) * 1000)
        log.write("stop", "\(fullLooks) full looks, \(full) ms each, \(looks) short looks, \(quick) ms each, \(timeline.people.count) people, \(imageCount) images", at: now)
    }

    func currentTimeline() -> TeamsSpeakerTimeline { timeline }

    private var now: Double { Date().timeIntervalSince(startedAt) }

    // MARK: - One look

    /// Returns the seconds to wait before the next look.
    private func look() async -> Double {
        let result = await reader.read()
        // After the reading: the tiles are read last.
        let time = now
        guard let result else {
            timeline.add(at: time, speakers: nil)
            report(state: "Teams is not running or cannot be read", at: time)
            endSharing(at: time)
            return 5
        }
        if result.isFull {
            fullLooks += 1
            fullSeconds += result.duration
        } else {
            looks += 1
            readingSeconds += result.duration
        }
        let reading = parser.read(result.windows)
        note(reading, result, at: time)

        if options.names {
            // Without the user: their voice is on the microphone track.
            let people = reading.people.filter { !$0.isSelf }.map(\.name)
            timeline.meet(people)
            timeline.add(at: time, speakers: reading.speakers)
        }
        if options.sharedScreens { await readSharedScreen(reading, pid: result.pid, at: time) }
        if time - lastSave >= Self.saveInterval {
            lastSave = time
            saveTimeline()
        }
        if reading.state == .noCall { return Self.noCallInterval }
        // The reader spaces its full readings itself.
        return result.isFull ? Self.lookInterval : min(Self.longestPause, max(Self.lookInterval, result.duration / Self.readingShare))
    }

    private func saveTimeline() {
        guard options.names, !timeline.spans.isEmpty else { return }
        do {
            try timeline.save(to: folder)
        } catch {
            logger.error("Could not save the Teams speakers: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Shared screen

    private func readSharedScreen(_ reading: TeamsReading, pid: pid_t, at time: Double) async {
        guard reading.state != .noCall, let area = reading.sharedArea else {
            // A look that was cut says nothing about the end.
            if reading.state == .incomplete { return }
            if let lastSharedSeen, time - lastSharedSeen < Self.shareEndDelay { return }
            endSharing(at: time)
            return
        }
        lastSharedSeen = time
        if !isSharing {
            isSharing = true
            detector.shareStarted()
            log.write("sharing", "started, found by \(area.sign), area \(Int(area.frame.width))x\(Int(area.frame.height))", at: time)
        }
        guard time - lastImageLook >= Self.imageInterval else { return }
        lastImageLook = time
        guard SharedScreenCapturer.isAllowed else { return problem("Screen Recording is not allowed", at: time) }
        guard imageCount < Self.mostImages else { return problem("\(Self.mostImages) images reached, no more in this meeting", at: time) }
        do {
            let capturedAt = Date()
            let image = try await capturer.image(of: area, pid: pid)
            guard let print = ScreenFingerprint(image) else { return problem("the image could not be compared", at: time) }
            let decision = detector.look(print, at: time)
            lastProblem = nil
            let changed = String(format: "%.1f %%", detector.lastDifference * 100)
            switch decision {
            case .same:
                noteDecision("same", "nothing new, changed \(changed)", at: time)
            case .moving:
                noteDecision("moving", "waiting until it is still, changed \(changed)", at: time)
            case .save(let reason):
                lastDecision = nil
                guard let file = await saveImage(try SharedScreenCapturer.png(image), capturedAt) else {
                    return problem("the image could not be saved", at: time)
                }
                imageCount += 1
                log.write("image", "saved \(file), \(image.width)x\(image.height), \(reason), changed \(changed)", at: time)
            }
        } catch is CancellationError {
            return
        } catch {
            problem("no image: \((error as NSError).domain) \((error as NSError).code)", at: time)
        }
    }

    private func endSharing(at time: Double) {
        guard isSharing else { return }
        isSharing = false
        lastSharedSeen = nil
        lastDecision = nil
        log.write("sharing", "ended", at: time)
    }

    // MARK: - Log

    private func note(_ reading: TeamsReading, _ result: TeamsWindowReader.Result, at time: Double) {
        report(state: reading.state.rawValue + (reading.unnamedTiles > 0 ? ", \(reading.unnamedTiles) tiles without a name" : "") + ", \(reading.people.count) people", at: time)
        if reading.state == .incomplete {
            problem("the window was cut after \(result.nodes) elements and \(Int(result.duration * 1000)) ms", at: time)
        }
        log.meet(reading.people.map(\.name))
        if reading.speakers != lastSpeakers {
            lastSpeakers = reading.speakers
            let text = reading.speakers.map { names in names.isEmpty ? "nobody" : names.map { log.alias($0) }.joined(separator: ", ") }
            log.write("speaking", text ?? (reading.unknownSpeaker ? "somebody without a name" : "not known"), at: time)
        }
        // A new layout is the moment in which the rules can break, also when
        // no rule sees that a screen is shared.
        let calls = result.windows.filter { TeamsCallParser.isCall($0.root) && !$0.isAway }
        let layout = calls.map { Self.layout(of: $0.root) }.joined(separator: "|") + (reading.sharedArea == nil ? "" : "shared")
        guard !calls.isEmpty, !writtenLayouts.contains(layout), lastStructure.map({ time - $0 >= Self.structureInterval }) ?? true else { return }
        writtenLayouts.insert(layout)
        lastStructure = time
        for call in calls {
            log.writeStructure(call.root, reason: "new layout, \(result.nodes) elements in \(Int(result.duration * 1000)) ms", at: time)
        }
    }

    /// The big parts of a window and the number of tiles. Changes when
    /// somebody starts to share, not when somebody speaks.
    static func layout(of window: TeamsWindowNode) -> String {
        var parts: [String] = []
        let size = window.frame.width * window.frame.height
        window.walk { node, depth in
            guard size > 0, node.frame.width * node.frame.height >= size * 0.25 else { return false }
            if !node.domID.isEmpty || !node.text.isEmpty { parts.append("\(depth)\(node.role)#\(node.domID)") }
            return true
        }
        return parts.joined(separator: ",") + " tiles \(TeamsCallParser.tiles(in: window).count)"
    }

    private func report(state: String, at time: Double) {
        guard state != lastState else { return }
        lastState = state
        log.write("window", state, at: time)
    }

    private func problem(_ text: String, at time: Double) {
        // The same problem with other numbers is the same problem.
        let kind = text.filter { !$0.isNumber }
        guard kind != lastProblem else { return }
        lastProblem = kind
        log.write("problem", text, at: time)
    }

    /// The same decision again and again gives one line.
    private func noteDecision(_ kind: String, _ text: String, at time: Double) {
        guard kind != lastDecision else { return }
        lastDecision = kind
        log.write("image", text, at: time)
    }
}
