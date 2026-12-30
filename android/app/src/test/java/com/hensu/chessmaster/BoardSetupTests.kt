// ChessDomain — Chessmaster (Android)
// GPL-3.0-or-later

package com.hensu.chessmaster

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BoardSetupTests {
    private fun setup(placement: String, side: Piece.Color = Piece.Color.white) = BoardSetup.of(placement, side)!!

    @Test fun roundTripsTheStartPosition() {
        val start = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR"
        assertEquals("$start w KQkq - 0 1", setup(start).fen)
        assertNull(setup(start).problem)
        assertNotNull(Position.of(setup(start).fen))
    }

    @Test fun rejectsMalformedPlacements() {
        for (bad in listOf("", "8/8/8", "9/8/8/8/8/8/8/8", "7/8/8/8/8/8/8/8", "x7/8/8/8/8/8/8/8", "ppppppppp/8/8/8/8/8/8/8")) {
            assertNull(bad, BoardSetup.of(bad, Piece.Color.white))
        }
    }

    @Test fun castlingOnlyFromHomeSquares() {
        assertTrue(setup("r3k3/8/8/8/8/8/8/4K2R", Piece.Color.black).fen.contains(" b Kq "))
        assertTrue(setup("4k3/8/8/8/8/8/8/3K3R").fen.contains(" w - "))
    }

    @Test fun findsImpossiblePositions() {
        assertEquals(BoardSetup.Problem.KingCount(Piece.Color.black), setup("8/8/8/8/8/8/8/4K3").problem)
        assertEquals(BoardSetup.Problem.PawnOnEdge, setup("4k2P/8/8/8/8/8/8/4K3").problem)
        assertEquals(BoardSetup.Problem.TooManyPieces(Piece.Color.black), setup("4k3/8/p7/pppppppp/8/8/8/4K3").problem)
        assertEquals(BoardSetup.Problem.OpponentInCheck, setup("8/8/8/8/8/8/3k4/4K3").problem)
    }

    @Test fun seesChecksFromEveryPiece() {
        for (placement in listOf("4k3/8/8/8/8/8/8/K3R3", "4k3/8/8/1B6/8/8/8/K7", "4k3/3P4/8/8/8/8/8/K7",
                                 "4k3/8/3N4/8/8/8/8/K7", "4k3/8/8/7Q/8/8/8/K7")) {
            assertEquals(placement, BoardSetup.Problem.OpponentInCheck, setup(placement).problem)
            assertNull(placement, setup(placement, Piece.Color.black).problem)
        }
        assertNull(setup("4k3/4p3/8/8/8/8/8/K3R3").problem)
        assertNull(setup("8/3P4/4k3/8/8/8/8/K7").problem)
    }

    @Test fun twoQuarterTurnsAreAHalfTurn() {
        val board = BoardSetup.of("6k1/5ppp/8/8/8/8/5PPP/R5K1", Piece.Color.white)!!
        assertEquals(Piece.Kind.rook, board.quarterTurned()[Square.a8]?.kind)
        assertEquals(board.rotated(), board.quarterTurned().quarterTurned())
    }

    @Test fun rotatingTwiceIsTheSameBoard() {
        val board = setup("q6k/8/8/8/8/8/1P6/K7")
        assertEquals(BoardSetup.Man(Piece.Kind.king, Piece.Color.white), board.rotated()[Square.h8])
        assertEquals(board, board.rotated().rotated())
    }
}

class EquallyStrongTests {
    private fun move(uci: String, cp: Int? = null, mate: Int? = null) = CandidateMove(uci, cp, mate)
    private fun List<CandidateMove>.best() = equallyStrong().map { it.moveUCI }

    @Test fun keepsOnlyMovesLevelWithTheBest() {
        assertEquals(listOf("a", "b"), listOf(move("a", 35), move("b", 30), move("c", 14)).best())
        assertEquals(3, (0..4).map { move("m$it", 0) }.equallyStrong().size)
        assertTrue(emptyList<CandidateMove>().equallyStrong().isEmpty())
    }

    @Test fun matesOnlyTieWithTheSameMate() {
        assertEquals(listOf("a", "b"), listOf(move("a", mate = 1), move("b", mate = 1), move("c", mate = 3), move("d", 900)).best())
        assertEquals(listOf("a"), listOf(move("a", -900), move("b", mate = -2)).best())
    }
}
