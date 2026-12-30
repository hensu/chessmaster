// SupabaseSync — Chessmaster (Android)
// GPL-3.0-or-later

package com.hensu.chessmaster

import android.util.Base64
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** What the backend read from a photo of a board. */
@Serializable
data class BoardScan(
    /** First field of a FEN. */
    val placement: String,
    /** "white" / "black", or null when the picture doesn't show whose turn it is. */
    @SerialName("side_to_move") val sideToMove: String? = null,
    /** Which side is at the bottom of the picture. */
    @SerialName("viewed_from") val viewedFrom: String,
    /** Scans left this month, when known. */
    val remaining: Int? = null,
    /** "fast" (Diamond's first scans of the month) or "normal". */
    val speed: String? = null,
    /** The board lies a quarter turn wrong: its square colors are the opposite of ours. */
    @SerialName("colors_off") val colorsOff: Boolean = false,
)

class BoardScanError(val reason: Reason) : Exception(reason.name) {
    enum class Reason { boardNotFound, notEntitled, limitReached, unavailable }
}

/**
 * Reads the position in a photo (paid; the server checks the plan again).
 * `previous`: the board the player confirmed minutes ago, as
 * "<FEN placement> w|b"; the server uses it to correct misread pieces.
 * `viewedFrom`: the side the player said that photo was taken from.
 */
suspend fun SyncService.scanBoard(jpeg: ByteArray, previous: String? = null, viewedFrom: String? = null): BoardScan {
    if (!isSignedIn) signInAnonymously()
    try {
        val image = withContext(Dispatchers.Default) { Base64.encodeToString(jpeg, Base64.NO_WRAP) }
        return invokeFunction<Map<String, String>, BoardScan>("scan-board", listOfNotNull("image" to image, previous?.let { "previous" to it },
                                viewedFrom?.let { "viewed_from" to it }).toMap())
    } catch (e: CancellationException) {
        throw e
    } catch (e: SupabaseHttpException) {
        throw BoardScanError(when (e.status) {
            422 -> BoardScanError.Reason.boardNotFound
            403 -> BoardScanError.Reason.notEntitled
            429 -> BoardScanError.Reason.limitReached
            else -> BoardScanError.Reason.unavailable
        })
    } catch (e: Exception) {
        throw BoardScanError(BoardScanError.Reason.unavailable)
    }
}
