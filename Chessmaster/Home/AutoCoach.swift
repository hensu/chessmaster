// Chessmaster — GPL-3.0-or-later
import SwiftUI
import ChessDomain
import PersistenceKit

/// The proactive first AI report. A trial/paid player who has never seen
/// the coach is the subscriber most likely to churn — 3 of 4 trialists in
/// Oct 2026 never tapped "Get AI Coaching". So on their next app open we
/// generate the report for their latest game in the background and hand
/// them the finished result, instead of waiting for a tap.
///
/// Once per player: the first completed report (auto or manual, on any
/// device) retires it for good. Generation failures retry on later opens,
/// capped at 3 attempts so a broken game can't burn model spend forever.
enum AutoCoach {
    struct Ready: Identifiable {
        let game: GameRecord
        let report: CoachingReport
        var id: String { game.id }
    }

    private static let doneKey = "autoCoach.done"
    private static let attemptsKey = "autoCoach.attempts"
    private static let maxAttempts = 3
    /// Too-short games give the coach nothing to say.
    private static let minPlies = 16

    /// Cheap local gate — no network. Returns the game worth coaching.
    @MainActor
    static func candidate(games: [GameRecord], container: DependencyContainer) -> GameRecord? {
        let defaults = UserDefaults.standard
        guard !ProcessInfo.processInfo.arguments.contains("--uitest"),
              container.entitlements.isPremium,
              container.sync.isConfigured, container.sync.isSignedIn,
              !defaults.bool(forKey: doneKey),
              defaults.integer(forKey: attemptsKey) < maxAttempts else { return nil }
        if games.contains(where: { $0.coachingJSON != nil }) {
            defaults.set(true, forKey: doneKey)
            return nil
        }
        return games
            .filter { $0.opponentType == "engine" && $0.termination != "aborted" }
            .filter { (GameReplay(pgn: $0.pgn)?.plies.count ?? 0) >= minPlies }
            .max { $0.endedAt < $1.endedAt }
    }

    /// Confirms with the server that this player has no report anywhere,
    /// then generates one. nil = nothing to show (already coached, offline,
    /// or the model failed — a later open retries).
    @MainActor
    static func run(for game: GameRecord, container: DependencyContainer) async -> Ready? {
        let defaults = UserDefaults.standard
        switch await container.sync.hasCompletedCoachingReport() {
        case .some(true):
            defaults.set(true, forKey: doneKey)
            return nil
        case .none:
            return nil   // unknown — never spend a report on a guess
        case .some(false):
            break
        }
        defaults.set(defaults.integer(forKey: attemptsKey) + 1, forKey: attemptsKey)
        let plan = container.entitlements.plan.rawValue
        container.sync.track("auto_coach_started", ["plan": plan])
        guard let report = try? await CoachingGenerator.generate(gameID: game.id, sync: container.sync),
              let data = try? JSONEncoder().encode(report),
              let json = String(data: data, encoding: .utf8) else {
            container.sync.track("auto_coach_failed", ["plan": plan])
            return nil
        }
        try? container.games.updateCoaching(id: game.id, coachingJSON: json)
        defaults.set(true, forKey: doneKey)
        container.sync.track("auto_coach_ready", ["plan": plan])
        let updated = (try? container.games.game(id: game.id)) ?? game
        return Ready(game: updated, report: report)
    }
}

/// "Your coach reviewed your last game" — the finished report, one tap away.
struct AutoCoachCard: View {
    let ready: AutoCoach.Ready
    let onOpen: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var outcome: String {
        let game = ready.game
        if game.result == "draw" { return "Draw" }
        let won = (game.result == "whiteWin" && game.playerColor == "white")
            || (game.result == "blackWin" && game.playerColor == "black")
        return won ? "Win" : "Loss"
    }

    private var opponent: String {
        ready.game.opponentType == "friend" ? "a friend" : "Level \(ready.game.engineLevel ?? 1)"
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "sparkles")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.green)
                .padding(.top, 28)

            Text("Your AI coach reviewed your last game")
                .font(.title3.weight(.bold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Text("\(outcome) vs \(opponent) · \(ready.game.endedAt.formatted(.relative(presentation: .named)))")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)

            Text(ready.report.summary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .padding(.horizontal, 24)

            Button {
                onOpen()
            } label: {
                Text("See my report")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(Color.green.opacity(0.85), in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 24)
            .accessibilityIdentifier("autoCoachOpen")

            Button("Later") { dismiss() }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.bottom, 20)
        }
        .presentationDetents([.height(440)])
        .presentationDragIndicator(.visible)
    }
}

