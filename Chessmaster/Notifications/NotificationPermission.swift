// Chessmaster — GPL-3.0-or-later
import SupabaseSync
import UIKit
import UserNotifications

enum NotificationPermission {
    /// Ask once for full (loud) notification permission — banner, sound, badge.
    /// Call at a high-intent moment (after a win); it no-ops if the user has
    /// already been asked. This is the chess.com-style ask that makes streak
    /// and re-engagement notifications actually visible.
    @MainActor static func requestFullIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    /// The system prompt when the player has never been asked; when they
    /// said no, `nudgeIfDenied`. Call at the moments notifications matter:
    /// the 3rd finished game ("games") and a subscription start ("subscribed").
    @MainActor static func askOrNudge(source: String, sync: SyncService) async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        if status == .notDetermined {
            await requestFullIfNeeded()
        } else if status == .denied {
            // Let the upgrade sheet (or game-over transition) finish closing,
            // or it would take the alert down with it.
            try? await Task.sleep(for: .seconds(1.5))
            nudge(source: source, sync: sync)
        }
    }

    /// Lets "subscribed" nudge again at the next subscription.
    static func resetNudge(source: String) {
        let key = "notifNudge.\(source)"
        if UserDefaults.standard.bool(forKey: key) { UserDefaults.standard.removeObject(forKey: key) }
    }

    /// iOS never shows its prompt twice, so a player who turned
    /// notifications off gets our own alert with a button to the app's
    /// notification settings. Once per source.
    @MainActor private static func nudge(source: String, sync: SyncService) {
        guard !ProcessInfo.processInfo.arguments.contains("--uitest") else { return }
        let key = "notifNudge.\(source)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        var top = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        while let next = top?.presentedViewController { top = next }
        guard let top, !(top is UIAlertController) else { return }
        UserDefaults.standard.set(true, forKey: key)
        sync.track("notif_nudge_shown", ["source": source])
        let alert = UIAlertController(
            title: "Turn on notifications?",
            message: source == "subscribed"
                ? "Your AI coach will tell you when a game review is ready and before your trial ends."
                : "Get a heads-up when your rating climbs, your streak is on the line, or a friend challenges you.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Not now", style: .cancel))
        let open = UIAlertAction(title: "Open Settings", style: .default) { _ in
            sync.track("notif_nudge_tapped", ["source": source])
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
        alert.addAction(open)
        alert.preferredAction = open
        top.present(alert, animated: true)
    }
}
