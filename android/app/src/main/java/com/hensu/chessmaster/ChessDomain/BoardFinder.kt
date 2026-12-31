// ChessDomain — Chessmaster (Android)
// GPL-3.0-or-later

package com.hensu.chessmaster

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * Finds a chess board in a small grey camera picture, on the phone and without
 * AI: it looks for the points where four squares meet, joins them into a grid,
 * and slides an 8x8 window to where the squares alternate best.
 * iOS has the same code in BoardFinder.swift; keep the two in step.
 */
object BoardFinder {
    data class Point(val x: Double, val y: Double)

    /** A small grey picture, one byte per pixel, row by row. */
    class Picture(val pixels: ByteArray, val width: Int, val height: Int)

    /**
     * Where the four squares around a point meet: two edge directions and the
     * light/dark ring around it.
     */
    private class Cross(val p: Point, val ring: Int, val contrast: Double, val a: Double, val b: Double) {
        /** Is the square in this direction a light one? */
        fun light(angle: Double): Boolean {
            val k = (angle / (2 * PI) * 16).roundToInt()
            return ring shr (((k % 16) + 16) % 16) and 1 == 1
        }
    }

    private data class Cell(val i: Int, val j: Int)
    private class Node(val cross: Int, val u: Point, val v: Point)
    private class Board(val corners: List<Point>, val score: Double)

    /**
     * The board's four outer corners, clockwise on screen from the top left
     * one, in pixels. They may lie outside the picture. Null: no board seen.
     */
    fun find(picture: Picture): List<Point>? {
        val w = picture.width
        val h = picture.height
        if (w < 64 || h < 64 || picture.pixels.size < w * h) return null
        val img = blurred(picture.pixels, w, h)
        val crosses = findCrosses(img, w, h)
        if (crosses.size < 12) return null

        // A start can go wrong (a step to the wrong point slants the whole
        // grid), so several are tried and the clearest board wins.
        var best: Board? = null
        var grids = 0
        for (seed in crosses.indices) {
            val grid = grow(seed, crosses)
            if (grid.size < 9) continue
            grids += 1
            // All the points, or only the ones around the start when a far one is off.
            for (reach in intArrayOf(90, 2)) {
                val board = fit(grid, reach, crosses, img, w, h) ?: continue
                if (board.score > (best?.score ?: 0.0)) best = board
                if (board.score > 85) break
            }
            if ((best?.score ?: 0.0) > 85 || grids >= 24) break
        }
        return best?.corners
    }

    /**
     * One flat grid through the points up to `reach` steps from the start, then
     * again and again: picking up points missed before, dropping stray ones.
     */
    private fun fit(grid: Map<Cell, Node>, reach: Int, crosses: List<Cross>, img: IntArray, w: Int, h: Int): Board? {
        val seed = grid[Cell(0, 0)] ?: return null
        val originLight = crosses[seed.cross].light(middle(seed.u, seed.v))
        val near = grid.filterKeys { abs(it.i) <= reach && abs(it.j) <= reach }.map { (cell, node) -> cell to crosses[node.cross].p }
        var match: Map<Cell, Int> = grid.mapValues { it.value.cross }
        var map = Homography.through(near) ?: return null
        for (round in 0 until 5) {
            val i0 = max(match.keys.minOf { it.i } - 2, -8)
            val i1 = min(match.keys.maxOf { it.i } + 2, 8)
            val j0 = max(match.keys.minOf { it.j } - 2, -8)
            val j1 = min(match.keys.maxOf { it.j } + 2, 8)
            if (i0 > i1 || j0 > j1) return null
            val next = HashMap<Cell, Int>()
            for (i in i0..i1) for (j in j0..j1) {
                val p = map.at(i.toDouble(), j.toDouble()) ?: continue
                val r = map.at(i + 1.0, j.toDouble()) ?: continue
                val d = map.at(i.toDouble(), j + 1.0) ?: continue
                if (p.x <= 0 || p.y <= 0 || p.x >= w || p.y >= h) continue
                val near2 = 0.22 * min(distance(p, r), distance(p, d))
                val turn = middle(Point(r.x - p.x, r.y - p.y), Point(d.x - p.x, d.y - p.y))
                val light = originLight == ((i + j) and 1 == 0)
                nearest(crosses, p, near2) { it.light(turn) == light }?.let { next[Cell(i, j)] = it }
            }
            if (next.size < 9) return null
            map = Homography.through(next.map { (cell, c) -> cell to crosses[c].p }) ?: return null
            val settled = next == match
            match = next
            if (settled) break
        }
        val (i, j, score) = window(img, w, h, map, match, crosses, originLight) ?: return null
        val raw = listOf(i to j, i + 8 to j, i + 8 to j + 8, i to j + 8).map { map.at(it.first.toDouble(), it.second.toDouble()) ?: return null }
        // A sliver, or a board mostly out of the picture, is a stray pattern.
        val sides = (0 until 4).map { distance(raw[it], raw[(it + 1) % 4]) }
        val x = raw.sumOf { it.x } / 4
        val y = raw.sumOf { it.y } / 4
        if (sides.min() <= 48 || sides.min() <= 0.2 * sides.max() || x <= 0 || y <= 0 || x >= w || y >= h) return null
        return Board(clockwise(raw), score)
    }