/// Re-engagement for subscribers who stopped using the coach: after 3
/// finished games in a row without tapping "Get AI Coaching", the next
/// game's report is generated automatically and shown (post-game analysis
/// if they open it, else the Home card). Then it's back to the button and
/// the count starts over. A manual tap resets the count.
enum CoachHabit {
    private static let skippedKey = "coachHabit.skipped"
    private static let dueKey = "coachHabit.dueGame"
    static let threshold = 3
    private static let minPlies = 16

    /// Call once per finished game (after it's saved).
    @MainActor
    static func gameFinished(_ record: GameRecord, container: DependencyContainer) {
        guard !ProcessInfo.processInfo.arguments.contains("--uitest"),
              container.sync.isConfigured,
              record.termination != "aborted",
              (GameReplay(pgn: record.pgn)?.plies.count ?? 0) >= minPlies else { return }
        // Free trial and the first games after it: see TrialCoach.
        if TrialCoach.gameFinished(record, container: container) { return }
        guard container.entitlements.isPremium else { return }
        let defaults = UserDefaults.standard
        let skipped = defaults.integer(forKey: skippedKey)
        if skipped >= threshold {
            defaults.set(record.id, forKey: dueKey)
            defaults.set(0, forKey: skippedKey)
            container.sync.track("coach_habit_due", ["plan": container.entitlements.plan.rawValue])
        } else {
            defaults.set(skipped + 1, forKey: skippedKey)
        }
    }

    /// The player asked for a report themselves.
    static func coachingRequested() {
        UserDefaults.standard.set(0, forKey: skippedKey)
    }

    static func markDue(_ gameID: String) {
        UserDefaults.standard.set(gameID, forKey: dueKey)
    }

    static func isDue(_ gameID: String) -> Bool {
        UserDefaults.standard.string(forKey: dueKey) == gameID
    }

    static func clearDue() {
        UserDefaults.standard.removeObject(forKey: dueKey)
    }

    /// The due game if it still has no report (the player closed the game
    /// without opening its analysis).
    @MainActor
    static func dueGame(container: DependencyContainer) -> GameRecord? {
        guard let id = UserDefaults.standard.string(forKey: dueKey),
              container.entitlements.isPremium || TrialCoach.isLastLook(id, container: container)
        else { return nil }
        guard let game = try? container.games.game(id: id), game.coachingJSON == nil else {
            clearDue()
            return nil
        }
        return game
    }

    /// Generates the due game's report for the Home card.
    @MainActor
    static func run(for game: GameRecord, container: DependencyContainer) async -> AutoCoach.Ready? {
        clearDue()
        let plan = container.entitlements.plan.rawValue
        let trigger = TrialCoach.trigger(for: game.id, container: container)
        container.sync.track("auto_coach_started", ["plan": plan, "trigger": trigger])
        guard let report = try? await CoachingGenerator.generate(gameID: game.id, sync: container.sync),
              let data = try? JSONEncoder().encode(report),
              let json = String(data: data, encoding: .utf8) else {
            container.sync.track("auto_coach_failed", ["plan": plan, "trigger": trigger])
            return nil
        }
        try? container.games.updateCoaching(id: game.id, coachingJSON: json)
        container.sync.track("auto_coach_ready", ["plan": plan, "trigger": trigger])
        let updated = (try? container.games.game(id: game.id)) ?? game
        return AutoCoach.Ready(game: updated, report: report)
    }
}

/// The coach during a free trial, and just after one ends unpaid.
///
/// Most trials start on the onboarding upgrade sheet and end without the
/// player ever seeing the coach again (Dec 2026: 5% of trials paid, 13 of 20
/// had renewal off). So:
///
/// - **In the trial** every finished game is due: its report runs by itself
///   through the CoachHabit path (analysis if they open it, else Home).
/// - **Renewal switched off**: in the trial's last two days Home shows a
///   "keep your coach" card that opens Apple's subscription screen.
/// - **After it ends unpaid**, for the next 3 games within 14 days: the
///   first gets one last full report (the server allows exactly one), the
///   next two show a locked "your coach found N mistakes" teaser. Then it
///   stops for good.
enum TrialCoach {
    private static let trialEndKey = "trialCoach.trialEnd"
    private static let lapsedGamesKey = "trialCoach.lapsedGames"
    static let lapsedGameLimit = 3
    private static let lapsedWindow: TimeInterval = 14 * 86_400
    private static let keepWindow: TimeInterval = 2 * 86_400

    /// DEBUG: `--trial-coach=trial|keep|lapsed` forces a state (previews).
    private static var forced: String? {
        #if DEBUG
        ProcessInfo.processInfo.arguments
            .first { $0.hasPrefix("--trial-coach=") }
            .map { String($0.dropFirst("--trial-coach=".count)) }
        #else
        nil
        #endif
    }

