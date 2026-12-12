// Chessmaster — GPL-3.0-or-later
import Foundation
import UserNotifications

/// Local nudges for trial/paid players who have never used the AI coach —
/// the feature they're paying for. Tapping opens Play, where AutoCoach
/// generates their first report and hands it over, so the notification
/// only has to bring them back.
///
/// - "coach-ready": next day at the player's usual play hour.
/// - "coach-trial-end": the day before the free trial ends (trial only).
/// - "coach-play" / "coach-play-2": a trial with no game for the coach to
///   review yet: tomorrow and two days later, asking for one game.
///
/// Rescheduled on the same hooks as ReengagementNotifier (launch,
/// background, after games); cancelled once the player has a report.
@MainActor
enum CoachNudgeNotifier {
    private static let readyID = "coach-ready"
    private static let trialEndID = "coach-trial-end"
    private static let trialKeepID = "coach-trial-keep"
    private static let playIDs = ["coach-play", "coach-play-2"]

    static func refresh(container: DependencyContainer) {
        guard !ProcessInfo.processInfo.arguments.contains("--uitest") else { return }
        let games = (try? container.games.recentGames()) ?? []
        // Same gate as the in-app report: premium, never coached, a game worth coaching.
        let neverCoached = AutoCoach.candidate(games: games, container: container) != nil
        // Free trial: a finished game whose automatic report is still waiting,
        // and a trial that will lapse because renewal is off (see TrialCoach).
        let trialEndsAt = TrialCoach.trialEnd(container: container)
        let reportWaiting = trialEndsAt != nil && CoachHabit.dueGame(container: container) != nil
        let keepEnd = trialEndsAt != nil && container.entitlements.autoRenewOff ? trialEndsAt : nil
        // Free trial with nothing to review: the coach needs a game first.
        let needsGame = trialEndsAt != nil && !neverCoached && !reportWaiting
        guard neverCoached || reportWaiting || keepEnd != nil || needsGame else {
            cancelAll(); return
        }
        let hour = ReengagementNotifier.usualPlayHour(games: games)
        Task {
            await schedule(ready: neverCoached || reportWaiting,
                           trialEndsAt: neverCoached ? trialEndsAt : nil,
                           keepEnd: keepEnd, playBefore: needsGame ? trialEndsAt : nil, hour: hour)
        }
    }

    static func cancelAll() {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [readyID, trialEndID, trialKeepID] + playIDs)
    }

    private static func schedule(ready: Bool, trialEndsAt: Date?, keepEnd: Date?,
                                 playBefore: Date?, hour: Int) async {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return }
        cancelAll()
        let cal = Calendar.current
        let now = Date()

        if ready, let base = cal.date(byAdding: .day, value: 1, to: now),
           let fire = cal.date(bySettingHour: hour, minute: 0, second: 0, of: base) {
            await add(id: readyID, at: fire, reason: "coach_ready",
                      title: "Your AI coach is ready 🧠",
                      body: trialEndsAt == nil
                        ? "See where your last game turned — and how to play it better next time."
                        : "See where your last game turned — and how to play it better. It's included in your free trial.")
        }

        // No game to review yet: ask for one, tomorrow and two days after
        // (each launch or finished game reschedules or cancels these).
        if let playBefore {
            for (id, days) in zip(playIDs, [1, 3]) {
                guard let base = cal.date(byAdding: .day, value: days, to: now),
                      let fire = cal.date(bySettingHour: hour, minute: 0, second: 0, of: base),
                      fire < playBefore else { continue }
                await add(id: id, at: fire, reason: "coach_play",
                          title: "Your AI coach is waiting ♟️",
                          body: "Play one game and get a full review of it: where it turned and what to do next time. It's included in your free trial.")
            }
        }

        // The day before the trial ends — their last chance to see the value
        // before being charged (or cancelling).
        if let keepEnd,
           let dayBefore = cal.date(byAdding: .day, value: -1, to: keepEnd),
           let fire = cal.date(bySettingHour: hour, minute: 0, second: 0, of: dayBefore),
           fire > now.addingTimeInterval(3600) {
            // Renewal is off: ask them to keep the coach (replaces the
            // "haven't tried it" reminder below, which fires at the same time).
            await add(id: trialKeepID, at: fire, reason: "coach_trial_keep",
                      title: "Your AI coach stops tomorrow",
                      body: "Your free trial ends tomorrow and renewal is off. Keep your coach to get a review of every game.")
        } else if let trialEndsAt,
           let dayBefore = cal.date(byAdding: .day, value: -1, to: trialEndsAt),
           let fire = cal.date(bySettingHour: hour, minute: 0, second: 0, of: dayBefore),
           fire > now.addingTimeInterval(2 * 3600) {
            await add(id: trialEndID, at: fire, reason: "coach_trial_end",
                      title: "Your trial ends tomorrow",
                      body: "You haven't tried your AI coach yet — get a personal review of your last game before it ends.")
        }
    }

    private static func add(id: String, at fire: Date, reason: String, title: String, body: String) async {
        guard fire > Date() else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["reason": reason, "tier": 0, "action": "play"]
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire),
            repeats: false)
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
