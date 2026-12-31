// Chessmaster (Android)
// GPL-3.0-or-later

package com.hensu.chessmaster

import com.hensu.chessmaster.BoardFinder.Point
import com.hensu.chessmaster.BoardGuide.Hint
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.hypot

/** The same drawn boards as iOS (BoardFinderTests.swift). */
class BoardFinderTests {
    private val w = 450
    private val h = 600
    private fun points(vararg v: Int) = v.toList().chunked(2).map { Point(it[0].toDouble(), it[1].toDouble()) }

    private fun draw(c: List<Point>, light: Double, dark: Double): BoardFinder.Picture {
        val dx1 = c[1].x - c[2].x; val dx2 = c[3].x - c[2].x; val dx3 = c[0].x - c[1].x + c[2].x - c[3].x
        val dy1 = c[1].y - c[2].y; val dy2 = c[3].y - c[2].y; val dy3 = c[0].y - c[1].y + c[2].y - c[3].y
        val den = dx1 * dy2 - dx2 * dy1
        val g = (dx3 * dy2 - dx2 * dy3) / den; val k = (dx1 * dy3 - dx3 * dy1) / den
        val a = c[1].x - c[0].x + g * c[1].x; val b = c[3].x - c[0].x + k * c[3].x
        val d = c[1].y - c[0].y + g * c[1].y; val e = c[3].y - c[0].y + k * c[3].y
        val out = ByteArray(w * h)
        for (py in 0 until h) for (px in 0 until w) {
            var sum = 0.0
            for (sx in listOf(0.25, 0.75)) for (sy in listOf(0.25, 0.75)) {
                val x = px + sx; val y = py + sy
                val m00 = a - x * g; val m01 = b - x * k; val m10 = d - y * g; val m11 = e - y * k
                val det = m00 * m11 - m01 * m10; val rx = x - c[0].x; val ry = y - c[0].y
                val u = (rx * m11 - m01 * ry) / det * 8; val v = (m00 * ry - rx * m10) / det * 8
                sum += if (u >= 0 && v >= 0 && u < 8 && v < 8) {
                    val i = u.toInt(); val j = v.toInt()
                    val man = (j < 2 || j > 5) && hypot(u - i - 0.5, v - j - 0.5) < 0.33
                    if (man) (if (j < 2) 30.0 else 250.0) else if ((i + j) % 2 == 0) light else dark
                } else 140.0
            }
            out[py * w + px] = (sum / 4).toInt().toByte()
        }
        return BoardFinder.Picture(out, w, h)
    }

    private fun expect(corners: List<Point>, light: Double = 220.0, dark: Double = 90.0) {
        val found = BoardFinder.find(draw(corners, light, dark))
        assertNotNull(found)
        for (b in corners) assertTrue("$b not in $found", found!!.any { hypot(it.x - b.x, it.y - b.y) < 6 })
    }

    @Test fun findsTheBoard() {
        expect(points(60, 140, 390, 140, 390, 470, 60, 470))
        expect(points(110, 160, 340, 170, 410, 440, 40, 420)) // from the player's seat
        expect(points(230, 100, 420, 290, 225, 480, 35, 285)) // turned
        expect(points(60, 140, 390, 140, 390, 470, 60, 470), 250.0, 200.0) // pale
        expect(points(-60, 140, 300, 140, 300, 500, -60, 500)) // partly out
    }

    @Test fun seesNoBoardWhereThereIsNone() {
        assertNull(BoardFinder.find(BoardFinder.Picture(ByteArray(w * h) { -128 }, w, h)))
        assertNull(BoardFinder.find(BoardFinder.Picture(ByteArray(w * h) { if (it % w / 30 % 2 == 0) 60 else -56 }, w, h)))
    }

    @Test fun turnsTheCameraPictureUpright() {
        // 1 2 3 / 4 5 6, with two bytes of padding after each row.
        val src = byteArrayOf(1, 2, 3, 0, 0, 4, 5, 6, 0, 0)
        fun turned(degrees: Int) = BoardFinder.shrink(3, 2, 5, degrees) { src[it] }.let { Triple(it.width, it.height, it.pixels.toList()) }
        assertEquals(Triple(3, 2, listOf<Byte>(1, 2, 3, 4, 5, 6)), turned(0))
        assertEquals(Triple(2, 3, listOf<Byte>(4, 1, 5, 2, 6, 3)), turned(90))
        assertEquals(Triple(3, 2, listOf<Byte>(6, 5, 4, 3, 2, 1)), turned(180))
        assertEquals(Triple(2, 3, listOf<Byte>(3, 6, 2, 5, 1, 4)), turned(270))
    }

    private fun box(x: Int, y: Int, size: Int) = points(x, y, x + size, y, x + size, y + size, x, y + size)
    private fun advice(p: List<Point>) = BoardGuide.advice(p, 450.0, 600.0)

    @Test fun saysHowToMove() {
        assertEquals(Hint.hold, advice(box(60, 140, 330)))
        assertEquals(Hint.left, advice(box(-20, 140, 330)))
        assertEquals(Hint.right, advice(box(140, 140, 330)))
        assertEquals(Hint.up, advice(box(60, 5, 330)))
        assertEquals(Hint.down, advice(box(60, 290, 330)))
        assertEquals(Hint.back, advice(box(-10, 100, 470)))
        assertEquals(Hint.closer, advice(box(150, 200, 150)))
        assertEquals(Hint.above, advice(points(170, 250, 280, 250, 400, 350, 50, 350)))
    }

    @Test fun shootsOnceTheBoardIsStill() {
        val guide = BoardGuide()
        fun see(p: List<Point>?, t: Double) = guide.see(p, 450.0, 600.0, t)
        assertEquals(Hint.hold, see(box(60, 140, 330), 0.0))
        assertEquals(Hint.hold, see(box(62, 141, 330), 0.4))
        assertEquals(Hint.hold, see(box(100, 141, 330), 0.6)) // moved: starts over
        assertEquals(Hint.hold, see(box(100, 141, 330), 1.2))
        assertEquals(Hint.hold, see(null, 1.25)) // one bad picture
        assertEquals(Hint.shoot, see(box(101, 141, 330), 1.35))
        assertEquals(Hint.search, see(null, 2.0))
        assertTrue(guide.corners.isEmpty())
        assertEquals(Hint.search, see(box(-20, 140, 330), 2.1)) // not before it lasts
        assertEquals(Hint.left, see(box(-20, 140, 330), 2.4))
    }
}
