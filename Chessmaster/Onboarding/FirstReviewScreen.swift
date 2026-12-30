// Chessmaster — GPL-3.0-or-later
import SwiftUI
import AnalysisKit
import BoardUI
import ChessDomain
import PersistenceKit

/// Play-first onboarding, right after sign-up: the AI coach's review of the
/// game the player just played (their free first one, `FirstReview`).
///
/// One idea per screen: while the coach works, the player's own game replays
/// on the board; then the summary, the turning point marked on the board
/// (red = played, green = better), and what to try next. The full analysis
/// screen stays in History for later.
struct FirstReviewScreen: View {
    let onContinue: () -> Void

    @State private var model: AnalysisViewModel
    @Environment(DependencyContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Which "what the coach is doing" line shows while waiting.
    @State private var statusIndex = 0
    @State private var revealed = false

    private static let emerald = Color(red: 0.063, green: 0.725, blue: 0.506)
    private static let statuses = [
        "Replaying your moves",
        "Finding where the game turned",
        "Writing your review",
    ]

    init(game: GameRecord, onContinue: @escaping () -> Void) {
        _model = State(initialValue: AnalysisViewModel(game: game))
        self.onContinue = onContinue
    }

    private var orientation: Piece.Color { model.game.playerColor == "black" ? .black : .white }

    var body: some View {
        VStack(spacing: 0) {
            if let report = model.coachingReport {
                review(report)
            } else if model.coachingError != nil {
                unavailable
            } else {
                waiting
            }
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .trackScreen("First Review")
        .onAppear {
            model.attach(container: container)
            if model.coachingReport == nil { model.requestCoaching(automatic: true) }
        }
        // Not eligible after all (this account already had its free review):
        // the upgrade sheet is the next screen anyway.
        .onChange(of: model.showPaywall) { _, show in
            if show {
                model.showPaywall = false
                onContinue()
            }
        }
        .onChange(of: model.coachingReport != nil) { _, ready in
            guard ready else { return }
            container.sync.track("auto_coach_shown", ["trigger": "first_free"])
            withAnimation(.easeOut(duration: 0.5)) { revealed = true }
        }
    }

    // MARK: - Waiting

    /// The player's game replays move by move while the report is written.
    private var waiting: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 16)
            BoardView(
                pieces: model.currentBoardPieces,
                orientation: orientation,
                lastMove: model.lastMove,
                showsCoordinates: false,
                interactive: false
            )
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 300)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.16), radius: 22, y: 12)
            .accessibilityHidden(true)

            Image(systemName: "sparkles")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Self.emerald)
                .symbolEffect(.pulse, isActive: !reduceMotion)
                .padding(.top, 36)
            Text("Your coach is reviewing\nyour game")
                .font(.system(size: 28, weight: .bold))
                .multilineTextAlignment(.center)
                .padding(.top, 12)
            Text(Self.statuses[statusIndex])
                .font(.callout)
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
                .id(statusIndex)
                .transition(.opacity)
                .padding(.top, 8)
            Spacer(minLength: 16)
            Text("About half a minute")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .padding(.bottom, 28)
        }
        .padding(.horizontal, 28)
        .task {
            // Replay the game on a loop, and walk the status lines once.
            model.jump(to: 0)
            var tick = 0
            while !Task.isCancelled, model.coachingReport == nil, model.coachingError == nil {
                try? await Task.sleep(for: .milliseconds(650))
                tick += 1
                withAnimation(.easeInOut(duration: 0.3)) {
                    model.jump(to: model.currentPly >= model.plyCount ? 0 : model.currentPly + 1)
                }
                if tick % 12 == 0, statusIndex < Self.statuses.count - 1 {
                    withAnimation { statusIndex += 1 }
                }
            }
        }
    }

    // MARK: - The review

    private func review(_ report: CoachingReport) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Label("YOUR FIRST REVIEW", systemImage: "sparkles")
                        .font(.caption.weight(.bold))
                        .tracking(0.8)
                        .foregroundStyle(Self.emerald)
                        .padding(.top, 28)
                    Text("Here's what your coach saw")
                        .font(.system(size: 30, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                    Text(report.summary)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)

                    if let moment = report.keyMoments.first {
                        turningPoint(moment)
                            .padding(.top, 24)
                    }

                    if !report.studyTips.isEmpty {
                        Text("In your next game")
                            .font(.title3.bold())
                            .padding(.top, 28)
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(report.studyTips.prefix(2).enumerated()), id: \.offset) { _, tip in
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(Self.emerald)
                                    Text(tip)
                                        .font(.callout)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .padding(.top, 12)
                    }

                    if !report.encouragement.isEmpty {
                        Text(report.encouragement)
                            .font(.callout.italic())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 24)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 24)
                .opacity(revealed ? 1 : 0)
                .offset(y: revealed || reduceMotion ? 0 : 14)
            }
            .scrollIndicators(.hidden)
            .onAppear {
                // Reopened with the report already cached: no fade to wait for.
                if !revealed { withAnimation(.easeOut(duration: 0.5)) { revealed = true } }
            }

            Divider().opacity(0.5)
            CapsuleCTA(label: "Continue", enabled: true, action: onContinue)
                .padding(.top, 14)
        }
    }

    /// The first key moment, on the board the way the coach marks it.
    private func turningPoint(_ moment: CoachingReport.KeyMoment) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("The turning point")
                .font(.title3.bold())
            if let replay = model.replay, moment.ply >= 1, moment.ply <= replay.plies.count {
                BoardView(
                    pieces: replay.boardPieces(atPly: moment.ply - 1),
                    orientation: orientation,
                    arrows: arrows(for: moment, in: replay),
                    showsCoordinates: false,
                    interactive: false
                )
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityHidden(true)
            }
            HStack(spacing: 14) {
                moveChip("You played", moment.movePlayed, .red)
                moveChip("Better", moment.betterMove, .green)
            }
            Text(moment.whatWentWrong)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Text(moment.betterPlan)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func moveChip(_ label: String, _ move: String, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(label)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(move)
                .font(.footnote.weight(.bold).monospaced())
        }
        .accessibilityElement(children: .combine)
    }

    /// Red = the move played at this moment, green = the engine's move.
    private func arrows(for moment: CoachingReport.KeyMoment, in replay: GameReplay) -> [BoardArrow] {
        var arrows: [BoardArrow] = []
        if let played = OpponentMove(uci: replay.plies[moment.ply - 1].uci) {
            arrows.append(BoardArrow(from: played.from, to: played.to, color: .red))
        }
        if let bestUCI = model.evalFor(ply: moment.ply)?.bestMoveUCI, let best = OpponentMove(uci: bestUCI) {
            arrows.append(BoardArrow(from: best.from, to: best.to, color: .green))
        }
        return arrows
    }

    // MARK: - Unavailable

    /// The report didn't arrive (offline, model hiccup): never block
    /// onboarding on it. The free review is still there in History.
    private var unavailable: some View {
        VStack(spacing: 0) {
            Spacer()
            Image(systemName: "sparkles")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Self.emerald)
            Text("Your review is on its way")
                .font(.system(size: 28, weight: .bold))
                .multilineTextAlignment(.center)
                .padding(.top, 16)
            Text("Your coach needs a little longer. Open this game in Profile, under Game history, and your free review will be waiting.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
                .padding(.top, 10)
            Spacer()
            CapsuleCTA(label: "Continue", enabled: true, action: onContinue)
        }
    }
}