    /**
     * The brightness plane of a camera picture, turned upright (`rotation`: 0,
     * 90, 180 or 270 degrees clockwise) and made small enough for `find`: about
     * 480 to 720 on the long side. `stride`: bytes from one row to the next.
     */
    fun shrink(width: Int, height: Int, stride: Int, rotation: Int, at: (Int) -> Byte): Picture {
        val n = max(1, (max(width, height) / 600.0).roundToInt())
        val w = width / n
        val h = height / n
        val turned = rotation % 180 != 0
        val outW = if (turned) h else w
        val out = ByteArray(w * h)
        for (y in 0 until h) for (x in 0 until w) {
            var sum = 0
            for (dy in 0 until n) for (dx in 0 until n) sum += at((y * n + dy) * stride + x * n + dx).toInt() and 0xff
            val k = when (rotation) {
                90 -> x * outW + (h - 1 - y)
                180 -> (h - 1 - y) * outW + (w - 1 - x)
                270 -> (w - 1 - x) * outW + y
                else -> y * outW + x
            }
            out[k] = (sum / (n * n)).toByte()
        }
        return Picture(out, outW, if (turned) w else h)
    }

    // MARK: - Points where four squares meet

    private fun blurred(src: ByteArray, w: Int, h: Int): IntArray {
        val row = IntArray(w * h)
        val out = IntArray(w * h)
        for (y in 0 until h) for (x in 1 until w - 1) {
            val k = y * w + x
            row[k] = (src[k - 1].toInt() and 0xff) + 2 * (src[k].toInt() and 0xff) + (src[k + 1].toInt() and 0xff)
        }
        for (y in 1 until h - 1) for (x in 1 until w - 1) {
            val k = y * w + x
            out[k] = (row[k - w] + 2 * row[k] + row[k + w]) / 16
        }
        return out
    }

    private fun findCrosses(g: IntArray, w: Int, h: Int): List<Cross> {
        val m = 9
        val reach = 3
        val saddle = IntArray(w * h)
        for (y in m until h - m) for (x in m until w - m) {
            val k = y * w + x
            val c = 2 * g[k]
            val xx = g[k - 3] + g[k + 3] - c
            val yy = g[k - 3 * w] + g[k + 3 * w] - c
            val xy = (g[k + 2 * w + 2] + g[k - 2 * w - 2] - g[k - 2 * w + 2] - g[k + 2 * w - 2]) / 2
            saddle[k] = xy * xy - xx * yy
        }
        val found = ArrayList<Pair<Int, Cross>>()
        for (y in m until h - m) for (x in m until w - m) {
            val k = y * w + x
            val s = saddle[k]
            if (s <= 250) continue
            var top = true
            search@ for (dy in -reach..reach) for (dx in -reach..reach) {
                if (dx == 0 && dy == 0) continue
                val o = saddle[k + dy * w + dx]
                if (o > s || (o == s && (dy < 0 || (dy == 0 && dx < 0)))) { top = false; break@search }
            }
            if (top) cross(g, w, x, y)?.let { found.add(s to it) }
        }
        return found.sortedByDescending { it.first }.take(400).map { it.second }
    }

