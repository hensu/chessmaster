// Chessmaster — GPL-3.0-or-later
import Foundation

/// Turns what BoardFinder sees, picture after picture, into one hint for the
/// player, and says when to take the photo.
/// Android has the same code in BoardGuide.kt; keep the two in step.
public struct BoardGuide: Sendable {
    public enum Hint: String, Sendable, CaseIterable {
        case search, left, right, up, down, back, closer, above, hold, shoot

        public var text: String {
            switch self {
            case .search: "Point the camera at the board"
            case .left: "Move left"
            case .right: "Move right"
            case .up: "Move up"
            case .down: "Move down"
            case .back: "Back up a little"
            case .closer: "Come closer"
            case .above: "Hold the phone more above the board"
            case .hold, .shoot: "Hold still"
            }
        }
    }

    public private(set) var hint = Hint.search
    /// The board's corners as last seen, 0 to 1 across and down the picture.
    public private(set) var corners: [BoardFinder.Point] = []

    private static let holdFor = 0.7
    private var seenAt = -Double.infinity
    private var next = Hint.search, nextSince = 0.0
    private var anchor: [BoardFinder.Point] = [], heldSince = 0.0

    public init() {}

    /// `found`: BoardFinder's corners in pixels, nil when no board was seen.
    /// `time` in seconds. `.shoot` comes once; the caller takes the photo.
    public mutating func see(_ found: [BoardFinder.Point]?, width: Double, height: Double, at time: Double) -> Hint {
        guard let found, found.count == 4 else {
            // One missed picture is no news.
            if time - seenAt > 0.4 {
                corners = []
                anchor = []
                show(.search, time)
            }
            return hint
        }
        seenAt = time
        corners = found.map { .init($0.x / width, $0.y / height) }
        let wish = Self.advice(found, width, height)
        guard wish == .hold else {
            anchor = []
            show(wish, time)
            return hint
        }
        let steady = anchor.count == 4 && zip(anchor, found).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 0.03 * width }
        if !steady {
            anchor = found
            heldSince = time
        }
        hint = .hold
        next = .hold
        if time - heldSince >= Self.holdFor {
            anchor = []
            hint = .shoot
        }
        return hint
    }

    /// A new hint has to last a moment, so the words don't flicker.
    private mutating func show(_ wish: Hint, _ time: Double) {
        if wish != next { next = wish; nextSince = time }
        if hint == .hold || hint == .shoot || time - nextSince >= 0.25 { hint = wish }
    }

    /// What one picture asks for; `.hold` = good enough to read. The limits come
    /// from phone photos the reader got right.
    static func advice(_ p: [BoardFinder.Point], _ width: Double, _ height: Double) -> Hint {
        let xs = p.map(\.x), ys = p.map(\.y)
        let x0 = xs.min()!, x1 = xs.max()!, y0 = ys.min()!, y1 = ys.max()!
        // Room at the top for the men standing on the far row.
        let left = x0 < 0.02 * width, right = x1 > 0.98 * width, up = y0 < 0.05 * height, down = y1 > 0.98 * height
        if (left && right) || (up && down) || x1 - x0 > 0.96 * width || y1 - y0 > 0.93 * height { return .back }
        if left { return .left }
        if right { return .right }
        if up { return .up }
        if down { return .down }
        if max((x1 - x0) / width, (y1 - y0) / height) < 0.6 { return .closer }
        func length(_ a: Int, _ b: Int) -> Double { hypot(p[a].x - p[b].x, p[a].y - p[b].y) }
        let sides = [length(0, 1), length(1, 2), length(2, 3), length(3, 0)], across = [length(0, 2), length(1, 3)]
        if min(sides.min()! / sides.max()!, across.min()! / across.max()!) < 0.48 { return .above }
        return .hold
    }
}
