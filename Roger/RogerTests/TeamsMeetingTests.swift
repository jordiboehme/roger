import CoreGraphics
import Foundation
import Testing
@testable import Roger

/// Windows as nyx and hex saw them in real calls (Nov/Dec 2026).
private enum Fake {
    static let windowFrame = CGRect(x: 100, y: 50, width: 1600, height: 900)

    static func tile(_ label: String, written: String? = nil, speaking: Bool = false, own: Bool = false) -> TeamsWindowNode {
        var bar = TeamsWindowNode(role: "AXGroup", classes: ["vdi-occlusion"])
        if let written { bar.children = [TeamsWindowNode(role: "AXStaticText", value: written)] }
        var children = [bar]
        if speaking { children.append(TeamsWindowNode(role: "AXGroup", classes: ["x1", "vdi-frame-occlusion"])) }
        return TeamsWindowNode(role: "AXMenuItem", label: label, classes: own ? ["vdi-dynamic-occlusion"] : [], frame: CGRect(x: 110, y: 60, width: 300, height: 200), children: children)
    }

    static func window(_ children: [TeamsWindowNode], away: Bool = false, cut: Bool = false) -> TeamsWindow {
        let leave = TeamsWindowNode(role: "AXButton", label: "Leave", domID: "hangup-button")
        return TeamsWindow(
            root: TeamsWindowNode(role: "AXWindow", subrole: "AXStandardWindow", title: "Weekly | Microsoft Teams", frame: windowFrame, children: [leave] + children),
            isAway: away, isCutShort: cut
        )
    }

    static func small(_ children: [TeamsWindowNode]) -> TeamsWindow {
        TeamsWindow(root: TeamsWindowNode(role: "AXWindow", subrole: "AXSystemDialog", frame: windowFrame, children: children))
    }

    static let me = tile("Myself video, Robin Vale, Muted, Has context menu", written: "Robin Vale", own: true)
}

struct TeamsCallParserTests {
    private func read(_ windows: TeamsWindow...) -> TeamsReading {
        var parser = TeamsCallParser()
        return parser.read(windows)
    }

    @Test func namesTheMarkedPerson() {
        let reading = read(Fake.window([
            Fake.me,
            Fake.tile("Ada Moss (Guest), video is on, Context menu is available", written: "Ada Moss (Guest)", speaking: true),
            Fake.tile("Okoro, Sam, Context menu is available", written: "Okoro, Sam"),
        ]))
        #expect(reading.state == .visible)
        #expect(reading.people.map(\.name) == ["Robin Vale", "Ada Moss", "Okoro, Sam"])
        #expect(reading.people.map(\.isSelf) == [true, false, false])
        #expect(reading.speakers == ["Ada Moss"])
    }

    @Test func readsAnotherLanguageWithTheWrittenName() {
        let reading = read(Fake.window([
            Fake.tile("Ada Moss, stummgeschaltet, Kontextmenü ist verfügbar", written: "Ada Moss"),
            Fake.tile("Mia Berg, Kontextmenü ist verfügbar", written: "Mia Berg", speaking: true),
            Fake.tile("Ihr Bild, Robin Vale, Kontextmenü", written: "Robin Vale"),
        ]))
        #expect(reading.speakers == ["Mia Berg"])
        #expect(reading.people.last == .init(name: "Robin Vale", isSelf: true, isSpeaking: false))
    }

    @Test func aLabelAloneIsEnoughInEnglish() {
        #expect(read(Fake.window([Fake.tile("Moss, Ada, muted, pinned, Context menu is available", speaking: true)])).speakers == ["Moss, Ada"])
    }

    @Test(arguments: ["Ada Moss, stummgeschaltet, Kontextmenü ist verfügbar", "Ada Moss, hand raised, Context menu is available", "A, B, C, Context menu is available", ""])
    func anUnclearLabelNamesNobody(label: String) {
        let reading = read(Fake.window([Fake.tile(label, speaking: true)]))
        #expect(reading.unnamedTiles == 1)
        #expect(reading.unknownSpeaker)
        #expect(reading.speakers == nil)
    }

    @Test func aMinimizedOrCutWindowSaysNothingAboutTheSpeaker() {
        let ada = Fake.tile("Ada Moss, Context menu is available", written: "Ada Moss", speaking: true)
        #expect(read(Fake.window([ada], away: true)).state == .away)
        #expect(read(Fake.window([ada], away: true)).speakers == nil)
        #expect(read(Fake.window([ada], cut: true)).speakers == nil)
        #expect(read().state == .noCall)
    }