    private fun cross(img: IntArray, w: Int, x: Int, y: Int): Cross? {
        val v = DoubleArray(16) { sample(img, w, x + 5 * cos(it * PI / 8), y + 5 * sin(it * PI / 8)) }
        val low = v.min()
        val high = v.max()
        val mid = (low + high) / 2
        if (high - low <= 22) return null
        var ring = 0
        val turns = ArrayList<Double>(4)
        for (k in 0 until 16) {
            if (v[k] > mid) ring = ring or (1 shl k)
            val n = v[(k + 1) % 16]
            if ((v[k] > mid) != (n > mid)) turns.add((k + (mid - v[k]) / (n - v[k])) * PI / 8)
        }
        if (turns.size != 4) return null
        val skewA = turns[2] - turns[0] - PI
        val skewB = turns[3] - turns[1] - PI
        if (abs(skewA) >= 0.7 || abs(skewB) >= 0.7) return null
        val a = turns[0] + skewA / 2
        val b = turns[1] + skewB / 2
        if (b - a <= 0.35 || b - a >= PI - 0.35) return null
        return Cross(Point(x.toDouble(), y.toDouble()), ring, high - low, a, b)
    }

    private fun sample(img: IntArray, w: Int, x: Double, y: Double): Double {
        val x0 = floor(x).toInt()
        val y0 = floor(y).toInt()
        val fx = x - x0
        val fy = y - y0
        val k = y0 * w + x0
        return (img[k] * (1 - fx) + img[k + 1] * fx) * (1 - fy) + (img[k + w] * (1 - fx) + img[k + w + 1] * fx) * fy
    }

    // MARK: - The grid

    private fun grow(seed: Int, crosses: List<Cross>): Map<Cell, Node> {
        val s = crosses[seed]
        val inside = (s.a + s.b) / 2
        val light = s.light(inside)
        fun step(angle: Double): Point? {
            var best: Point? = null
            var near = 130.0
            for (c in crosses) {
                val d = Point(c.p.x - s.p.x, c.p.y - s.p.y)
                val len = hypot(d.x, d.y)
                if (len <= 7 || len >= near) continue
                // Either way along the edge; stored as the forward step.
                val along = d.x * cos(angle) + d.y * sin(angle)
                val off = abs(d.y * cos(angle) - d.x * sin(angle))
                if (off >= 0.16 * abs(along) || c.light(inside) == light) continue
                near = len
                best = if (along > 0) d else Point(-d.x, -d.y)
            }
            return best
        }
        val u = step(s.a) ?: return emptyMap()
        val v = step(s.b) ?: return emptyMap()
        val start = Cell(0, 0)
        val grid = hashMapOf(start to Node(seed, u, v))
        val queue = arrayListOf(start)
        val taken = hashSetOf(seed)
        var at = 0
        while (at < queue.size && grid.size < 90) {
            val cell = queue[at++]
            val node = grid.getValue(cell)
            val from = crosses[node.cross]
            for ((di, dj) in STEPS) {
                val to = Cell(cell.i + di, cell.j + dj)
                if (to in grid) continue
                val side = if (di != 0) node.u else node.v
                val sign = (di + dj).toDouble()
                val guess = Point(from.p.x + sign * side.x, from.p.y + sign * side.y)
                val turn = middle(node.u, node.v)
                val here = from.light(turn)
                val c = nearest(crosses, guess, 0.3 * hypot(side.x, side.y)) { it.light(turn) != here } ?: continue
                if (!taken.add(c)) continue
                val real = Point(sign * (crosses[c].p.x - from.p.x), sign * (crosses[c].p.y - from.p.y))
                grid[to] = Node(c, if (di != 0) real else node.u, if (di != 0) node.v else real)
                queue.add(to)
            }
        }
        return grid
    }

