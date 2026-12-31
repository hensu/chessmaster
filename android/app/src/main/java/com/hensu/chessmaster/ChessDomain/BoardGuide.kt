// ChessDomain — Chessmaster (Android)
// GPL-3.0-or-later

package com.hensu.chessmaster

import com.hensu.chessmaster.BoardFinder.Point
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * Turns what BoardFinder sees, picture after picture, into one hint for the
 * player, and says when to take the photo.
 * iOS has the same code in BoardGuide.swift; keep the two in step.
 */
class BoardGuide {
    enum class Hint(val text: String) {
        search("Point the camera at the board"),
        left("Move left"),
        right("Move right"),
        up("Move up"),
        down("Move down"),
        back("Back up a little"),
        closer("Come closer"),
        above("Hold the phone more above the board"),
        hold("Hold still"),
        shoot("Hold still");

        val good get() = this == hold || this == shoot
    }

    var hint = Hint.search
        private set
    /** The board's corners as last seen, 0 to 1 across and down the picture. */
    var corners: List<Point> = emptyList()
        private set

    private var seenAt = Double.NEGATIVE_INFINITY
    private var next = Hint.search
    private var nextSince = 0.0
    private var anchor: List<Point>? = null
    private var heldSince = 0.0

    /**
     * `found`: BoardFinder's corners in pixels, null when no board was seen.
     * `time` in seconds. `shoot` comes once; the caller takes the photo.
     */
    fun see(found: List<Point>?, width: Double, height: Double, time: Double): Hint {
        if (found == null) {
            // One missed picture is no news.
            if (time - seenAt > 0.4) {
                corners = emptyList()
                anchor = null
                show(Hint.search, time)
            }
            return hint
        }
        seenAt = time
        corners = found.map { Point(it.x / width, it.y / height) }
        val wish = advice(found, width, height)
        if (wish != Hint.hold) {
            anchor = null
            show(wish, time)
            return hint
        }
        val steady = anchor?.zip(found)?.all { (a, b) -> hypot(a.x - b.x, a.y - b.y) < 0.03 * width } == true
        if (!steady) {
            anchor = found
            heldSince = time
        }
        hint = Hint.hold
        next = Hint.hold
        if (time - heldSince >= HOLD_FOR) {
            anchor = null
            hint = Hint.shoot
        }
        return hint
    }

    /** A new hint has to last a moment, so the words don't flicker. */
    private fun show(wish: Hint, time: Double) {
        if (wish != next) { next = wish; nextSince = time }
        if (hint.good || time - nextSince >= 0.25) hint = wish
    }

    companion object {
        private const val HOLD_FOR = 0.7

        /**
         * What one picture asks for; `hold` = good enough to read. The limits
         * come from phone photos the reader got right.
         */
        fun advice(p: List<Point>, width: Double, height: Double): Hint {
            val x0 = p.minOf { it.x }
            val x1 = p.maxOf { it.x }
            val y0 = p.minOf { it.y }
            val y1 = p.maxOf { it.y }
            // Room at the top for the men standing on the far row.
            val left = x0 < 0.02 * width
            val right = x1 > 0.98 * width
            val up = y0 < 0.05 * height
            val down = y1 > 0.98 * height
            if ((left && right) || (up && down) || x1 - x0 > 0.96 * width || y1 - y0 > 0.93 * height) return Hint.back
            if (left) return Hint.left
            if (right) return Hint.right
            if (up) return Hint.up
            if (down) return Hint.down
            if (max((x1 - x0) / width, (y1 - y0) / height) < 0.6) return Hint.closer
            fun length(a: Int, b: Int) = hypot(p[a].x - p[b].x, p[a].y - p[b].y)
            val sides = listOf(length(0, 1), length(1, 2), length(2, 3), length(3, 0))
            val across = listOf(length(0, 2), length(1, 3))
            if (min(sides.min() / sides.max(), across.min() / across.max()) < 0.48) return Hint.above
            return Hint.hold
        }
    }
}
