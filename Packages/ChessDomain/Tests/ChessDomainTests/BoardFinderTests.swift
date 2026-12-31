// Chessmaster — GPL-3.0-or-later
import Foundation
import Testing
@testable import ChessDomain

/// Drawn boards; the finder was also measured on 80 real phone photos (CLAUDE.md).
struct BoardFinderTests {
    typealias Point = BoardFinder.Point
    let w = 450, h = 600

    /// A board with these corners (clockwise from the top left one) on a grey
    /// table, with blobs on some squares for the men.
    func draw(_ c: [Point], light: Double = 220, dark: Double = 90, men: Bool = true) -> [UInt8] {
        // Unit square to quadrilateral.
        let dx1 = c[1].x - c[2].x, dx2 = c[3].x - c[2].x, dx3 = c[0].x - c[1].x + c[2].x - c[3].x
        let dy1 = c[1].y - c[2].y, dy2 = c[3].y - c[2].y, dy3 = c[0].y - c[1].y + c[2].y - c[3].y
        let den = dx1 * dy2 - dx2 * dy1, g = (dx3 * dy2 - dx2 * dy3) / den, k = (dx1 * dy3 - dx3 * dy1) / den
        let a = c[1].x - c[0].x + g * c[1].x, b = c[3].x - c[0].x + k * c[3].x
        let d = c[1].y - c[0].y + g * c[1].y, e = c[3].y - c[0].y + k * c[3].y
        var out = [UInt8](repeating: 0, count: w * h)
        for py in 0..<h { for px in 0..<w {
            var sum = 0.0
            for (sx, sy) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
                // Solve for the point on the board.
                let x = Double(px) + sx, y = Double(py) + sy
                let m00 = a - x * g, m01 = b - x * k, m10 = d - y * g, m11 = e - y * k
                let det = m00 * m11 - m01 * m10, rx = x - c[0].x, ry = y - c[0].y
                let u = (rx * m11 - m01 * ry) / det * 8, v = (m00 * ry - rx * m10) / det * 8
                if u >= 0, v >= 0, u < 8, v < 8 {
                    let i = Int(u), j = Int(v)
                    let man = men && (j < 2 || j > 5) && hypot(u - Double(i) - 0.5, v - Double(j) - 0.5) < 0.33
                    sum += man ? (j < 2 ? 30 : 250) : (i + j) % 2 == 0 ? light : dark
                } else { sum += 140 }
            }
            out[py * w + px] = UInt8(sum / 4)
        } }
        return out
    }

    func expect(_ corners: [Point], light: Double = 220, dark: Double = 90, _ at: SourceLocation = #_sourceLocation) throws {
        let found = try #require(BoardFinder.find(draw(corners, light: light, dark: dark), width: w, height: h), sourceLocation: at)
        for b in corners {
            #expect(found.contains { hypot($0.x - b.x, $0.y - b.y) < 6 }, "\(b) not in \(found)", sourceLocation: at)
        }
    }

    @Test func findsTheBoard() throws {
        try expect([Point(60, 140), Point(390, 140), Point(390, 470), Point(60, 470)])
        try expect([Point(110, 160), Point(340, 170), Point(410, 440), Point(40, 420)]) // from the player's seat
        try expect([Point(230, 100), Point(420, 290), Point(225, 480), Point(35, 285)]) // turned
        try expect([Point(60, 140), Point(390, 140), Point(390, 470), Point(60, 470)], light: 250, dark: 200) // pale
    }

    @Test func placesABoardThatIsPartlyOut() throws {
        try expect([Point(-60, 140), Point(300, 140), Point(300, 500), Point(-60, 500)])
    }

    @Test func seesNoBoardWhereThereIsNone() {
        #expect(BoardFinder.find([UInt8](repeating: 128, count: w * h), width: w, height: h) == nil)
        let noise = (0..<(w * h)).map { UInt8(truncatingIfNeeded: ($0 &* 2_654_435_761) >> 11) }
        #expect(BoardFinder.find(noise, width: w, height: h) == nil)
        let stripes = (0..<(w * h)).map { UInt8($0 % w / 30 % 2 == 0 ? 60 : 200) }
        #expect(BoardFinder.find(stripes, width: w, height: h) == nil)
    }

    // MARK: - The hints

    func box(_ x: Double, _ y: Double, _ size: Double) -> [Point] {
        [Point(x, y), Point(x + size, y), Point(x + size, y + size), Point(x, y + size)]
    }
    func advice(_ p: [Point]) -> BoardGuide.Hint { BoardGuide.advice(p, 450, 600) }

    @Test func saysHowToMove() {
        #expect(advice(box(60, 140, 330)) == .hold)
        #expect(advice(box(-20, 140, 330)) == .left)
        #expect(advice(box(140, 140, 330)) == .right)
        #expect(advice(box(60, 5, 330)) == .up)
        #expect(advice(box(60, 290, 330)) == .down)
        #expect(advice(box(-10, 100, 470)) == .back)
        #expect(advice(box(150, 200, 150)) == .closer)
        #expect(advice([Point(170, 250), Point(280, 250), Point(400, 350), Point(50, 350)]) == .above)
    }

    @Test func shootsOnceTheBoardIsStill() {
        var guide = BoardGuide()
        func see(_ p: [Point]?, _ t: Double) -> BoardGuide.Hint { guide.see(p, width: 450, height: 600, at: t) }
        #expect(see(box(60, 140, 330), 0) == .hold)
        #expect(see(box(62, 141, 330), 0.4) == .hold)
        #expect(see(box(100, 141, 330), 0.6) == .hold) // moved: starts over
        #expect(see(box(100, 141, 330), 1.2) == .hold)
        #expect(see(nil, 1.25) == .hold) // one bad picture
        #expect(see(box(101, 141, 330), 1.35) == .shoot)
        #expect(see(nil, 2) == .search)
        #expect(guide.corners.isEmpty)
        #expect(see(box(-20, 140, 330), 2.1) == .search) // not before it lasts
        #expect(see(box(-20, 140, 330), 2.4) == .left)
    }
}
