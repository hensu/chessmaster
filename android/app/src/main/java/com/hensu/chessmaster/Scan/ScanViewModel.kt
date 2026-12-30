// Chessmaster — GPL-3.0-or-later
package com.hensu.chessmaster

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.ByteArrayOutputStream
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Photo → position → best move. The backend only reads the picture; the
 * player confirms the board, and Stockfish on the phone picks the move.
 */
class ScanViewModel {
    /** `id` is the UCI move. */
    data class Suggestion(
        val id: String, val san: String, val detail: String, val arrow: BoardArrow, val isCastling: Boolean,
        /** Why the move is good, in one sentence. */
        val reason: String?,
        /** What the engine expects the opponent to play next. */
        val reply: String?, val replyArrow: BoardArrow?,
    )

    /**
     * Every best move solid; the reply dotted, only to the first one so the
     * board stays readable. Our move is drawn on top.
     */
    val arrows: List<BoardArrow>
        get() = listOfNotNull(suggestions.firstOrNull()?.replyArrow) + suggestions.map { it.arrow }

    var photo by mutableStateOf<Bitmap?>(null)
        private set
    var reading by mutableStateOf(false)
        private set
    var thinking by mutableStateOf(false)
        private set
    var setup by mutableStateOf<BoardSetup?>(null)
        private set
    var orientation by mutableStateOf(Piece.Color.white)
        private set
    var selected by mutableStateOf<Square?>(null)
    var suggestions by mutableStateOf<List<Suggestion>>(emptyList())
        private set
    var evaluation by mutableStateOf<String?>(null)
        private set
    var message by mutableStateOf<String?>(null)
        private set
    /** Platinum's scans for the month are used up, and Diamond has more. */
    var limitReached by mutableStateOf(false)
        private set
    /** Scans left this month. */
    var remaining by mutableStateOf<Int?>(null)
        private set
    /** The photographed board lies a quarter turn wrong; false once the player turns ours. */
    var colorsOff by mutableStateOf(false)
        private set

    private val container = DependencyContainer.shared
    private val scope = MainScope()
    private var source = ""
    /** "To move" and "Photo taken from" as the player last left them; the next photo within a few minutes starts with the same ones. */
    private class Settings(val sideToMove: Piece.Color, val orientation: Piece.Color, val at: Long)
    private var settings: Settings? = null
    /** The player's thumbs on this result. */
    var liked by mutableStateOf<Boolean?>(null)
        private set
    /** What the player corrected on this board: piece, to_move, photo_side, turn. */
    private val changes = sortedSetOf<String>()
    private var readSeconds: String? = null
    private var speed: String? = null
    /** The last board the player confirmed, and when. Another photo within a few minutes is taken to be the same game. */
    private var confirmed: Pair<String, Long>? = null
    private var searchTask: Job? = null
    private var readTask: Job? = null

    /** Every scan event carries the plan and where the picture came from. */
    fun track(step: String, vararg props: Pair<String, String>) {
        container.sync.track("board_scan_$step",
            mapOf("plan" to container.entitlements.plan.rawValue, "source" to source) + props)
    }

    fun rate(up: Boolean) {
        if (liked != null) return
        liked = up
        track("rated", "rating" to if (up) "up" else "down", *outcome())
    }

    /** What this scan was like, for the result and its rating. */
    private fun outcome(): Array<Pair<String, String>> = listOfNotNull(
        "edited" to if (changes.isEmpty()) "false" else "true",
        "changes" to if (changes.isEmpty()) "none" else changes.joinToString(","),
        readSeconds?.let { "seconds" to it },
        speed?.let { "speed" to it },
    ).toTypedArray()

    fun stop() {
        readTask?.cancel()
        searchTask?.cancel()
        reading = false
        thinking = false
    }

    /**
     * Throws this scan away, also while the photo is still being read. "To
     * move" and "Photo taken from" stay as they were for the next one.
     */
    fun discard() {
        track("discarded")
        stop()
        clearResult()
        photo = null
        setup = null
        selected = null
        colorsOff = false
        limitReached = false
    }

