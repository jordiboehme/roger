import AppKit
import ApplicationServices
import Foundation
import os

/// Reads the windows of Teams over Accessibility into plain values.
///
/// A window with 800 elements takes one to two seconds to read (measured with
/// Chrome, which Teams is built like). So the whole window is read only now
/// and then. In between only the tiles, the shared area and small windows are
/// read again and put into the last tree.
///
/// Every call waits for Teams, so all of them run on a queue of their own.
final class TeamsWindowReader: @unchecked Sendable {
    static let teamsBundleID = "com.microsoft.teams2"

    struct Result: Sendable {
        var pid: pid_t
        var windows: [TeamsWindow]
        var nodes: Int
        /// Seconds the reading took.
        var duration: Double
        /// The whole windows were read, not only the watched parts.
        var isFull: Bool
    }

    /// A call window has under 800 elements in published measurements.
    private static let mostNodes = 3000
    private static let mostDepth = 80
    private static let mostSecondsFull = 4.0
    private static let mostSecondsWatched = 0.6
    private static let messagingTimeout: Float = 0.5
    /// Shortest time between two full readings, and at most this share of the time.
    private static let fullInterval = 5.0
    private static let fullShare = 0.17
    /// A window this small is always read completely.
    private static let smallWindowNodes = 150
    /// Chats can be huge. A window without a call is left out for this long.
    private static let skipSeconds = 30.0
    private static let skipSecondsDuringCall = 120.0
    /// A fresh Teams shows only its window frame until somebody asks for more.
    private static let emptyPageNodes = 60

    /// A part of a window that is read again in every look.
    private struct Watched {
        let element: AXUIElement
        /// Child indexes from the window down to the element.
        let path: [Int]
        /// The shared area: only its own values, not what is in it.
        let isArea: Bool
    }

    private struct Known {
        let element: AXUIElement
        var window: TeamsWindow
        var nodes: Int
        var watched: [Watched]
    }

    private let bundleID: String
    private let queue = DispatchQueue(label: "com.jordiboehme.roger.teamsreader", qos: .utility)
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    // Only used on `queue`.
    private var app: AXUIElement?
    private var pid: pid_t = 0
    private var askedForPage = false
    private var skipped: [(window: AXUIElement, until: Date)] = []
    private var known: [Known] = []
    private var nextFull = Date.distantPast

    init(bundleID: String = teamsBundleID) {
        self.bundleID = bundleID
    }

