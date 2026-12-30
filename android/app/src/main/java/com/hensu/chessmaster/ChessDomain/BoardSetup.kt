// ChessDomain — Chessmaster (Android)
// GPL-3.0-or-later

package com.hensu.chessmaster

/**
 * A position put together by hand or read from a photo: pieces on squares
 * plus whose turn it is, with no history. It may be impossible while it is
 * being edited, so check `problem` before giving `fen` to the engine
 * (Stockfish does not survive illegal positions). Immutable: edits return a copy.
 */
data class BoardSetup(val men: Map<Square, Man>, val sideToMove: Piece.Color) {
    data class Man(val kind: Piece.Kind, val color: Piece.Color)

    sealed class Problem {
        data class KingCount(val color: Piece.Color) : Problem()
        data object PawnOnEdge : Problem()
        data class TooManyPieces(val color: Piece.Color) : Problem()
        /** The side that just moved is in check, so it can't have moved. */
        data object OpponentInCheck : Problem()
    }

    operator fun get(square: Square): Man? = men[square]

    fun with(square: Square, man: Man?): BoardSetup =
        copy(men = if (man == null) men - square else men + (square to man))

    val boardPieces: List<BoardPiece>
        get() = men.map { (square, man) -> BoardPiece(square.rawValue, man.kind, man.color, square) }.sortedBy { it.id }

    /** The same picture read from the other side of the table (a1 ↔ h8). */
    fun rotated(): BoardSetup = copy(men = men.mapKeys { Square.fromRaw(63 - it.key.rawValue)!! })

    /** A quarter turn clockwise, for a picture taken from the side. */
    fun quarterTurned(): BoardSetup =
        copy(men = men.mapKeys { Square.fromRaw((7 - it.key.rawValue % 8) * 8 + it.key.rawValue / 8)!! })

    // MARK: - Legality

    val problem: Problem?
        get() {
            for (color in Piece.Color.entries) {
                val own = men.values.filter { it.color == color }
                if (own.count { it.kind == Piece.Kind.king } != 1) return Problem.KingCount(color)
                if (own.size > 16 || own.count { it.kind == Piece.Kind.pawn } > 8) return Problem.TooManyPieces(color)
            }
            if (men.any { it.value.kind == Piece.Kind.pawn && it.key.rawValue / 8 in listOf(0, 7) }) return Problem.PawnOnEdge
            return if (isInCheck(sideToMove.opposite)) Problem.OpponentInCheck else null
        }

    fun isInCheck(color: Piece.Color): Boolean {
        val king = men.entries.firstOrNull { it.value == Man(Piece.Kind.king, color) }?.key ?: return false
        val file = king.rawValue % 8
        val rank = king.rawValue / 8
        fun enemy(df: Int, dr: Int, vararg kinds: Piece.Kind): Boolean {
            val man = square(file + df, rank + dr)?.let { men[it] } ?: return false
            return man.color != color && man.kind in kinds
        }
        val towardEnemy = if (color == Piece.Color.white) 1 else -1
        if (enemy(-1, towardEnemy, Piece.Kind.pawn) || enemy(1, towardEnemy, Piece.Kind.pawn)) return true
        for ((a, b) in listOf(1 to 2, 2 to 1, -1 to 2, -2 to 1, 1 to -2, 2 to -1, -1 to -2, -2 to -1)) {
            if (enemy(a, b, Piece.Kind.knight)) return true
        }
        for (df in -1..1) for (dr in -1..1) {
            if (df == 0 && dr == 0) continue
            if (enemy(df, dr, Piece.Kind.king)) return true
            val slider = if (df == 0 || dr == 0) Piece.Kind.rook else Piece.Kind.bishop
            for (step in 1..7) {
                val square = square(file + df * step, rank + dr * step) ?: break
                if (men[square] == null) continue
                if (enemy(df * step, dr * step, slider, Piece.Kind.queen)) return true
                break
            }
        }
        return false
    }

    // MARK: - FEN

    /**
     * Full FEN. A photo can't show whether the king or a rook has moved, so
     * castling is allowed whenever both are on their home squares.
     */
    val fen: String
        get() {
            val rows = (7 downTo 0).joinToString("/") { rank ->
                (0..7).joinToString("") { file ->
                    val man = men[square(file, rank)!!]
                    if (man == null) "1" else letters.getValue(man.kind).let {
                        if (man.color == Piece.Color.white) it.uppercase() else it.toString()
                    }
                }.replace(Regex("1+")) { it.value.length.toString() }
            }
            var castling = ""
            fun home(king: Square, rook: Square, color: Piece.Color, letter: String) {
                if (men[king] == Man(Piece.Kind.king, color) && men[rook] == Man(Piece.Kind.rook, color)) castling += letter
            }
            home(Square.e1, Square.h1, Piece.Color.white, "K")
            home(Square.e1, Square.a1, Piece.Color.white, "Q")
            home(Square.e8, Square.h8, Piece.Color.black, "k")
            home(Square.e8, Square.a8, Piece.Color.black, "q")
            return "$rows ${if (sideToMove == Piece.Color.white) "w" else "b"} ${castling.ifEmpty { "-" }} - 0 1"
        }

    companion object {
        private val letters = mapOf(
            Piece.Kind.king to 'k', Piece.Kind.queen to 'q', Piece.Kind.rook to 'r',
            Piece.Kind.bishop to 'b', Piece.Kind.knight to 'n', Piece.Kind.pawn to 'p',
        )

        private fun square(file: Int, rank: Int): Square? =
            if (file in 0..7 && rank in 0..7) Square.fromRaw(rank * 8 + file) else null

        /** `placement`: the first field of a FEN. Null when it isn't 8 rows of 8. */
        fun of(placement: String, sideToMove: Piece.Color): BoardSetup? {
            val rows = placement.split("/")
            if (rows.size != 8) return null
            val men = mutableMapOf<Square, Man>()
            rows.forEachIndexed { row, text ->
                var file = 0
                for (character in text) {
                    if (character in '1'..'8') { file += character - '0'; continue }
                    val kind = letters.entries.firstOrNull { it.value == character.lowercaseChar() }?.key ?: return null
                    val square = square(file, 7 - row) ?: return null
                    men[square] = Man(kind, if (character.isUpperCase()) Piece.Color.white else Piece.Color.black)
                    file += 1
                }
                if (file != 8) return null
            }
            return BoardSetup(men, sideToMove)
        }
    }
}
