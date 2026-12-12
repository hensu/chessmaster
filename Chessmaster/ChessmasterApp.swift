// Chessmaster — GPL-3.0-or-later
import SwiftUI
import EngineKit
import GoogleSignIn

@main
struct ChessmasterApp: App {
    @State private var container = DependencyContainer()
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var pushDelegate

    init() {
        if ProcessInfo.processInfo.arguments.contains("--reset-welcome") {
            for key in ["welcome.completed", "onboarding.quizDone",
                        "onboarding.selfRating", "onboarding.goal",
                        "onboarding.firstGame", "firstReview.used"] {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(container)
                .environment(container.learnProgress)
                .onOpenURL { url in
                    if let code = FriendInvite.code(from: url) {
                        container.sync.track("friend_link_opened", [
                            "via": url.scheme == "chessmaster" ? "web_page" : "link",
                            "signed_in": container.sync.isSignedIn ? "true" : "false",
                        ])
                        container.pendingInviteCode = code
                    } else {
                        GIDSignIn.sharedInstance.handle(url)
                    }
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL, let code = FriendInvite.code(from: url),
                       container.pendingInviteCode != code {
                        container.sync.track("friend_link_opened", [
                            "via": "link", "signed_in": container.sync.isSignedIn ? "true" : "false",
                        ])
                        container.pendingInviteCode = code
                    }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            // GA engagement time / session boundaries follow the foreground.
            if phase == .active {
                container.sync.appBecameActive()
                // Auto-renew is switched off in Settings, outside the app.
                Task { await container.entitlements.refresh() }
            }
            if phase == .background { container.sync.appResignedActive() }
            // Stockfish burns CPU; never leave a search running in background.
            if phase == .background {
                Task { await UCIEngine.shared.stopSearch() }
                // Leaving the app is the moment to (re)arm "come back" nudges,
                // measured from now, so they only fire if the user stays away.
                ReengagementNotifier.refresh(container: container)
            }
        }
    }
}