    private val STEPS = listOf(1 to 0, -1 to 0, 0 to 1, 0 to -1)

    private inline fun nearest(crosses: List<Cross>, p: Point, reach: Double, fits: (Cross) -> Boolean): Int? {
        var best: Int? = null
        var near = reach
        for (k in crosses.indices) {
            val c = crosses[k]
            if (abs(c.p.x - p.x) >= near || abs(c.p.y - p.y) >= near) continue
            val d = distance(c.p, p)
            if (d < near && fits(c)) { near = d; best = k }
        }
        return best
    }

    /** The direction halfway between two steps: into the square they span. */
    private fun middle(u: Point, v: Point): Double {
        val lu = max(hypot(u.x, u.y), 1e-9)
        val lv = max(hypot(v.x, v.y), 1e-9)
        return atan2(u.y / lu + v.y / lv, u.x / lu + v.x / lv)
    }

    private fun distance(a: Point, b: Point) = hypot(a.x - b.x, a.y - b.y)

    // MARK: - Which 8x8 squares are the board

    /**
     * Inside the board every line between two squares has light on one side and
     * dark on the other, the right way round, and every square is as light or
     * dark as it should be. Outside the board that fails: a plain table is
     * neither, whatever it does along the edge.
     */
    private fun window(
        img: IntArray, w: Int, h: Int, map: Homography, match: Map<Cell, Int>, crosses: List<Cross>, originLight: Boolean,
    ): Triple<Int, Int, Double>? {
        val i0 = match.keys.minOf { it.i } - 8
        val i1 = match.keys.maxOf { it.i } + 8
        val j0 = match.keys.minOf { it.j } - 8
        val j1 = match.keys.maxOf { it.j } + 8
        val contrasts = match.values.map { crosses[it].contrast }.sorted()
        val full = 0.4 * contrasts[contrasts.size / 2]
        val cols = i1 - i0 + 1
        val rows = j1 - j0 + 1
        fun value(x: Double, y: Double): Double {
            val p = map.at(x, y) ?: return Double.NaN
            return if (p.x >= 1 && p.y >= 1 && p.x < w - 2 && p.y < h - 2) sample(img, w, p.x, p.y) else Double.NaN
        }
        fun sign(i: Int, j: Int) = if (originLight == ((i + j) and 1 == 0)) 1.0 else -1.0
        // NaN = out of the picture. [0] the line on the square's left, [1] the one above it.
        val lines = Array(2) { DoubleArray(cols * rows) { Double.NaN } }
        val shades = DoubleArray(cols * rows) { Double.NaN }
        val lights = ArrayList<Double>()
        val darks = ArrayList<Double>()
        for (i in i0..i1) for (j in j0..j1) {
            val k = (i - i0) * rows + j - j0
            for (axis in 0..1) {
                var sum = 0.0
                for (t in T) {
                    val a = if (axis == 0) value(i + 0.2, j + t) else value(i + t, j + 0.2)
                    val b = if (axis == 0) value(i - 0.2, j + t) else value(i + t, j - 0.2)
                    sum += (sign(i, j) * (a - b) / full).coerceIn(-1.0, 1.0) // stays NaN
                }
                lines[axis][k] = sum / 3
            }
            // Near the square's corners, where a man standing on it hides least.
            val v = doubleArrayOf(value(i + 0.2, j + 0.2), value(i + 0.8, j + 0.2), value(i + 0.2, j + 0.8), value(i + 0.8, j + 0.8))
            if (v.any { it.isNaN() }) continue
            v.sort()
            shades[k] = (v[1] + v[2]) / 2
            if (Cell(i, j) in match) (if (sign(i, j) > 0) lights else darks).add(shades[k])
        }
        if (lights.isEmpty() || darks.isEmpty()) return null
        val light = lights.sorted()[lights.size / 2]
        val dark = darks.sorted()[darks.size / 2]
        if (light <= dark) return null
        for (i in i0..i1) for (j in j0..j1) {
            val k = (i - i0) * rows + j - j0
            shades[k] = (sign(i, j) * (shades[k] - (light + dark) / 2) / (0.3 * (light - dark))).coerceIn(-1.0, 1.0)
        }
        var best: Triple<Int, Int, Double>? = null
        var top = 0.0
        for (i in i0..i1 - 7) for (j in j0..j1 - 7) {
            var score = 0.0
            var sum = 0.0
            var seen = 0
            for (a in 0 until 8) for (b in 0 until 8) {
                val k = (i + a - i0) * rows + j + b - j0
                if (!shades[k].isNaN()) score += shades[k] - 0.35
                for (axis in 0..1) {
                    if ((if (axis == 0) a else b) == 0) continue
                    val e = lines[axis][k]
                    if (!e.isNaN()) { score += e - 0.35; sum += e; seen += 1 }
                }
            }
            if (score > top && seen >= 40 && sum / seen > 0.55) { top = score; best = Triple(i, j, score) }
        }
        return best
    }

