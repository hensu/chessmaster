// Chessmaster — GPL-3.0-or-later
package com.hensu.chessmaster

import android.content.Intent
import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

object NotificationPermission {
    /**
     * Ask once for full (loud) notification permission — banner, sound, badge.
     * Call at a high-intent moment (after a win); it no-ops if the user has
     * already been asked. This is the chess.com-style ask that makes streak
     * and re-engagement notifications actually visible.
     */
    suspend fun requestFullIfNeeded() {
        if (LocalNotifications.status() != LocalNotifications.Status.notDetermined) return
        suspendCancellableCoroutine { continuation ->
            LocalNotifications.requestAuthorization { if (continuation.isActive) continuation.resume(Unit) }
        }
    }

    /** The source of the "Turn on notifications?" alert RootView is showing, or null. */
    var nudge: String? by mutableStateOf(null)

    /**
     * The system prompt when the player has never been asked; when they
     * said no, our own alert with a button to the app's notification
     * settings (once per source). Call at the moments notifications matter:
     * the 3rd finished game ("games") and a subscription start ("subscribed").
     */
    suspend fun askOrNudge(source: String, sync: SyncService) {
        when (LocalNotifications.status()) {
            LocalNotifications.Status.notDetermined -> requestFullIfNeeded()
            LocalNotifications.Status.denied -> {
                if (App.arguments.contains("--uitest")) return
                val key = "notifNudge.$source"
                if (Defaults.standard.bool(key) || nudge != null) return
                Defaults.standard.set(key, true)
                sync.track("notif_nudge_shown", mapOf("source" to source))
                nudge = source
            }
            else -> {}
        }
    }

    /** Lets "subscribed" nudge again at the next subscription. */
    fun resetNudge(source: String) {
        if (Defaults.standard.bool("notifNudge.$source")) Defaults.standard.set("notifNudge.$source", false)
    }

    fun openSettings() {
        App.context.startActivity(
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, App.context.packageName)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }
}