    /// The running trial's end; also remembers it for the lapsed window.
    @MainActor
    static func trialEnd(container: DependencyContainer) -> Date? {
        if forced == "trial" || forced == "keep" { return Date().addingTimeInterval(86_400) }
        guard container.entitlements.isPremium,
              let end = container.entitlements.trialEndsAt, end > Date() else { return nil }
        remember(end)
        return end
    }

    /// Writes only when the value changed. This is read from HomeScreen's
    /// body, and any UserDefaults write re-renders its @AppStorage: an
    /// unconditional write here looped body forever and froze the app for
    /// every player in a trial (1.0.11 build 73).
    private static func remember(_ end: Date) {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: trialEndKey) as? Date != end {
            defaults.set(end, forKey: trialEndKey)
        }
    }

    /// The trial's end when the player has switched renewal off and it is
    /// within two days — the moment to ask them to keep the coach.
    @MainActor
    static func keepEnd(container: DependencyContainer) -> Date? {
        guard let end = trialEnd(container: container),
              forced == "keep" || container.entitlements.autoRenewOff,
              end.timeIntervalSinceNow <= keepWindow else { return nil }
        return end
    }

    /// A trial ended unpaid in the past 14 days.
    @MainActor
    static func lapsed(container: DependencyContainer) -> Bool {
        if forced == "lapsed" { return true }
        guard !container.entitlements.isPremium,
              let end = UserDefaults.standard.object(forKey: trialEndKey) as? Date else { return false }
        let since = Date().timeIntervalSince(end)
        return since > 0 && since <= lapsedWindow
    }

    private static var lapsedGames: [String] {
        UserDefaults.standard.stringArray(forKey: lapsedGamesKey) ?? []
    }

    /// Called from CoachHabit.gameFinished for a game worth coaching.
    /// True when the trial rules took the game.
    @MainActor
    static func gameFinished(_ record: GameRecord, container: DependencyContainer) -> Bool {
        if trialEnd(container: container) != nil {
            CoachHabit.markDue(record.id)
            container.sync.track("coach_habit_due", [
                "plan": container.entitlements.plan.rawValue, "trigger": "trial"])
            return true
        }
        guard lapsed(container: container) else { return false }
        var games = lapsedGames
        guard games.count < lapsedGameLimit, !games.contains(record.id) else { return true }
        games.append(record.id)
        UserDefaults.standard.set(games, forKey: lapsedGamesKey)
        if games.count == 1 { CoachHabit.markDue(record.id) }
        container.sync.track("trial_lapsed_game", ["n": String(games.count)])
        return true
    }

    /// The first game after the trial ended: one last full report, free.
    @MainActor
    static func isLastLook(_ gameID: String, container: DependencyContainer) -> Bool {
        lapsed(container: container) && lapsedGames.first == gameID
    }

    /// The next two: the report is locked behind the upgrade sheet.
    @MainActor
    static func isTeaser(_ gameID: String, container: DependencyContainer) -> Bool {
        lapsed(container: container) && lapsedGames.dropFirst().contains(gameID)
    }

    /// GA `trigger` for an automatic report.
    @MainActor
    static func trigger(for gameID: String, container: DependencyContainer) -> String {
        if isLastLook(gameID, container: container) { return "last_look" }
        if FirstReview.isFree(container: container) { return "first_free" }
        return trialEnd(container: container) != nil ? "trial" : "habit"
    }
}

/// The first AI review is free. More than half of new accounts never played
/// a game and 3% ever saw a review (Dec 2026), because the coach sat behind
/// the upgrade sheet. A free player who has never had a report gets one; the
/// server allows exactly one per account (`generate-coaching-report`).
enum FirstReview {
    private static let usedKey = "firstReview.used"

    /// Whether this player's next report is the free one. Local only: the
    /// server has the last word, and `refused()` records a no.
    @MainActor
    static func isFree(container: DependencyContainer) -> Bool {
        !container.entitlements.isPremium
            && container.sync.isConfigured
            && !UserDefaults.standard.bool(forKey: usedKey)
    }

    /// A report exists (this one, or an earlier one found on the device).
    static func markUsed() {
        if !UserDefaults.standard.bool(forKey: usedKey) {
            UserDefaults.standard.set(true, forKey: usedKey)
        }
    }
}

/// "Your AI coach stops tomorrow" — Home card for a trial with renewal off.
struct KeepCoachCard: View {
    let endsAt: Date
    let onKeep: () -> Void

    private var title: String {
        Calendar.current.isDateInToday(endsAt) ? "Your AI coach stops today"
            : Calendar.current.isDateInTomorrow(endsAt) ? "Your AI coach stops tomorrow"
            : "Your AI coach stops in 2 days"
    }

    var body: some View {
        Button(action: onKeep) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text("Your free trial is ending and renewal is off. Keep your coach to get a review of every game.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                    Text("Keep my coach")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.top, 2)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding()
            .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.green.opacity(0.5), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("keepCoach")
    }
}
