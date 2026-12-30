package com.hensu.chessmaster

import java.io.File
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Test

class MoveReasonTests {
    private fun reason(placement: String, line: String, mate: Int? = null) =
        BoardSetup.of(placement, Piece.Color.white)!!.reason(line.split(" "), mate, 0)

    @Test fun saysWhyAMoveIsGood() {
        assertEquals("Checkmate.", reason("6k1/5ppp/8/8/8/8/5PPP/R5K1", "a1a8", mate = 1))
        assertEquals("Wins material: a queen for a rook.", reason("6k1/8/4p3/3q4/8/8/8/3R2K1", "d1d5 e6d5"))
        assertEquals("Attacks the king and the rook at once.", reason("r3k3/8/8/3N4/8/8/8/6K1", "d5c7 e8d7 c7a8"))
        assertEquals("Gets the king to safety and brings out the rook.", reason("4k3/8/8/8/8/8/5PPP/4K2R", "e1g1 e8d7"))
        assertEquals("Takes a pawn that isn't protected.", reason("4k3/8/8/3pP3/8/8/8/4K3", "e5d6 e8d7"))
    }

    /** Same file as the iOS test writes, to compare the two. REASONS_OUT=<file>. */
    @Test fun writeAll() {
        val out = System.getenv("REASONS_OUT")
        assumeTrue(out != null)
        val root = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "Chessmaster/Resources").exists() }
        val puzzles = Json.parseToJsonElement(File(root, "Chessmaster/Resources/Learn/puzzles.json").readText())
            .jsonObject.getValue("puzzles").jsonArray.map { it.jsonObject }
        val rows = puzzles.flatMap { puzzle ->
            val fields = puzzle.getValue("fen").jsonPrimitive.content.split(" ")
            val moves = puzzle.getValue("moves").jsonArray.map { it.jsonPrimitive.content }
            var board = BoardSetup.of(fields[0], if (fields[1] == "w") Piece.Color.white else Piece.Color.black)!!
            moves.indices.map { i ->
                val row = "${puzzle.getValue("id").jsonPrimitive.content}|$i|${board.fen}|${moves[i]}|${board.reason(moves.drop(i), null, 0) ?: "-"}"
                board = board.applying(MoveStep.of(moves[i])!!)
                row
            }
        }
        File(out!!).writeText(rows.joinToString("\n"))
    }
}