    private val T = doubleArrayOf(0.2, 0.5, 0.8)

    private fun clockwise(p: List<Point>): List<Point> {
        val area = (0 until 4).sumOf { p[it].x * p[(it + 1) % 4].y - p[(it + 1) % 4].x * p[it].y }
        val ring = if (area > 0) p else p.reversed()
        val first = ring.indices.minBy { ring[it].x + ring[it].y }
        return (0 until 4).map { ring[(first + it) % 4] }
    }

    /** Grid coordinates to picture pixels, as a camera sees a flat board. */
    private class Homography(private val m: DoubleArray, private val gx: Double, private val gy: Double) {
        fun at(i: Double, j: Double): Point? {
            val x = (i - gx) / 4
            val y = (j - gy) / 4
            val d = m[6] * x + m[7] * y + 1
            if (!(d > 0.05)) return null
            return Point((m[0] * x + m[1] * y + m[2]) / d * 256, (m[3] * x + m[4] * y + m[5]) / d * 256)
        }

        companion object {
            /** Least squares through all the points; needs four or more. */
            fun through(pairs: List<Pair<Cell, Point>>): Homography? {
                if (pairs.size < 4) return null
                val gx = pairs.sumOf { it.first.i.toDouble() } / pairs.size
                val gy = pairs.sumOf { it.first.j.toDouble() } / pairs.size
                val a = Array(8) { DoubleArray(9) }
                for ((cell, p) in pairs) {
                    val x = (cell.i - gx) / 4
                    val y = (cell.j - gy) / 4
                    val u = p.x / 256
                    val v = p.y / 256
                    for (r in arrayOf(doubleArrayOf(x, y, 1.0, 0.0, 0.0, 0.0, -u * x, -u * y, u),
                                      doubleArrayOf(0.0, 0.0, 0.0, x, y, 1.0, -v * x, -v * y, v)))
                        for (i in 0 until 8) for (j in 0..8) a[i][j] += r[i] * r[j]
                }
                for (c in 0 until 8) {
                    val pivot = (c until 8).maxBy { abs(a[it][c]) }
                    if (abs(a[pivot][c]) <= 1e-9) return null
                    a[c] = a[pivot].also { a[pivot] = a[c] }
                    for (r in 0 until 8) if (r != c) {
                        val f = a[r][c] / a[c][c]
                        if (f != 0.0) for (k in c..8) a[r][k] -= f * a[c][k]
                    }
                }
                return Homography(DoubleArray(8) { a[it][8] / a[it][it] }, gx, gy)
            }
        }
    }
}