    @Test func theSmallWindowCountsAndUsesTheNamesOfTheBigOne() {
        var parser = TeamsCallParser()
        let big = Fake.window([Fake.tile("Ada Moss, Kontextmenü", written: "Ada Moss", speaking: true), Fake.tile("Sam Ito, Kontextmenü", written: "Sam Ito")])
        _ = parser.read([big])
        let small = Fake.small([Fake.tile("Ada Moss, Kontextmenü"), Fake.tile("Sam Ito, Kontextmenü", speaking: true)])
        #expect(parser.read([big, small]).speakers == ["Sam Ito"])
    }

    @Test func aChatWindowIsNoCall() {
        let chat = TeamsWindow(root: TeamsWindowNode(role: "AXWindow", subrole: "AXStandardWindow", title: "Chat", children: [Fake.tile("Ada Moss, Context menu is available", speaking: true)]))
        #expect(read(chat).state == .noCall)
    }

    @Test func namesCannotBreakTheTranscript() {
        #expect(TeamsCallParser.clean("**Ada**\n# Moss [x](y)", isSelf: false)?.name == "Ada Moss x (y)")
        #expect(TeamsCallParser.clean(String(repeating: "a", count: 500), isSelf: false)?.name.count == 60)
        #expect(TeamsCallParser.clean(" ** ", isSelf: false) == nil)
        #expect(TeamsCallParser.clean("Ada Moss (Guest) (You)", isSelf: false)?.isSelf == true)
    }

    @Test func findsTheSharedArea() {
        let area = CGRect(x: 120, y: 100, width: 1200, height: 700)
        let byLabel = TeamsWindowNode(role: "AXMenuItem", label: "Content shared by Ada Moss, Context menu is available", frame: area)
        #expect(read(Fake.window([byLabel])).sharedArea == .init(frame: area, windowFrame: Fake.windowFrame, sign: "label"))
        let byMark = TeamsWindowNode(role: "AXGroup", domID: "screen-share-stage", frame: area)
        #expect(read(Fake.window([byMark])).sharedArea?.sign == "mark")
    }

    @Test func aShareIsNoPersonAndTheShareButtonIsNoShare() {
        var share = Fake.tile("Content shared by Ada Moss, Context menu is available", written: "Ada Moss")
        share.frame = CGRect(x: 120, y: 100, width: 1200, height: 700)
        #expect(read(Fake.window([share])).people.isEmpty)
        let button = TeamsWindowNode(role: "AXButton", label: "Share", domID: "screen-share-button", frame: CGRect(x: 120, y: 100, width: 600, height: 400))
        #expect(read(Fake.window([button])).sharedArea == nil)
        let tiny = TeamsWindowNode(role: "AXGroup", domID: "screen-share", frame: CGRect(x: 120, y: 100, width: 40, height: 40))
        #expect(read(Fake.window([tiny])).sharedArea == nil)
    }
}

struct TeamsWindowNodeTests {
    /// The reader puts a tile it read again back into the last tree.
    @Test func aPartCanBeReplacedByItsPath() {
        var root = Fake.window([Fake.me, Fake.tile("Ada Moss, Kontextmenü", written: "Ada Moss")]).root
        #expect(root[path: [2]]?.text == "Ada Moss, Kontextmenü")
        root[path: [2]] = Fake.tile("Ada Moss, Kontextmenü", written: "Ada Moss", speaking: true)
        var parser = TeamsCallParser()
        #expect(parser.read([TeamsWindow(root: root)]).speakers == ["Ada Moss"])
        let before = root
        root[path: [9, 1]] = Fake.me
        #expect(root == before)
        #expect(root[path: [9]] == nil)
    }
}

struct TeamsSpeakerTimelineTests {
    private func segment(_ voice: String, _ start: Double, _ end: Double) -> SpeakerSegment {
        SpeakerSegment(speakerId: voice, startTime: start, endTime: end, text: "x")
    }

    /// The call nyx measured: when each person was marked and when they spoke.
    @Test func namesTheVoicesOfAMeasuredCall() {
        let marked: [(String, Double, Double)] = [
            ("Ada", 0.77, 5.72), ("Ben", 5.72, 7.82), ("Mia", 6.68, 9.72), ("Ada", 9.72, 13.66), ("Ben", 13.66, 20.71),
            ("Mia", 20.71, 24.73), ("Ben", 23.77, 26.85), ("Mia", 26.85, 30.70), ("Ada", 30.70, 37.87),
            ("Ben", 37.87, 38.79), ("Mia", 38.79, 40.87), ("Ada", 41.81, 47.99),
        ]
        var timeline = TeamsSpeakerTimeline()
        for step in 0 ... 96 {
            let time = Double(step) / 2
            timeline.add(at: time, speakers: marked.filter { $0.1 <= time && time < $0.2 }.map(\.0))
        }
        let matches = timeline.matches(for: [
            segment("S1", 1.01, 3.97), segment("S2", 5.63, 6.33), segment("S3", 7.31, 8.33), segment("S1", 9.63, 11.95),
            segment("S2", 13.59, 19.59), segment("S3", 21.17, 22.77), segment("S2", 24.31, 25.25), segment("S3", 26.39, 29.89),
            segment("S1", 30.31, 35.83), segment("S2", 37.47, 38.25), segment("S3", 39.15, 39.85), segment("S1", 41.23, 46.17),
        ])
        #expect(matches.map(\.voice) == ["S1", "S2", "S3"])
        #expect(matches.map(\.name) == ["Ada", "Ben", "Mia"])
    }