    /// Nil when Teams does not run or Roger may not read it.
    func read() async -> Result? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.readNow()) }
        }
    }

    /// Ends a running reading soon. The reader cannot be used after it.
    func cancel() {
        cancelled.withLock { $0 = true }
    }

    /// Takes back what the reading switched on in Teams.
    func finish() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                if self.askedForPage, let app = self.app {
                    AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
                }
                self.forgetApp()
                continuation.resume()
            }
        }
    }

    private func forgetApp() {
        app = nil
        pid = 0
        askedForPage = false
        skipped = []
        known = []
        nextFull = .distantPast
    }

    private func readNow() -> Result? {
        guard AXIsProcessTrusted(), let app = currentApp() else { return nil }
        let start = Date()
        var isFull = false
        if start >= nextFull {
            readFull(app)
            isFull = true
        }
        // After a full reading too: its tiles are already a second old.
        if !readWatched(), !isFull {
            // A tile or the shared area is gone: the layout changed.
            readFull(app)
            isFull = true
            _ = readWatched()
        }
        let hidden = Self.bool(kAXHiddenAttribute, of: app)
        for index in known.indices {
            known[index].window.isAway = hidden || Self.bool(kAXMinimizedAttribute, of: known[index].element)
        }
        return Result(
            pid: pid, windows: known.map(\.window), nodes: known.map(\.nodes).reduce(0, +),
            duration: Date().timeIntervalSince(start), isFull: isFull
        )
    }

    private func readFull(_ app: AXUIElement) {
        let start = Date()
        let elements = (Self.copy(kAXWindowsAttribute, of: app) as? [AXUIElement]) ?? []
        skipped.removeAll { $0.until <= start }
        var found: [Known] = []
        for element in elements where !skipped.contains(where: { CFEqual($0.window, element) }) {
            AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
            var walk = Walk(deadline: Date().addingTimeInterval(Self.mostSecondsFull), cancelled: cancelled)
            guard let root = walk.node(element, path: [], inTile: false) else { continue }
            found.append(Known(element: element, window: TeamsWindow(root: root, isCutShort: walk.isCutShort), nodes: walk.count, watched: walk.watched))
        }
        let nodes = found.map(\.nodes).reduce(0, +)
        let hasCall = found.contains { TeamsCallParser.isCall($0.window.root) }
        for window in found where window.nodes >= Self.emptyPageNodes && !TeamsCallParser.isCall(window.window.root) {
            skipped.append((window.element, start.addingTimeInterval(hasCall ? Self.skipSecondsDuringCall : Self.skipSeconds)))
        }
        known = found.filter { TeamsCallParser.isCall($0.window.root) }
        if !askedForPage, !elements.isEmpty, skipped.isEmpty, nodes < Self.emptyPageNodes {
            askedForPage = true
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        let duration = Date().timeIntervalSince(start)
        nextFull = Date().addingTimeInterval(max(Self.fullInterval, duration / Self.fullShare))
    }

    /// Reads the watched parts again. False when one of them is gone.
    private func readWatched() -> Bool {
        let deadline = Date().addingTimeInterval(Self.mostSecondsWatched)
        for index in known.indices {
            var walk = Walk(deadline: deadline, cancelled: cancelled)
            if known[index].nodes < Self.smallWindowNodes {
                guard let root = walk.node(known[index].element, path: [], inTile: false) else {
                    if !walk.isCutShort { return false }
                    known[index].window.isCutShort = true
                    continue
                }
                known[index].window = TeamsWindow(root: root, isCutShort: walk.isCutShort)
                known[index].nodes = walk.count
                known[index].watched = walk.watched
                continue
            }
            var isCutShort = false
            for part in known[index].watched {
                guard var node = walk.node(part.element, path: part.path, inTile: !part.isArea, withChildren: !part.isArea) else {
                    if !walk.isCutShort { return false }
                    isCutShort = true
                    break
                }
                if part.isArea {
                    guard TeamsCallParser.shareSign(of: node) != nil else { return false }
                    node.children = known[index].window.root[path: part.path]?.children ?? []
                }
                known[index].window.root[path: part.path] = node
            }
            known[index].window.isCutShort = isCutShort || walk.isCutShort
        }
        return true
    }

    private func currentApp() -> AXUIElement? {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }
        guard let running else {
            forgetApp()
            return nil
        }
        if let app, pid == running.processIdentifier { return app }
        forgetApp()
        let element = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
        // Web based apps build their element tree only on request.
        AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        app = element
        pid = running.processIdentifier
        return element
    }

    private static func copy(_ name: String, of element: AXUIElement) -> AnyObject? {
        var value: AnyObject?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }

    private static func bool(_ name: String, of element: AXUIElement) -> Bool {
        (copy(name, of: element) as? Bool) ?? false
    }

    /// Reads one window, with a limit on elements and time.
    private struct Walk {
        let deadline: Date
        let cancelled: OSAllocatedUnfairLock<Bool>
        var count = 0
        var watched: [Watched] = []
        var isCutShort = false

        private static let attributes = [
            kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, "AXDOMIdentifier", "AXDOMClassList",
            kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
        ]

        init(deadline: Date, cancelled: OSAllocatedUnfairLock<Bool>) {
            self.deadline = deadline
            self.cancelled = cancelled
        }

        mutating func node(_ element: AXUIElement, path: [Int], inTile: Bool, withChildren: Bool = true) -> TeamsWindowNode? {
            guard count < TeamsWindowReader.mostNodes, path.count <= TeamsWindowReader.mostDepth, Date() < deadline, !cancelled.withLock({ $0 }) else {
                isCutShort = true
                return nil
            }
            count += 1
            var raw: CFArray?
            let error = AXUIElementCopyMultipleAttributeValues(element, Self.attributes as CFArray, AXCopyMultipleAttributeOptions(), &raw)
            guard error == .success, let values = raw as? [AnyObject], values.count == Self.attributes.count else {
                // An element that went away is normal, a slow Teams is not.
                if error == .cannotComplete { isCutShort = true }
                return nil
            }
            var node = TeamsWindowNode()
            node.role = values[0] as? String ?? ""
            node.subrole = values[1] as? String ?? ""
            node.title = values[2] as? String ?? ""
            node.label = values[3] as? String ?? ""
            node.domID = values[4] as? String ?? ""
            node.classes = values[5] as? [String] ?? []
            node.frame = CGRect(origin: Self.point(values[6]), size: Self.size(values[7]))
            // What is typed or listed in a menu is none of Roger's business.
            guard !TeamsCallParser.skippedRoles.contains(node.role) else { return node }
            guard withChildren else { return node }
            let isInTile = inTile || node.role == "AXMenuItem"
            if isInTile, node.role == "AXStaticText" {
                node.value = TeamsWindowReader.copy(kAXValueAttribute, of: element) as? String ?? ""
            }
            for child in values[8] as? [AXUIElement] ?? [] {
                guard !isCutShort else { break }
                if let child = self.node(child, path: path + [node.children.count], inTile: isInTile) { node.children.append(child) }
            }
            if !inTile, TeamsCallParser.isTile(node) {
                watched.append(Watched(element: element, path: path, isArea: false))
            } else if TeamsCallParser.shareSign(of: node) != nil {
                watched.append(Watched(element: element, path: path, isArea: true))
            }
            return node
        }

        private static func point(_ value: AnyObject) -> CGPoint {
            var point = CGPoint.zero
            if CFGetTypeID(value) == AXValueGetTypeID() { AXValueGetValue(value as! AXValue, .cgPoint, &point) }
            return point
        }

        private static func size(_ value: AnyObject) -> CGSize {
            var size = CGSize.zero
            if CFGetTypeID(value) == AXValueGetTypeID() { AXValueGetValue(value as! AXValue, .cgSize, &size) }
            return size
        }
    }
}