    // MARK: - Reading the photo

    fun read(uri: Uri, source: String) {
        stop()
        clearResult()
        photo = null
        setup = null
        limitReached = false
        selected = null
        changes.clear()
        readSeconds = null
        speed = null
        reading = true
        this.source = source
        val previous = confirmed?.takeIf { SystemClock.elapsedRealtime() - it.second < SAME_GAME_MS }?.first
        settings = settings?.takeIf { SystemClock.elapsedRealtime() - it.at < SAME_GAME_MS }
        readTask = scope.launch {
            val image = withContext(Dispatchers.IO) { runCatching { loadUpright(uri) }.getOrNull() }
            if (!isActive) return@launch
            if (image == null) {
                message = "That picture couldn't be opened. Try another one."
                reading = false
                return@launch
            }
            photo = image
            track("started", "same_game" to if (previous == null) "false" else "true")
            val start = SystemClock.elapsedRealtime()
            fun elapsed() = String.format(Locale.US, "%.1f", (SystemClock.elapsedRealtime() - start) / 1000.0)
            try {
                val jpeg = withContext(Dispatchers.Default) {
                    ByteArrayOutputStream().also { image.compress(Bitmap.CompressFormat.JPEG, 85, it) }.toByteArray()
                }
                val scan = container.sync.scanBoard(jpeg, previous, viewedFrom = settings?.orientation?.name)
                readSeconds = elapsed()
                speed = scan.speed
                load(scan)
                track("read", "seconds" to elapsed(), "speed" to (scan.speed ?: "normal"))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                val reason = (e as? BoardScanError)?.reason ?: BoardScanError.Reason.unavailable
                track("failed", "reason" to reason.name, "seconds" to elapsed())
                limitReached = reason == BoardScanError.Reason.limitReached && container.entitlements.plan != Plan.diamond
                message = when (reason) {
                    BoardScanError.Reason.boardNotFound -> "No full chess board found in that picture. Get all 64 squares in view and try again."
                    BoardScanError.Reason.notEntitled -> "We couldn't confirm your plan yet. Please try again in a minute."
                    BoardScanError.Reason.limitReached -> 
                        if (container.entitlements.plan == Plan.diamond) "You've used all 300 Diamond scans for this month. They reset on the 1st."
                        else "You've used all 100 Platinum scans for this month. They reset on the 1st. Diamond has 300."
                    BoardScanError.Reason.unavailable -> "The photo couldn't be read right now. Check your connection and try again."
                }
            }
            reading = false
        }
    }

    fun load(scan: BoardScan) {
        remaining = scan.remaining
        colorsOff = scan.colorsOff
        orientation = if (scan.viewedFrom == "black") Piece.Color.black else Piece.Color.white
        // As on the last photo; else, unless the picture says otherwise, it's
        // the turn of whoever is asking.
        val side = settings?.sideToMove ?: when (scan.sideToMove) {
            "white" -> Piece.Color.white
            "black" -> Piece.Color.black
            else -> orientation
        }
        val board = BoardSetup.of(scan.placement, side)
        if (board == null) {
            message = "The photo couldn't be read right now. Please try again."
            return
        }
        // A king in check settles whose turn it is.
        val other = board.copy(sideToMove = side.opposite)
        setup = if (board.problem == BoardSetup.Problem.OpponentInCheck && other.problem == null) other else board
    }

    /** Debug screenshots: the picture shown next to a preview board. */
    fun previewPhoto(path: String) { photo = BitmapFactory.decodeFile(path) }

    // MARK: - Fixing the board

    fun setSelected(man: BoardSetup.Man?) {
        val square = selected ?: return
        edit("piece") { it.with(square, man) }
        selected = null
    }

    var sideToMove: Piece.Color
        get() = setup?.sideToMove ?: Piece.Color.white
        set(value) = edit("to_move") { it.copy(sideToMove = value) }

