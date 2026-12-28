import CoreGraphics
import Foundation

/// One element of a Teams window as read over Accessibility. A plain value,
/// so the rules in `TeamsCallParser` can be tested without Teams.
struct TeamsWindowNode: Sendable, Equatable {
    var role = ""
    var subrole = ""
    var title = ""
    var label = ""
    /// Only read for static text inside a tile (the written name).
    var value = ""
    var domID = ""
    var classes: [String] = []
    /// Screen points, origin at the top left.
    var frame: CGRect = .zero
    var children: [TeamsWindowNode] = []

    /// The text that names the element: the title, else the description.
    var text: String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? label.trimmingCharacters(in: .whitespacesAndNewlines) : title
    }

    /// Visits the element and everything below it, parents first. Return
    /// false to leave out what is below an element.
    func walk(depth: Int = 0, _ visit: (TeamsWindowNode, Int) -> Bool) {
        guard visit(self, depth) else { return }
        for child in children { child.walk(depth: depth + 1, visit) }
    }

    /// The element at child indexes from here down.
    subscript(path path: [Int]) -> TeamsWindowNode? {
        get {
            guard let first = path.first else { return self }
            return children.indices.contains(first) ? children[first][path: Array(path.dropFirst())] : nil
        }
        set {
            guard let first = path.first else {
                if let newValue { self = newValue }
                return
            }
            if children.indices.contains(first) { children[first][path: Array(path.dropFirst())] = newValue }
        }
    }

    func contains(where matches: (TeamsWindowNode) -> Bool) -> Bool {
        matches(self) || children.contains { $0.contains(where: matches) }
    }
}

/// One window of Teams at one moment.
struct TeamsWindow: Sendable, Equatable {
    var root: TeamsWindowNode
    /// Minimized, or Teams is hidden. Teams then leaves the frame on whoever
    /// spoke last, so nothing in the window can be trusted.
    var isAway = false
    /// The window was too big or too slow to read completely.
    var isCutShort = false
}