    @Test func aMixedOrShortVoiceStaysUnnamed() {
        var timeline = TeamsSpeakerTimeline()
        for time in 0 ..< 10 { timeline.add(at: Double(time), speakers: ["Ada"]) }
        for time in 10 ..< 20 { timeline.add(at: Double(time), speakers: ["Ben"]) }
        let matches = timeline.matches(for: [segment("mixed", 0, 19), segment("short", 2, 4), segment("later", 100, 120)])
        #expect(matches.map(\.name) == [nil, nil, nil])
        #expect(matches[1].best == "Ada")
        #expect(matches[2].best == nil)
    }

    @Test func aGapInTheLooksIsNotFilled() {
        var timeline = TeamsSpeakerTimeline()
        timeline.add(at: 1, speakers: ["Ada"])
        timeline.add(at: 2, speakers: nil)
        timeline.add(at: 3, speakers: ["Ada"])
        timeline.add(at: 60, speakers: ["Ada"])
        timeline.add(at: 61, speakers: ["Ada"])
        #expect(timeline.spans.map { $0.end - $0.start } == [0, 0, 1])
    }

    @Test func survivesTheDisk() throws {
        let folder = try TempFolder.make()
        defer { TempFolder.remove(folder) }
        #expect(TeamsSpeakerTimeline.load(from: folder) == nil)
        var timeline = TeamsSpeakerTimeline()
        timeline.meet(["Ada", "Ben", "Ada"])
        timeline.add(at: 1, speakers: ["Ada"])
        timeline.add(at: 2, speakers: ["Ada"])
        try timeline.save(to: folder)
        let loaded = try #require(TeamsSpeakerTimeline.load(from: folder))
        #expect(loaded.people == ["Ada", "Ben"])
        #expect(loaded.spans == timeline.spans)
    }

    @Test func namedVoicesReplaceTheNumbers() {
        let paragraphs = MeetingTranscriptMerger.merge(
            mic: .none,
            systemSpeakerSegments: [segment("S1", 0, 1), segment("S2", 2, 3), segment("S3", 4, 5)],
            systemNames: ["S1": "Ada Moss"]
        )
        #expect(paragraphs.map(\.speaker) == ["Ada Moss", "Other 1", "Other 2"])
    }
}

struct SharedScreenChangeDetectorTests {
    /// A slide with a number of text lines, drawn like a real image.
    private func slide(lines: Int, shade: CGFloat = 1, pointer: CGPoint? = nil) throws -> ScreenFingerprint {
        let context = try #require(CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: shade, green: shade, blue: shade, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        context.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        for line in 0 ..< lines {
            for word in 0 ..< 10 { context.fill(CGRect(x: 100 + word * 65, y: 600 - line * 60, width: 50, height: 22)) }
        }
        if let pointer { context.fill(CGRect(x: pointer.x, y: pointer.y, width: 12, height: 18)) }
        let image = try #require(context.makeImage())
        return try #require(ScreenFingerprint(image))
    }

    @Test func savesEachSlideOnceWhenItIsStill() throws {
        var detector = SharedScreenChangeDetector()
        let (one, two) = (try slide(lines: 3), try slide(lines: 6, shade: 0.8))
        #expect(detector.look(one, at: 0) == .moving)
        #expect(detector.look(one, at: 2) == .save(reason: "first"))
        #expect(detector.look(one, at: 4) == .same)
        #expect(detector.look(two, at: 6) == .moving)
        #expect(detector.look(two, at: 8) == .save(reason: "new content"))
        // Back to a slide that is saved.
        #expect(detector.look(one, at: 14) == .same)
        #expect(detector.look(one, at: 16) == .same)
    }

    @Test func aNewLineCountsAndThePointerDoesNot() throws {
        var detector = SharedScreenChangeDetector()
        _ = detector.look(try slide(lines: 3), at: 0)
        _ = detector.look(try slide(lines: 3), at: 2)
        #expect(detector.look(try slide(lines: 3, pointer: CGPoint(x: 900, y: 300)), at: 8) == .same)
        #expect(detector.look(try slide(lines: 4), at: 10) == .moving)
        #expect(detector.look(try slide(lines: 4), at: 12) == .save(reason: "new content"))
    }

    @Test func aVideoGivesOneImageInThirtySeconds() {
        var detector = SharedScreenChangeDetector()
        var saves: [Double] = []
        for step in 0 ..< 50 {
            let print = ScreenFingerprint(cells: (0 ..< 9216).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ step &* 67) })
            if case .save = detector.look(print, at: Double(step) * 2) { saves.append(Double(step) * 2) }
        }
        #expect(saves == [30, 62, 94])
    }

    @Test func cutsTheSharedAreaOutOfARetinaWindow() {
        let window = CGRect(x: 100, y: 50, width: 800, height: 600)
        let size = CGSize(width: 1600, height: 1200)
        #expect(SharedScreenCapturer.crop(CGRect(x: 200, y: 100, width: 400, height: 300), of: window, imageSize: size) == CGRect(x: 200, y: 100, width: 800, height: 600))
        #expect(SharedScreenCapturer.crop(CGRect(x: 2000, y: 100, width: 400, height: 300), of: window, imageSize: size) == nil)
    }
}