    /**
     * The side at the bottom of the picture. Changing it keeps the picture
     * as it is and renames the squares.
     */
    var bottomSide: Piece.Color
        get() = orientation
        set(value) {
            if (value == orientation) return
            orientation = value
            selected = null
            edit("photo_side") { it.rotated() }
        }

    /** For a picture taken from the side of the board. */
    fun turnBoard() {
        selected = null
        colorsOff = false
        edit("turn") { it.quarterTurned() }
    }

    private fun edit(what: String, change: (BoardSetup) -> BoardSetup) {
        val board = setup ?: return
        val changed = change(board)
        if (changed == board) return
        setup = changed
        remember()
        if (changes.add(what)) track("changed", "change" to what)
        clearResult()
    }

    private fun remember() {
        val board = setup ?: return
        settings = Settings(board.sideToMove, orientation, SystemClock.elapsedRealtime())
    }

    private fun clearResult() {
        searchTask?.cancel()
        thinking = false
        suggestions = emptyList()
        liked = null
        evaluation = null
        message = null
    }

    private fun kings(color: Piece.Color) =
        setup?.boardPieces?.count { it.kind == Piece.Kind.king && it.color == color } ?: 0

    /** Says on the button itself why it can't be used yet. */
    val findTitle: String
        get() {
            val problem = setup?.problem ?: return "Find the best move"
            return if (problem is BoardSetup.Problem.KingCount && kings(problem.color) == 0) "Add the ${problem.color.name} king first"
            else "Fix the board first"
        }

    val problemText: String?
        get() = when (val problem = setup?.problem) {
            is BoardSetup.Problem.KingCount ->
                if (kings(problem.color) == 0) "${name(problem.color)} king is missing. Tap a square to fix it."
                else "${name(problem.color)} has more than one king. Tap a square to fix it."
            BoardSetup.Problem.PawnOnEdge -> "Pawns can't stand on the first or last row. Tap a square to fix it."
            is BoardSetup.Problem.TooManyPieces -> "${name(problem.color)} has too many pieces. Tap a square to fix it."
            BoardSetup.Problem.OpponentInCheck ->
                "${name(sideToMove.opposite)} is in check, so it must be ${name(sideToMove.opposite)}'s turn."
            null -> null
        }

    // MARK: - Best move

    fun findBestMove() {
        val setup = setup ?: return
        if (setup.problem != null || thinking) return
        clearResult()
        selected = null
        val fen = setup.fen
        confirmed = fen.split(" ").take(2).joinToString(" ") to SystemClock.elapsedRealtime()
        remember()
        val position = Position.of(fen) ?: return
        val board = Board(position)
        val canMove = position.pieces.any { it.color == setup.sideToMove && board.legalMoves(it.square).isNotEmpty() }
        if (!canMove) {
            message = if (setup.isInCheck(setup.sideToMove)) "Checkmate. ${name(setup.sideToMove.opposite)} has won."
                      else "Stalemate. The game is a draw."
            return
        }
        thinking = true
        searchTask = scope.launch {
            val best = search(fen)
            if (!isActive) return@launch
            thinking = false
            suggestions = best.mapNotNull { suggestion(it, setup) }
            val first = best.firstOrNull()
            if (first == null || suggestions.isEmpty()) {
                message = "The engine couldn't finish. Please try again."
                return@launch
            }
            evaluation = evaluation(first, setup.sideToMove)
            track("solved", "count" to suggestions.size.toString(), *outcome())
        }
    }