/// Sign-up page, play-first: what the coach has ready, from the free engine
/// review of the game just played. Real numbers; the words stay locked.
struct CoachTeaserCard: View {
    let game: GameRecord

    private static let emerald = Color(red: 0.063, green: 0.725, blue: 0.506)

    private var analysis: GameAnalysis? {
        guard let json = game.analysisJSON else { return nil }
        return try? JSONDecoder().decode(GameAnalysis.self, from: Data(json.utf8))
    }

    private var outcome: String {
        if game.result == "draw" { return "Draw" }
        let won = (game.result == "whiteWin" && game.playerColor == "white")
            || (game.result == "blackWin" && game.playerColor == "black")
        return won ? "Win" : "Loss"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.headline)
                    .foregroundStyle(Self.emerald)
                Text("Your game review")
                    .font(.headline)
                Spacer()
                Image(systemName: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            HStack(spacing: 0) {
                stat(outcome, "vs Level \(game.engineLevel ?? 1)")
                if let analysis {
                    let accuracy = game.playerColor == "black" ? analysis.accuracyBlack : analysis.accuracyWhite
                    Divider().frame(height: 34)
                    stat("\(Int(accuracy.rounded()))%", "accuracy")
                    Divider().frame(height: 34)
                    stat("\(analysis.plies.count / 2)", "moves")
                }
            }
            // The coach's words, locked until the account exists.
            VStack(alignment: .leading, spacing: 9) {
                ForEach([1.0, 0.92, 0.6], id: \.self) { width in
                    Capsule()
                        .fill(Color(.systemGray4))
                        .frame(height: 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .scaleEffect(x: width, anchor: .leading)
                }
            }
            .accessibilityHidden(true)
        }
        .padding(20)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.title3.bold().monospacedDigit())
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