struct TeamsDebugLogTests {
    @Test func hidesNamesAndTexts() {
        var log = TeamsDebugLog(folder: URL(fileURLWithPath: "/nowhere"))
        log.meet(["Ada Moss", "Okoro, Sam"])
        #expect(log.hideTexts("Ada Moss, muted, Context menu is available") == "Person 1, muted, Context menu is available")
        #expect(log.hideTexts("Content shared by Okoro, Sam") == "Content shared by Person 2")
        #expect(log.hideTexts("Secret merger | Microsoft Teams") == "text(6) text(6) | Microsoft Teams")
        #expect(log.hideTexts("Zoe Quinn, stummgeschaltet") == "text(3) text(5), stummgeschaltet")
    }

    @Test func hidesIDsOfPeople() {
        #expect(TeamsDebugLog.hideIDs("hangup-button") == "hangup-button")
        #expect(TeamsDebugLog.hideIDs("tile-8:orgid:4f1c0a52-93b7") == "id(26)")
        #expect(TeamsDebugLog.hideIDs("ada@firm.example") == "id(16)")
    }

    @Test func theFileHasNoNameAndStopsAfterEnoughStructures() throws {
        let folder = try TempFolder.make()
        defer { TempFolder.remove(folder) }
        var log = TeamsDebugLog(folder: folder)
        let window = Fake.window([Fake.tile("Ada Moss, muted, Context menu is available", written: "Ada Moss", speaking: true)])
        log.meet(["Ada Moss"])
        log.write("speaking", log.alias("Ada Moss"), at: 3723)
        for _ in 0 ..< 20 { log.writeStructure(window.root, reason: "test", at: 3724) }
        let text = try String(contentsOf: folder.appendingPathComponent("teams-debug.log"), encoding: .utf8)
        #expect(text.hasPrefix("[01:02:03] speaking  Person 1\n"))
        #expect(!text.contains("Ada") && !text.contains("Moss") && !text.contains("Weekly"))
        #expect(text.contains("vdi-frame-occlusion") && text.contains("#hangup-button"))
        #expect(log.structures == 12)
    }
}

@MainActor
struct AutomaticMarkerTests {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func onlyDroppedScreenshotsSplitTheTranscript() throws {
        let folder = try TempFolder.make()
        defer { TempFolder.remove(folder) }
        let store = MeetingCheckpointStore(folder: folder, sessionStartedAt: start)
        let automatic = store.makeMarker(capturedAt: start.addingTimeInterval(10), fileExtension: "png", automatic: true)
        try store.append(automatic)
        #expect(MeetingCheckpointStore.chunks(sessionStartedAt: start, markers: store.file.markers).isEmpty)
        let dropped = store.makeMarker(capturedAt: start.addingTimeInterval(20), fileExtension: "png")
        try store.append(dropped)
        #expect(MeetingCheckpointStore.chunks(sessionStartedAt: start, markers: store.file.markers).count == 2)
        #expect(store.chunkContext(for: dropped).previousOffset == 0)
        #expect(MeetingCheckpointStore.load(from: folder)?.markers.map(\.splitsTranscript) == [false, true])
    }

    @Test func markersOfOlderVersionsStillLoad() throws {
        let folder = try TempFolder.make()
        defer { TempFolder.remove(folder) }
        let json = #"{"version":1,"sessionStartedAt":"2026-10-13T07:00:00Z","markers":[{"capturedAt":"2026-10-13T07:05:00Z","id":"6F1C4A43-2B8C-4C55-9C1E-1F6D2A7B3C11","imageFile":"a.png","offsetSeconds":300,"stemDate":"2026-10-13T07:05:00Z"}]}"#
        try Data(json.utf8).write(to: MeetingCheckpointStore.markersURL(in: folder))
        #expect(MeetingCheckpointStore.load(from: folder)?.markers.first?.splitsTranscript == true)
    }
}