    companion object {
        private const val SAME_GAME_MS = 5 * 60 * 1000L

        private suspend fun search(fen: String): List<CandidateMove> {
            val big = StockfishNets.big ?: return emptyList()
            val small = StockfishNets.small ?: return emptyList()
            val engine = UCIEngine.shared
            return try {
                engine.startIfNeeded(evalFileBig = big, evalFileSmall = small)
                // Full strength, whatever level the last game was played at.
                engine.searchCandidates(
                    fen = fen, movetimeMs = 2500, count = 4, options = StrengthLevel.level(10).uciOptions,
                ).equallyStrong()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                emptyList()
            }
        }

        private fun suggestion(candidate: CandidateMove, setup: BoardSetup): Suggestion? {
            val move = OpponentMove.of(candidate.moveUCI) ?: return null
            val session = GameSession(GameConfig(startFEN = setup.fen, opponent = GameConfig.Opponent.HumanLocal))
            session.start()
            val piece = session.piece(move.from) ?: return null
            if (session.attemptUserMove(move.from, move.to) == MoveOutcome.needsPromotion) {
                session.completePromotion(move.promotion ?: Piece.Kind.queen)
            }
            val played = session.moveHistory.lastOrNull() ?: return null
            val castling = played.san.startsWith("O-O")
            var detail = "${name(piece.kind)} from ${move.from.notation} to ${move.to.notation}"
            move.promotion?.let { detail += ", becomes a ${name(it).lowercase()}" }
            if (castling) detail = if (played.san.startsWith("O-O-O")) "Castle queenside" else "Castle kingside"
            var reply: String? = null
            var replyArrow: BoardArrow? = null
            candidate.line.getOrNull(1)?.let { OpponentMove.of(it) }?.let { next ->
                if (session.attemptUserMove(next.from, next.to) == MoveOutcome.needsPromotion) {
                    session.completePromotion(next.promotion ?: Piece.Kind.queen)
                }
                if (session.moveHistory.size == 2) {
                    reply = "${name(setup.sideToMove.opposite)} likely plays ${session.moveHistory.last().san}"
                    replyArrow = BoardArrow(next.from, next.to, Sys.orange, dotted = true)
                }
            }
            return Suggestion(candidate.moveUCI, played.san, detail, BoardArrow(move.from, move.to, Sys.green), castling,
                              setup.reason(candidate.line, candidate.scoreMate, candidate.scoreCp), reply, replyArrow)
        }

        private fun evaluation(best: CandidateMove, side: Piece.Color): String {
            best.scoreMate?.let { return "${name(if (it > 0) side else side.opposite)} mates in ${abs(it)}" }
            val score = best.scoreCp ?: 0
            if (abs(score) < 50) return "The position is about equal"
            val words = if (abs(score) >= 300) "is winning" else if (abs(score) >= 150) "is clearly better" else "is slightly better"
            return "${name(if (score > 0) side else side.opposite)} $words"
        }

        fun name(color: Piece.Color): String = if (color == Piece.Color.white) "White" else "Black"

        fun name(kind: Piece.Kind): String = kind.name.replaceFirstChar { it.uppercase() }

        /**
         * Upright (camera photos carry their rotation as a tag) and at most
         * 1600 px on the long side: enough to tell the pieces apart, small
         * enough to send quickly.
         */
        private fun loadUpright(uri: Uri): Bitmap? {
            val resolver = App.context.contentResolver
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
            val longest = max(bounds.outWidth, bounds.outHeight)
            if (longest <= 0) return null
            var sample = 1
            while (longest / (sample * 2) >= 1600) sample *= 2
            val options = BitmapFactory.Options().apply { inSampleSize = sample }
            val decoded = resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) } ?: return null
            val degrees = runCatching {
                resolver.openInputStream(uri)?.use {
                    when (ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
                        ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                        ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                        ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                        else -> 0f
                    }
                }
            }.getOrNull() ?: 0f
            val scale = minOf(1f, 1600f / max(decoded.width, decoded.height))
            val small = if (scale == 1f) decoded else Bitmap.createScaledBitmap(
                decoded, (decoded.width * scale).roundToInt(), (decoded.height * scale).roundToInt(), true)
            if (degrees == 0f) return small
            return Bitmap.createBitmap(small, 0, 0, small.width, small.height, Matrix().apply { postRotate(degrees) }, true)
        }
    }
}
