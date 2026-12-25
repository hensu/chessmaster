// Chessmaster — GPL-3.0-or-later
package com.hensu.chessmaster

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.ZoneId

/**
 * Local nudges for trial/paid players who have never used the AI coach —
 * the feature they're paying for. Tapping opens Play, where AutoCoach
 * generates their first report and hands it over, so the notification
 * only has to bring them back.
 *
 * - "coach-ready": next day at the player's usual play hour.
 * - "coach-trial-end": the day before the free trial ends (trial only).
 * - "coach-play" / "coach-play-2": a trial with no game for the coach to
 *   review yet: tomorrow and two days later, asking for one game.
 * - "coach-trial-keep": the day before a trial with renewal off ends (see TrialCoach).
 *
 * Rescheduled on the same hooks as ReengagementNotifier (launch,
 * background, after games); cancelled once the player has a report.
 */
object CoachNudgeNotifier {
    private const val readyID = "coach-ready"
    private const val trialEndID = "coach-trial-end"
    private const val trialKeepID = "coach-trial-keep"
    private val playIDs = listOf("coach-play", "coach-play-2")

    fun refresh(container: DependencyContainer) {
        if (App.arguments.contains("--uitest")) return
        MainScope().launch {
            val games = try {
                container.games.recentGames()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                emptyList()
            }
            // Same gate as the in-app report: premium, never coached, a game worth coaching.
            val neverCoached = AutoCoach.candidate(games, container) != null
            // Free trial: a finished game whose automatic report is still waiting,
            // and a trial that will lapse because renewal is off (see TrialCoach).
            val trialEndsAt = TrialCoach.trialEnd(container)
            val reportWaiting = trialEndsAt != null && CoachHabit.dueGame(container) != null
            val keepEnd = if (trialEndsAt != null && container.entitlements.autoRenewOff) trialEndsAt else null
            // Free trial with nothing to review: the coach needs a game first.
            val needsGame = trialEndsAt != null && !neverCoached && !reportWaiting
            if (!(neverCoached || reportWaiting || keepEnd != null || needsGame)) {
                cancelAll(); return@launch
            }
            val hour = ReengagementNotifier.usualPlayHour(games)
            schedule(ready = neverCoached || reportWaiting,
                     trialEndsAt = if (neverCoached) trialEndsAt else null,
                     keepEnd = keepEnd, playBefore = if (needsGame) trialEndsAt else null, hour = hour)
        }
    }

    fun cancelAll() {
        LocalNotifications.cancel(listOf(readyID, trialEndID, trialKeepID) + playIDs)
    }

    private fun schedule(ready: Boolean, trialEndsAt: Instant?, keepEnd: Instant?,
                         playBefore: Instant?, hour: Int) {
        if (!LocalNotifications.authorized) return
        cancelAll()
        val zone = ZoneId.systemDefault()
        val now = Instant.now()

        if (ready) {
            val fire = now.atZone(zone).plusDays(1).withHour(hour).withMinute(0).withSecond(0).withNano(0).toInstant()
            add(readyID, fire, "coach_ready",
                "Your AI coach is ready 🧠",
                if (trialEndsAt == null)
                    "See where your last game turned — and how to play it better next time."
                else
                    "See where your last game turned — and how to play it better. It's included in your free trial.")
        }

        // No game to review yet: ask for one, tomorrow and two days after
        // (each launch or finished game reschedules or cancels these).
        if (playBefore != null) {
            for ((id, days) in playIDs.zip(listOf(1L, 3L))) {
                val fire = now.atZone(zone).plusDays(days).withHour(hour).withMinute(0).withSecond(0).withNano(0).toInstant()
                if (fire >= playBefore) continue
                add(id, fire, "coach_play",
                    "Your AI coach is waiting ♟️",
                    "Play one game and get a full review of it: where it turned and what to do next time. It's included in your free trial.")
            }
        }

        // The day before the trial ends — their last chance to see the value
        // before being charged (or cancelling).
        val keepFire = keepEnd?.atZone(zone)?.minusDays(1)?.withHour(hour)?.withMinute(0)?.withSecond(0)?.withNano(0)?.toInstant()
        if (keepFire != null && keepFire > now.plusSeconds(3600)) {
            // Renewal is off: ask them to keep the coach (replaces the
            // "haven't tried it" reminder below, which fires at the same time).
            add(trialKeepID, keepFire, "coach_trial_keep",
                "Your AI coach stops tomorrow",
                "Your free trial ends tomorrow and renewal is off. Keep your coach to get a review of every game.")
        } else if (trialEndsAt != null) {
            val fire = trialEndsAt.atZone(zone).minusDays(1).withHour(hour).withMinute(0).withSecond(0).withNano(0).toInstant()
            if (fire > now.plusSeconds(2 * 3600)) {
                add(trialEndID, fire, "coach_trial_end",
                    "Your trial ends tomorrow",
                    "You haven't tried your AI coach yet — get a personal review of your last game before it ends.")
            }
        }
    }

    private fun add(id: String, fire: Instant, reason: String, title: String, body: String) {
        if (fire <= Instant.now()) return
        LocalNotifications.schedule(id, title, body, fire,
                                    mapOf("reason" to reason, "tier" to "0", "action" to "play"))
    }
}
