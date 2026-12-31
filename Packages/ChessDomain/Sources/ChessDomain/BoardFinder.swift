// Chessmaster — GPL-3.0-or-later
import Foundation

/// Finds a chess board in a small grey camera picture, on the phone and without
/// AI: it looks for the points where four squares meet, joins them into a grid,
/// and slides an 8x8 window to where the squares alternate best.
/// Android has the same code in BoardFinder.kt; keep the two in step.
public enum BoardFinder {
    public struct Point: Equatable, Sendable {
        public var x: Double, y: Double
        public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    }

    /// Where the four squares around a point meet: two edge directions and the
    /// light/dark ring around it.
    private struct Cross {
        var p: Point
        var ring: UInt16
        var contrast: Double
        var a: Double, b: Double

        /// Is the square in this direction a light one?
        func light(_ angle: Double) -> Bool {
            let k = Int((angle / (2 * .pi) * 16).rounded())
            return ring >> UInt16(((k % 16) + 16) % 16) & 1 == 1
        }
    }

    private struct Cell: Hashable { var i: Int, j: Int }
    private struct Node { var cross: Int; var u: Point; var v: Point }

    /// The board's four outer corners, clockwise on screen from the top left
    /// one, in pixels. They may lie outside the picture. Nil: no board seen.
    /// `pixels` is one byte per pixel, row by row; about 480 on the long side.
    public static func find(_ pixels: [UInt8], width w: Int, height h: Int) -> [Point]? {
        guard w >= 64, h >= 64, pixels.count >= w * h else { return nil }
        let img = blurred(pixels, w, h)
        let crosses = findCrosses(img, w, h)
        guard crosses.count >= 12 else { return nil }

        // A start can go wrong (a step to the wrong point slants the whole
        // grid), so several are tried and the clearest board wins.
        var best: (corners: [Point], score: Double)?
        var grids = 0
        for seed in crosses.indices {
            let grid = grow(seed, crosses)
            guard grid.count >= 9 else { continue }
            grids += 1
            // All the points, or only the ones around the start when a far one is off.
            for reach in [90, 2] {
                guard let board = fit(grid, reach, crosses, img, w, h) else { continue }
                if board.score > best?.score ?? 0 { best = board }
                if board.score > 85 { break }
            }
            if best?.score ?? 0 > 85 { break }
            if grids >= 24 { break }
        }
        return best?.corners
    }

    /// One flat grid through the points up to `reach` steps from the start, then
    /// again and again: picking up points missed before, dropping stray ones.
    private static func fit(_ grid: [Cell: Node], _ reach: Int, _ crosses: [Cross], _ img: [Int32], _ w: Int, _ h: Int) -> (corners: [Point], score: Double)? {
        guard let seed = grid[Cell(i: 0, j: 0)] else { return nil }
        let originLight = crosses[seed.cross].light(middle(seed.u, seed.v))
        let all = grid.map { ($0.key, crosses[$0.value.cross].p) }
        let near = all.filter { abs($0.0.i) <= reach && abs($0.0.j) <= reach }
        var match = grid.mapValues(\.cross)
        guard var map = Homography(near) else { return nil }
        for _ in 0..<5 {
            let i0 = max(match.keys.map(\.i).min()! - 2, -8), i1 = min(match.keys.map(\.i).max()! + 2, 8)
            let j0 = max(match.keys.map(\.j).min()! - 2, -8), j1 = min(match.keys.map(\.j).max()! + 2, 8)
            guard i0 <= i1, j0 <= j1 else { return nil }
            var next: [Cell: Int] = [:]
            for i in i0...i1 { for j in j0...j1 {
                guard let p = map.at(Double(i), Double(j)), let r = map.at(Double(i) + 1, Double(j)), let d = map.at(Double(i), Double(j) + 1),
                      p.x > 0, p.y > 0, p.x < Double(w), p.y < Double(h) else { continue }
                let reach = 0.22 * min(distance(p, r), distance(p, d))
                let turn = middle(Point(r.x - p.x, r.y - p.y), Point(d.x - p.x, d.y - p.y))
                let light = originLight == ((i + j) & 1 == 0)
                if let c = nearest(crosses, p, reach, { $0.light(turn) == light }) { next[Cell(i: i, j: j)] = c }
            } }
            guard next.count >= 9, let better = Homography(next.map { ($0.key, crosses[$0.value].p) }) else { return nil }
            let settled = next == match
            match = next
            map = better
            if settled { break }
        }
        guard let (i, j, score) = window(img, w, h, map, match, crosses, originLight) else { return nil }
        let raw = [(i, j), (i + 8, j), (i + 8, j + 8), (i, j + 8)].compactMap { map.at(Double($0.0), Double($0.1)) }
        guard raw.count == 4 else { return nil }
        // A sliver, or a board mostly out of the picture, is a stray pattern.
        let sides = (0..<4).map { distance(raw[$0], raw[($0 + 1) % 4]) }
        let x = raw.reduce(0) { $0 + $1.x } / 4, y = raw.reduce(0) { $0 + $1.y } / 4
        guard sides.min()! > 48, sides.min()! > 0.2 * sides.max()!, x > 0, y > 0, x < Double(w), y < Double(h) else { return nil }
        return (clockwise(raw), score)
    }

