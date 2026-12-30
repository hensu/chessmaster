// ChessDomain — Chessmaster (Android)
// GPL-3.0-or-later

package com.hensu.chessmaster

import com.hensu.chessmaster.Piece.Kind
import kotlin.math.abs

/**
 * One short sentence on why the engine's move is good. Every sentence is a
 * fact checked on the board or in the engine's own line, never a guess.
 * iOS: ChessDomain/MoveReason.swift says exactly the same things.
 *
 * `line`: the engine's line as UCI moves, starting with the move itself.
 * `mate`, `score`: the engine's verdict for the side to move.
 */
fun BoardSetup.reason(line: List<String>, mate: Int?, score: Int?): String? {
    val first = line.firstOrNull()?.let(MoveStep::of) ?: return null
    val man = men[first.from] ?: return null
    val me = man.color
    val enemy = me.opposite
    val after = applying(first)
    if (mate != null && mate > 0) return if (mate == 1) "Checkmate." else "Starts a forced checkmate."

    val taken = captured(first)
    val end = settledBalance(line, me)
    if (taken != null) {
        val prize = a(taken.kind)
        if (after.attackers(first.to, enemy).isEmpty()) return "Takes $prize that isn't protected."
        if (line.size > 1) {
            if (MoveStep.of(line[1])?.to != first.to) {
                if (end >= value(taken.kind)) return "Takes $prize, and ${name(enemy)} can't safely take back."
            } else {
                if (end > 0) return if (value(taken.kind) > value(man.kind)) "Wins material: $prize for ${a(man.kind)}."
                                    else "Comes out ahead in the trade."
                if (end == 0 && taken.kind == man.kind) return "Trades ${man.kind.name}s."
                if (end == 0 && value(taken.kind) == value(man.kind)) return "An even trade: ${a(man.kind)} for $prize."
            }
        }
    }
    first.promotion?.let { return "Turns the pawn into ${a(it)}." }
    if (isInCheck(me)) return "Gets the king out of check."

    val checks = after.isInCheck(enemy)
    // Safe where it stands: nobody can take it, or only for something dearer.
    val hunters = after.attackers(first.to, enemy).mapNotNull { after.men[it]?.kind }
    val placed = after.men[first.to]?.kind ?: man.kind
    val safe = hunters.isEmpty() ||
        (after.attackers(first.to, me).isNotEmpty() && hunters.all { value(it) >= value(placed) })
    val targets = after.attacks(first.to).mapNotNull { square ->
        val target = after.men[square]?.takeIf { it.color == enemy } ?: return@mapNotNull null
        if (target.kind == Kind.king) return@mapNotNull Kind.king
        val loose = after.attackers(square, enemy).isEmpty() && (target.kind != Kind.pawn || placed == Kind.king)
        if (placed == Kind.king) return@mapNotNull if (loose) target.kind else null
        if (loose || value(target.kind) > value(placed)) target.kind else null
    }.sortedByDescending { rank(it) }
    if (safe && targets.size > 1) {
        return if (targets[0] == targets[1]) "Attacks two ${targets[0].name}s at once."
               else "Attacks the ${targets[0].name} and the ${targets[1].name} at once."
    }
    // A quiet move whose point is a capture two plies later.
    if (taken == null && end >= 2 && line.size > 2) {
        val next = MoveStep.of(line[2])
        val later = MoveStep.of(line[1])?.let { after.applying(it) } ?: after
        val prize = next?.let { later.captured(it) }
        if (prize != null && prize.kind != Kind.pawn && end >= value(prize.kind)) {
            return "${if (checks) "Gives check and aims" else "Aims"} to win ${a(prize.kind)}."
        }
    }
    if (checks) return "Puts the king in check."

    if (man.kind == Kind.king && abs(first.to.rawValue - first.from.rawValue) == 2) {
        return "Gets the king to safety and brings out the rook."
    }
    val wasHunted = attackers(first.from, enemy).mapNotNull { men[it]?.kind }
    if (man.kind != Kind.king && man.kind != Kind.pawn && hunters.isEmpty() && wasHunted.isNotEmpty() &&
        (attackers(first.from, me).isEmpty() || wasHunted.any { value(it) < value(man.kind) })) {
        return "Moves the ${man.kind.name} out of danger."
    }
    val saved = men.filter { (square, other) ->
        other.color == me && other.kind != Kind.king && other.kind != Kind.pawn && square != first.from &&
            attackers(square, enemy).isNotEmpty() && attackers(square, me).isEmpty() &&
            after.attackers(square, me).isNotEmpty()
    }.values.map { it.kind }.maxByOrNull { rank(it) }
    if (saved != null) return "Protects the ${saved.name}."
    if (safe && targets.isNotEmpty()) return "Attacks the ${targets[0].name}."

    val file = first.to.rawValue % 8
    val rank = first.to.rawValue / 8
    if (man.kind == Kind.pawn && isPassed(file, rank, me)) return "Moves the passed pawn closer to promotion."
    if (man.kind == Kind.rook && men.none { it.value.kind == Kind.pawn && it.key.rawValue % 8 == file }) {
        return "Puts the rook on an open file."
    }
    val home = if (me == Piece.Color.white) 0 else 7
    if ((man.kind == Kind.bishop || man.kind == Kind.knight) && first.from.rawValue / 8 == home && rank != home) {
        return "Brings the ${man.kind.name} into the game."
    }
    if (man.kind == Kind.pawn && file in 2..5 && rank in 3..4) return "Takes space in the center."
    if (score == null) return null
    return if (score >= 50) "Keeps the advantage." else if (score > -50) "Keeps the game balanced." else "The best way to hold on."
}

