import CoreGraphics
import Foundation

/// A small grey version of an image, to compare two looks at a shared screen.
struct ScreenFingerprint: Sendable, Equatable {
    static let width = 128
    static let height = 72
    /// A cell counts as changed from this difference on (0-255).
    static let cellDifference = 14

    let cells: [UInt8]

    init(cells: [UInt8]) { self.cells = cells }

    init?(_ image: CGImage) {
        var cells = [UInt8](repeating: 0, count: Self.width * Self.height)
        let drawn = cells.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: Self.width, height: Self.height, bitsPerComponent: 8,
                bytesPerRow: Self.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
            return true
        }
        guard drawn else { return nil }
        self.cells = cells
    }

    /// Share of the cells that differ, 0-1.
    func difference(to other: ScreenFingerprint) -> Double {
        guard cells.count == other.cells.count, !cells.isEmpty else { return 1 }
        var changed = 0
        for index in cells.indices where abs(Int(cells[index]) - Int(other.cells[index])) >= Self.cellDifference { changed += 1 }
        return Double(changed) / Double(cells.count)
    }
}

/// Decides which looks at a shared screen are worth an image.
struct SharedScreenChangeDetector: Sendable {
    enum Decision: Sendable, Equatable {
        case save(reason: String)
        /// Nothing new, or a slide that was saved before.
        case same
        /// New content that is still moving: wait for the next look.
        case moving
    }

    /// A line of text is about 1.4 %, the mouse pointer under 0.2 %.
    static let newContent = 0.01
    /// Two looks in a row that differ less than this: the picture is still.
    static let still = 0.004
    /// A video or constant scrolling gives one image in this time.
    static let movingInterval = 30.0
    static let shortestInterval = 4.0

    private var saved: [ScreenFingerprint] = []
    private var previous: ScreenFingerprint?
    private var waitingSince: Double?
    private var lastSave: Double?
    /// Difference to the closest saved image in the last look, for the log.
    private(set) var lastDifference = 1.0

    mutating func look(_ print: ScreenFingerprint, at time: Double) -> Decision {
        defer { previous = print }
        lastDifference = saved.map { $0.difference(to: print) }.min() ?? 1
        guard lastDifference >= Self.newContent else {
            waitingSince = nil
            return .same
        }
        let since = waitingSince ?? time
        waitingSince = since
        if let lastSave, time - lastSave < Self.shortestInterval { return .moving }
        if let previous, previous.difference(to: print) < Self.still {
            return save(print, at: time, reason: saved.isEmpty ? "first" : "new content")
        }
        if time - max(since, lastSave ?? since) >= Self.movingInterval {
            return save(print, at: time, reason: "keeps moving")
        }
        return .moving
    }

    /// A new share starts: the next look has nothing to be compared with,
    /// but slides that were saved before still count as known.
    mutating func shareStarted() {
        previous = nil
        waitingSince = nil
    }

    private mutating func save(_ print: ScreenFingerprint, at time: Double, reason: String) -> Decision {
        saved.append(print)
        lastSave = time
        waitingSince = nil
        return .save(reason: reason)
    }
}