    /// A camera picture made small enough for `find`: about 480 to 720 on the
    /// long side. `stride`: bytes from one row to the next.
    public static func shrink(_ src: UnsafePointer<UInt8>, width: Int, height: Int, stride: Int) -> (pixels: [UInt8], width: Int, height: Int) {
        let n = max(1, Int((Double(max(width, height)) / 600).rounded())), w = width / n, h = height / n
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            var sum = 0
            for dy in 0..<n { for dx in 0..<n { sum += Int(src[(y * n + dy) * stride + x * n + dx]) } }
            out[y * w + x] = UInt8(sum / (n * n))
        } }
        return (out, w, h)
    }

    // MARK: - Points where four squares meet

    private static func blurred(_ src: [UInt8], _ w: Int, _ h: Int) -> [Int32] {
        var row = [Int32](repeating: 0, count: w * h), out = row
        src.withUnsafeBufferPointer { s in
            row.withUnsafeMutableBufferPointer { r in
                out.withUnsafeMutableBufferPointer { o in
                    for y in 0..<h { for x in 1..<(w - 1) {
                        let k = y * w + x
                        r[k] = Int32(s[k - 1]) + 2 * Int32(s[k]) + Int32(s[k + 1])
                    } }
                    for y in 1..<(h - 1) { for x in 1..<(w - 1) {
                        let k = y * w + x
                        o[k] = (r[k - w] + 2 * r[k] + r[k + w]) / 16
                    } }
                }
            }
        }
        return out
    }

    private static func findCrosses(_ img: [Int32], _ w: Int, _ h: Int) -> [Cross] {
        let m = 9, reach = 3
        var saddle = [Int32](repeating: 0, count: w * h)
        img.withUnsafeBufferPointer { g in
            saddle.withUnsafeMutableBufferPointer { s in
                for y in m..<(h - m) { for x in m..<(w - m) {
                    let k = y * w + x, c = 2 * g[k]
                    let xx = g[k - 3] + g[k + 3] - c, yy = g[k - 3 * w] + g[k + 3 * w] - c
                    let xy = (g[k + 2 * w + 2] + g[k - 2 * w - 2] - g[k - 2 * w + 2] - g[k + 2 * w - 2]) / 2
                    s[k] = xy * xy - xx * yy
                } }
            }
        }
        var found: [(Int32, Cross)] = []
        for y in m..<(h - m) { for x in m..<(w - m) {
            let k = y * w + x, s = saddle[k]
            guard s > 250 else { continue }
            var top = true
            search: for dy in -reach...reach { for dx in -reach...reach where (dx, dy) != (0, 0) {
                let o = saddle[k + dy * w + dx]
                if o > s || (o == s && (dy, dx) < (0, 0)) { top = false; break search }
            } }
            if top, let cross = cross(img, w, x, y) { found.append((s, cross)) }
        } }
        return found.sorted { $0.0 > $1.0 }.prefix(400).map(\.1)
    }

    private static func cross(_ img: [Int32], _ w: Int, _ x: Int, _ y: Int) -> Cross? {
        var v = [Double](repeating: 0, count: 16)
        for k in 0..<16 {
            let t = Double(k) * .pi / 8
            v[k] = sample(img, w, Double(x) + 5 * cos(t), Double(y) + 5 * sin(t))
        }
        let low = v.min()!, high = v.max()!, mid = (low + high) / 2
        guard high - low > 22 else { return nil }
        var ring: UInt16 = 0, turns: [Double] = []
        for k in 0..<16 {
            if v[k] > mid { ring |= 1 << UInt16(k) }
            let n = v[(k + 1) % 16]
            if (v[k] > mid) != (n > mid) { turns.append((Double(k) + (mid - v[k]) / (n - v[k])) * .pi / 8) }
        }
        guard turns.count == 4 else { return nil }
        let skewA = turns[2] - turns[0] - .pi, skewB = turns[3] - turns[1] - .pi
        guard abs(skewA) < 0.7, abs(skewB) < 0.7 else { return nil }
        let a = turns[0] + skewA / 2, b = turns[1] + skewB / 2
        guard b - a > 0.35, b - a < .pi - 0.35 else { return nil }
        return Cross(p: Point(Double(x), Double(y)), ring: ring, contrast: high - low, a: a, b: b)
    }

    private static func sample(_ img: [Int32], _ w: Int, _ x: Double, _ y: Double) -> Double {
        let x0 = Int(x), y0 = Int(y), fx = x - Double(x0), fy = y - Double(y0), k = y0 * w + x0
        let top = Double(img[k]) * (1 - fx) + Double(img[k + 1]) * fx
        let low = Double(img[k + w]) * (1 - fx) + Double(img[k + w + 1]) * fx
        return top * (1 - fy) + low * fy
    }

    // MARK: - The grid

    private static func grow(_ seed: Int, _ crosses: [Cross]) -> [Cell: Node] {
        let s = crosses[seed]
        func step(_ angle: Double) -> Point? {
            var best: Point?, near = 130.0
            for c in crosses {
                let d = Point(c.p.x - s.p.x, c.p.y - s.p.y), len = (d.x * d.x + d.y * d.y).squareRoot()
                guard len > 7, len < near else { continue }
                // Either way along the edge; stored as the forward step.
                let along = d.x * cos(angle) + d.y * sin(angle), off = abs(d.y * cos(angle) - d.x * sin(angle))
                guard off < 0.16 * abs(along), c.light((s.a + s.b) / 2) != s.light((s.a + s.b) / 2) else { continue }
                near = len
                best = along > 0 ? d : Point(-d.x, -d.y)
            }
            return best
        }
        guard let u = step(s.a), let v = step(s.b) else { return [:] }
        var grid = [Cell(i: 0, j: 0): Node(cross: seed, u: u, v: v)], queue = [Cell(i: 0, j: 0)], taken: Set<Int> = [seed]
        var at = 0
        while at < queue.count, grid.count < 90 {
            let cell = queue[at], node = grid[cell]!, from = crosses[node.cross]
            at += 1
            for (di, dj) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let to = Cell(i: cell.i + di, j: cell.j + dj)
                guard grid[to] == nil else { continue }
                let side = di != 0 ? node.u : node.v, sign = Double(di + dj)
                let guess = Point(from.p.x + sign * side.x, from.p.y + sign * side.y)
                let turn = middle(node.u, node.v), light = from.light(turn)
                let reach = 0.3 * (side.x * side.x + side.y * side.y).squareRoot()
                guard let c = nearest(crosses, guess, reach, { $0.light(turn) != light }), !taken.contains(c) else { continue }
                let real = Point(sign * (crosses[c].p.x - from.p.x), sign * (crosses[c].p.y - from.p.y))
                grid[to] = Node(cross: c, u: di != 0 ? real : node.u, v: di != 0 ? node.v : real)
                taken.insert(c)
                queue.append(to)
            }
        }
        return grid
    }

    private static func nearest(_ crosses: [Cross], _ p: Point, _ reach: Double, _ fits: (Cross) -> Bool) -> Int? {
        var best: Int?, near = reach
        for (k, c) in crosses.enumerated() where abs(c.p.x - p.x) < near && abs(c.p.y - p.y) < near {
            let d = distance(c.p, p)
            if d < near, fits(c) { near = d; best = k }
        }
        return best
    }

    /// The direction halfway between two steps: into the square they span.
    private static func middle(_ u: Point, _ v: Point) -> Double {
        let lu = max((u.x * u.x + u.y * u.y).squareRoot(), 1e-9), lv = max((v.x * v.x + v.y * v.y).squareRoot(), 1e-9)
        return atan2(u.y / lu + v.y / lv, u.x / lu + v.x / lv)
    }

    private static func distance(_ a: Point, _ b: Point) -> Double {
        ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
    }

    // MARK: - Which 8x8 squares are the board

    /// Inside the board every line between two squares has light on one side and
    /// dark on the other, the right way round, and every square is as light or
    /// dark as it should be. Outside the board that fails: a plain table is
    /// neither, whatever it does along the edge.
    private static func window(_ img: [Int32], _ w: Int, _ h: Int, _ map: Homography, _ match: [Cell: Int],
                               _ crosses: [Cross], _ originLight: Bool) -> (Int, Int, Double)? {
        let i0 = match.keys.map(\.i).min()! - 8, i1 = match.keys.map(\.i).max()! + 8
        let j0 = match.keys.map(\.j).min()! - 8, j1 = match.keys.map(\.j).max()! + 8
        let contrasts = match.values.map { crosses[$0].contrast }.sorted()
        let full = 0.4 * contrasts[contrasts.count / 2]
        let cols = i1 - i0 + 1, rows = j1 - j0 + 1
        // [0] the line on the square's left, [1] the one above it.
        var lines = [[Double?]](repeating: [Double?](repeating: nil, count: cols * rows), count: 2)
        func value(_ x: Double, _ y: Double) -> Double? {
            guard let p = map.at(x, y), p.x >= 1, p.y >= 1, p.x < Double(w - 2), p.y < Double(h - 2) else { return nil }
            return sample(img, w, p.x, p.y)
        }
        for i in i0...i1 { for j in j0...j1 {
            let sign = originLight == ((i + j) & 1 == 0) ? 1.0 : -1.0
            for axis in 0...1 {
                var sum = 0.0, n = 0.0
                for t in [0.2, 0.5, 0.8] {
                    let x = Double(i), y = Double(j)
                    let a = axis == 0 ? value(x + 0.2, y + t) : value(x + t, y + 0.2)
                    let b = axis == 0 ? value(x - 0.2, y + t) : value(x + t, y - 0.2)
                    guard let a, let b else { continue }
                    sum += min(max(sign * (a - b) / full, -1), 1)
                    n += 1
                }
                if n == 3 { lines[axis][(i - i0) * rows + j - j0] = sum / n }
            }
        } }
        // The squares, against the usual light and dark on this board.
        var shades = [Double?](repeating: nil, count: cols * rows), lights: [Double] = [], darks: [Double] = []
        for i in i0...i1 { for j in j0...j1 {
            // Near the square's corners, where a man standing on it hides least.
            let v = [(0.2, 0.2), (0.8, 0.2), (0.2, 0.8), (0.8, 0.8)].compactMap { value(Double(i) + $0.0, Double(j) + $0.1) }.sorted()
            guard v.count == 4 else { continue }
            let shade = (v[1] + v[2]) / 2
            shades[(i - i0) * rows + j - j0] = shade
            if match[Cell(i: i, j: j)] != nil {
                if originLight == ((i + j) & 1 == 0) { lights.append(shade) } else { darks.append(shade) }
            }
        } }
        guard !lights.isEmpty, !darks.isEmpty else { return nil }
        let light = lights.sorted()[lights.count / 2], dark = darks.sorted()[darks.count / 2]
        guard light > dark else { return nil }
        for i in i0...i1 { for j in j0...j1 {
            let k = (i - i0) * rows + j - j0
            guard let v = shades[k] else { continue }
            let sign = originLight == ((i + j) & 1 == 0) ? 1.0 : -1.0
            shades[k] = min(max(sign * (v - (light + dark) / 2) / (0.3 * (light - dark)), -1), 1)
        } }
        var best: (Int, Int, Double)?, top = 0.0
        for i in i0...(i1 - 7) { for j in j0...(j1 - 7) {
            var score = 0.0, sum = 0.0, seen = 0.0
            for a in 0..<8 { for b in 0..<8 {
                let k = (i + a - i0) * rows + j + b - j0
                if let e = shades[k] { score += e - 0.35 }
                for axis in 0...1 where (axis == 0 ? a : b) > 0 {
                    if let e = lines[axis][k] { score += e - 0.35; sum += e; seen += 1 }
                }
            } }
            if score > top, seen >= 40, sum / seen > 0.55 { top = score; best = (i, j, score) }
        } }
        return best
    }

    private static func clockwise(_ p: [Point]) -> [Point] {
        let area = (0..<4).reduce(0.0) { $0 + p[$1].x * p[($1 + 1) % 4].y - p[($1 + 1) % 4].x * p[$1].y }
        let ring = area > 0 ? p : p.reversed()
        let first = ring.indices.min { ring[$0].x + ring[$0].y < ring[$1].x + ring[$1].y }!
        return (0..<4).map { ring[(first + $0) % 4] }
    }

    /// Grid coordinates to picture pixels, as a camera sees a flat board.
    private struct Homography {
        private var m = [Double](repeating: 0, count: 8)
        private var gx = 0.0, gy = 0.0

        /// Least squares through all the points; needs four or more.
        init?(_ pairs: [(Cell, Point)]) {
            guard pairs.count >= 4 else { return nil }
            gx = pairs.reduce(0) { $0 + Double($1.0.i) } / Double(pairs.count)
            gy = pairs.reduce(0) { $0 + Double($1.0.j) } / Double(pairs.count)
            var a = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
            for (cell, p) in pairs {
                let x = (Double(cell.i) - gx) / 4, y = (Double(cell.j) - gy) / 4, u = p.x / 256, v = p.y / 256
                for (r, t) in [([x, y, 1, 0, 0, 0, -u * x, -u * y], u), ([0, 0, 0, x, y, 1, -v * x, -v * y], v)] {
                    for i in 0..<8 where r[i] != 0 {
                        for j in 0..<8 { a[i][j] += r[i] * r[j] }
                        a[i][8] += r[i] * t
                    }
                }
            }
            for c in 0..<8 {
                let pivot = (c..<8).max { abs(a[$0][c]) < abs(a[$1][c]) }!
                guard abs(a[pivot][c]) > 1e-9 else { return nil }
                a.swapAt(c, pivot)
                for r in 0..<8 where r != c {
                    let f = a[r][c] / a[c][c]
                    if f != 0 { for k in c...8 { a[r][k] -= f * a[c][k] } }
                }
            }
            for i in 0..<8 { m[i] = a[i][8] / a[i][i] }
        }

        func at(_ i: Double, _ j: Double) -> Point? {
            let x = (i - gx) / 4, y = (j - gy) / 4, d = m[6] * x + m[7] * y + 1
            guard d > 0.05 else { return nil }
            return Point((m[0] * x + m[1] * y + m[2]) / d * 256, (m[3] * x + m[4] * y + m[5]) / d * 256)
        }
    }
}