internal class MoveStep(val from: Square, val to: Square, val promotion: Kind?) {
    companion object {
        fun of(uci: String): MoveStep? {
            if (uci.length < 4) return null
            return MoveStep(square(uci[0], uci[1]) ?: return null, square(uci[2], uci[3]) ?: return null,
                mapOf('q' to Kind.queen, 'r' to Kind.rook, 'b' to Kind.bishop, 'n' to Kind.knight)[uci.getOrNull(4)])
        }

        private fun square(file: Char, rank: Char): Square? =
            if (file in 'a'..'h' && rank in '1'..'8') Square.fromRaw((rank - '1') * 8 + (file - 'a')) else null
    }
}

/** The square of the man a move takes, en passant included. */
private fun BoardSetup.takenSquare(step: MoveStep): Square? {
    val man = men[step.from] ?: return null
    men[step.to]?.let { return if (it.color == man.color) null else step.to }
    if (man.kind != Kind.pawn || step.from.rawValue % 8 == step.to.rawValue % 8) return null
    return Square.fromRaw(step.from.rawValue / 8 * 8 + step.to.rawValue % 8)
}

internal fun BoardSetup.captured(step: MoveStep): BoardSetup.Man? = takenSquare(step)?.let { men[it] }

internal fun BoardSetup.applying(step: MoveStep): BoardSetup {
    val man = men[step.from] ?: return copy(sideToMove = sideToMove.opposite)
    val next = men.toMutableMap()
    takenSquare(step)?.let { next.remove(it) }
    next.remove(step.from)
    next[step.to] = step.promotion?.let { BoardSetup.Man(it, man.color) } ?: man
    val jump = step.to.rawValue - step.from.rawValue
    if (man.kind == Kind.king && abs(jump) == 2) {
        val corner = Square.fromRaw(if (jump > 0) step.from.rawValue + 3 else step.from.rawValue - 4)
        val beside = Square.fromRaw(step.from.rawValue + jump / 2)
        val rook = corner?.let { next.remove(it) }
        if (rook != null && beside != null) next[beside] = rook
    }
    return BoardSetup(next, sideToMove.opposite)
}

/**
 * Material won (pawns) by `color` once the captures at the start of the line
 * are over: up to the opponent's first quiet reply, or the first quiet move
 * after a capture.
 */
private fun BoardSetup.settledBalance(line: List<String>, color: Piece.Color): Int {
    fun balance(board: BoardSetup) = board.men.values.sumOf { (if (it.color == color) 1 else -1) * value(it.kind) }
    var board = this
    var traded = false
    for ((i, uci) in line.take(8).withIndex()) {
        val step = MoveStep.of(uci) ?: break
        val captures = board.captured(step) != null || step.promotion != null
        if (!captures && (traded || i > 2)) break
        traded = traded || captures
        board = board.applying(step)
    }
    return balance(board) - balance(this)
}

/** Squares the man on `square` attacks (a pawn: its two diagonals). */
internal fun BoardSetup.attacks(square: Square): List<Square> {
    val man = men[square] ?: return emptyList()
    val file = square.rawValue % 8
    val rank = square.rawValue / 8
    fun at(df: Int, dr: Int): Square? =
        if (file + df in 0..7 && rank + dr in 0..7) Square.fromRaw((rank + dr) * 8 + file + df) else null
    val straight = listOf(1 to 0, -1 to 0, 0 to 1, 0 to -1)
    val diagonal = listOf(1 to 1, 1 to -1, -1 to 1, -1 to -1)
    fun slide(ways: List<Pair<Int, Int>>): List<Square> = buildList {
        for ((df, dr) in ways) for (step in 1..7) {
            val next = at(df * step, dr * step) ?: break
            add(next)
            if (men[next] != null) break
        }
    }
    return when (man.kind) {
        Kind.pawn -> listOf(-1, 1).mapNotNull { at(it, if (man.color == Piece.Color.white) 1 else -1) }
        Kind.knight -> listOf(1 to 2, 2 to 1, -1 to 2, -2 to 1, 1 to -2, 2 to -1, -1 to -2, -2 to -1)
            .mapNotNull { at(it.first, it.second) }
        Kind.king -> (straight + diagonal).mapNotNull { at(it.first, it.second) }
        Kind.rook -> slide(straight)
        Kind.bishop -> slide(diagonal)
        Kind.queen -> slide(straight + diagonal)
    }
}

internal fun BoardSetup.attackers(square: Square, color: Piece.Color): List<Square> =
    men.filter { it.value.color == color && square in attacks(it.key) }.keys.toList()

private fun BoardSetup.isPassed(file: Int, rank: Int, color: Piece.Color): Boolean = men.none { (square, man) ->
    man.kind == Kind.pawn && man.color != color && abs(square.rawValue % 8 - file) <= 1 &&
        (if (color == Piece.Color.white) square.rawValue / 8 > rank else square.rawValue / 8 < rank)
}

private fun value(kind: Kind): Int = when (kind) {
    Kind.king -> 0
    Kind.queen -> 9
    Kind.rook -> 5
    Kind.bishop, Kind.knight -> 3
    Kind.pawn -> 1
}

/** Which piece to name first. */
private fun rank(kind: Kind): Int = if (kind == Kind.king) 10 else if (kind == Kind.bishop) 4 else value(kind)

private fun a(kind: Kind): String = "a ${kind.name}"
private fun name(color: Piece.Color): String = if (color == Piece.Color.white) "White" else "Black"
