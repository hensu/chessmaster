// Chessmaster — GPL-3.0-or-later
import SwiftUI
import BoardUI
import ChessDomain
import ChessKit
import PersistenceKit

/// Cal AI-style onboarding: one question per screen (back arrow + progress
/// bar, big left-aligned headline, option cards, pinned capsule CTA), a
/// computed "chess score" reveal, a promise, then account creation. The
/// quiz runs once; sign-in greets every signed-out launch after that.
///
/// **Play first** (`app_config` flag `play_first`): more than half of new
/// accounts never played a game (Dec 2026), after the full quiz, sign-up and
/// the upgrade sheet. With the flag on the quiz is three questions, then one
/// game with its free engine review, then sign-up, then the AI coach's review
/// of that game (the free first one, `FirstReview`), then the upgrade sheet.
struct WelcomeScreen: View {
    @Environment(DependencyContainer.self) private var container
    let onDone: () -> Void

    @AppStorage("onboarding.quizDone") private var quizDone = false
    @AppStorage("onboarding.selfRating") private var selfRating = 0
    @AppStorage("onboarding.goal") private var goal = ""
    /// Play first: the game played during onboarding (id), kept so a
    /// relaunch before sign-up still leads to its review.
    @AppStorage("onboarding.firstGame") private var firstGameID = ""
    @State private var playFirst = false
    @State private var showFirstGame = false
    /// Built once when Play is tapped (the level seeds itself on first read).
    @State private var firstGameConfig = GameConfig()
    @State private var firstGameStarted: Date?

    private enum Step: Int, CaseIterable {
        case landing
        case goal, experience, rating, opening, midgame, endgame, hero, rivals, source
        case computing, score, promise, firstGame, signup, name, review, paywall
    }
    @State private var step: Step = .landing

    // Quiz answers.
    @State private var experience = ""
    @State private var sliderRating = 800.0
    @State private var notSure = true
    @State private var opening = ""
    @State private var midgame = ""
    @State private var endgame = ""
    @State private var hero = ""
    @State private var rivals = ""
    @State private var source = ""

    // Computing animation.
    @State private var computeProgress = 0.0
    @State private var computedScore = 0
    /// The number on the score reveal while it counts up (see `revealScore`).
    @State private var shownScore = 0

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            switch step {
            case .landing:
                LandingScreen(
                    onGetStarted: { getStarted() },
                    onSignedIn: {
                        // Existing account — no quiz, no onboarding paywall.
                        quizDone = true
                        onDone()
                    }
                )
            case .goal:
                quiz(title: "Do you want to get better at chess?", selection: $goal, options: [
                    ("flame.fill", "Yes — that's why I'm here", "improve"),
                    ("gamecontroller.fill", "I just want to play", "play"),
                ]) { advance(to: .experience) }
            case .experience:
                quiz(title: "How long have you been playing?", selection: $experience, options: [
                    ("leaf.fill", "I'm new to chess", "new"),
                    ("clock.fill", "A year or two", "some"),
                    ("crown.fill", "Many years", "years"),
                ], back: playFirst ? .landing : nil) { advance(to: .rating) }
            case .rating:
                ratingPage
            case .opening:
                openingPage
            case .midgame:
                quiz(title: "How does your middlegame feel?", selection: $midgame, options: [
                    ("exclamationmark.triangle.fill", "I keep losing pieces", "loses"),
                    ("arrow.left.arrow.right", "I trade evenly, then drift", "trades"),
                    ("target", "I make plans and attack", "plans"),
                ]) { advance(to: .endgame) }
            case .endgame:
                quiz(title: "And endgames?", selection: $endgame, options: [
                    ("questionmark.circle", "What's an endgame?", "what"),
                    ("checkmark.circle", "I can mate with a queen", "basic"),
                    ("trophy.fill", "I convert winning positions", "converts"),
                ]) { advance(to: .hero) }
            case .hero:
                quiz(title: "Which player do you vibe with?",
                     subtitle: "We'll shape your coach's advice around your style.",
                     selection: $hero, options: [
                    ("globe", "Magnus — universal, plays everything", "magnus"),
                    ("bolt.fill", "Tal — attack, always attack", "tal"),
                    ("scalemass", "Capablanca — clean and simple", "capablanca"),
                    ("person.fill", "My own style", "own"),
                ]) { advance(to: .rivals) }
            case .rivals:
                quiz(title: "Who do you want to beat?", selection: $rivals, options: [
                    ("person.2.fill", "My friends", "friends"),
                    ("network", "Everyone online", "online"),
                    ("figure.mind.and.body", "Myself — I just want to improve", "self"),
                ]) { advance(to: .source) }
            case .source:
                quiz(title: "How did you hear about us?", selection: $source, options: [
                    ("brand-appstore", "App Store search", "app_store"),
                    ("person.2.fill", "A friend", "friend"),
                    ("brand-tiktok", "TikTok", "tiktok"),
                    ("brand-instagram", "Instagram", "instagram"),
                    ("brand-youtube", "YouTube", "youtube"),
                    ("brand-google", "Google", "google"),
                    ("brand-reddit", "Reddit", "reddit"),
                    ("ellipsis.circle", "Something else", "other"),
                ], back: playFirst ? .rating : nil) { startComputing() }
            case .computing:
                computingPage
            case .score:
                scorePage
            case .promise:
                promisePage
            case .firstGame:
                firstGamePage
            case .review:
                reviewPage
            case .signup:
                SignupPage(
                    firstGame: firstGame,
                    onSignedIn: {
                        if container.sync.displayName == nil {
                            withAnimation { step = .name }
                        } else {
                            afterName()
                        }
                    },
                    // Existing account — straight into the app, no paywall.
                    onExistingSignIn: onDone
                )
                .onAppear { container.sync.track("signup_viewed") }
            case .name:
                NameScreen(source: "onboarding", onDone: afterName)
            case .paywall:
                AppPaywall(source: "onboarding", onClose: onDone, closeDelay: .seconds(6),
                           headline: firstGame != nil ? "Get this after every game" : "Upgrade your coach")
            }
        }
        .fullScreenCover(isPresented: $showFirstGame, onDismiss: firstGameClosed) {
            NavigationStack {
                GameScreen(config: firstGameConfig, firstGame: true)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Skip") {
                                container.sync.track("first_game_skipped")
                                showFirstGame = false
                            }
                        }
                    }
            }
            .environment(container)
            .environment(container.learnProgress)
            .preferredColorScheme(.light)   // one look from quiz to upgrade sheet
        }
        .preferredColorScheme(.light)   // Cal AI tone: quiz is always light
        .onAppear {
            // UI tests: always run the full quiz, even on a reused simulator.
            if ProcessInfo.processInfo.arguments.contains("--reset-welcome") {
                quizDone = false
            }
            if quizDone { step = .signup }
            #if DEBUG
            // Screenshots: jump to a quiz step, e.g. --onboarding-step=source
            if let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--onboarding-step=") }),
               let target = Step.allCases.first(where: { "--onboarding-step=\($0)" == arg }) {
                step = target
            }
            #endif
        }
    }

    /// Sign-up is required; after it (and the name), show the soft paywall
    /// unless they already have a subscription.
    private func afterName() {
        if container.entitlements.isPremium {
            onDone()
        } else if firstGame != nil, step != .review {
            // The coach runs by itself when the review opens; it is this
            // account's free first review.
            container.sync.track("quiz_step", ["step": "review"])
            withAnimation { step = .review }
        } else {
            withAnimation { step = .paywall }
        }
    }

    // MARK: - Play first

    /// Get Started: read the flag once it has loaded (RootView fetches it at
    /// launch; a fast tap on a fresh install can beat the fetch).
    private func getStarted() {
        Task { @MainActor in
            for _ in 0..<20 where container.sync.flags.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let args = ProcessInfo.processInfo.arguments
            playFirst = args.contains("--play-first")
                || (container.sync.flag("play_first") && !args.contains("--reset-welcome"))
            advance(to: playFirst ? .experience : .goal)
        }
    }

    /// The onboarding game, once it is finished and long enough to review.
    private var firstGame: GameRecord? {
        guard !firstGameID.isEmpty else { return nil }
        return try? container.games.game(id: firstGameID)
    }

    /// An untimed game against the level the three answers suggest.
    private func makeFirstGameConfig() -> GameConfig {
        let level = AdaptiveLevel.level(
            for: .classical, rating: container.ratings.rating(for: .classical), recentGames: [])
        return GameConfig(
            playerColor: .white,
            opponent: .engine(level: level.level),
            engineBlunderProbability: level.blunderProbability)
    }

    /// The pitch for the game: the board the coach will mark up, three
    /// short promises, one button.
    private var firstGamePage: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 8)
            // Gone while the game is up: two boards would answer to the
            // same accessibility labels.
            if showFirstGame {
                Color.clear.frame(height: 270)
            } else {
                firstGameHero
                    .frame(maxWidth: 270)
                    .layoutPriority(-1)
            }
            Text("Play one game.\nMeet your coach.")
                .font(.system(size: 32, weight: .bold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 26)
            VStack(alignment: .leading, spacing: 18) {
                featureRow("slider.horizontal.3", "Set to your level",
                           "Plays at your strength. No clock.")
                featureRow("scope", "Every mistake, on the board",
                           "Your move, and the better one.")
                featureRow("sparkles", "Your first coach review is free",
                           "Clear advice to use in your next game.")
            }
            .padding(.horizontal, 36)
            .padding(.top, 24)
            Spacer(minLength: 8)
            CapsuleCTA(label: "Play", enabled: true) {
                container.sync.track("first_game_opened")
                firstGameConfig = makeFirstGameConfig()
                firstGameStarted = .now
                showFirstGame = true
            }
            .accessibilityIdentifier("firstGamePlay")
            Button("Skip for now") {
                container.sync.track("first_game_skipped")
                firstGameClosed()
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 14)
        }
    }

    private static let coachEmerald = Color(red: 0.063, green: 0.725, blue: 0.506)

    /// A middlegame marked the way the coach marks it: red for the move
    /// played, green for the better one.
    private var firstGameHero: some View {
        let session = GameSession(config: GameConfig(
            startFEN: "r1bq1rk1/pppp1ppp/2n2n2/2b1p3/2B1P3/2NP1N2/PPP2PPP/R1BQ1RK1 w - - 0 1",
            opponent: .humanLocal))
        return BoardView(
            pieces: session.boardPieces,
            arrows: [BoardArrow(from: .f3, to: .g5, color: .red.opacity(0.85)),
                     BoardArrow(from: .c1, to: .e3, color: .green.opacity(0.85))],
            showsCoordinates: false,
            interactive: false
        )
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 22, y: 12)
        .accessibilityElement(children: .ignore)
        .accessibilityHidden(true)
    }

    private func featureRow(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon)
                .font(.title2.weight(.semibold))
                .foregroundStyle(Self.coachEmerald)
                .frame(width: 34)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The game cover closed (finished, skipped or aborted): on to sign-up.
    /// Only a finished game of 16+ plies gets the coach's review after it.
    private func firstGameClosed() {
        quizDone = true
        if let started = firstGameStarted,
           let game = try? container.games.recentGames(limit: 1).first,
           game.startedAt >= started.addingTimeInterval(-1),
           game.termination != "aborted",
           (GameReplay(pgn: game.pgn)?.plies.count ?? 0) >= 16 {
            firstGameID = game.id
        }
        container.sync.track("quiz_step", ["step": firstGameID.isEmpty ? "first_game_none" : "first_game_done"])
        withAnimation { step = .signup }
    }

    /// After sign-up: the coach's review of the onboarding game, then the
    /// upgrade sheet.
    @ViewBuilder
    private var reviewPage: some View {
        if let game = firstGame {
            FirstReviewScreen(game: game) { afterName() }
        } else {
            Color.clear.onAppear { afterName() }
        }
    }

    private func advance(to next: Step) {
        container.sync.track("quiz_step", ["step": String(describing: step)])
        withAnimation { step = next }
    }

    // MARK: - Quiz chrome

    private func quiz(
        title: String,
        subtitle: String? = nil,
        selection: Binding<String>,
        options: [(icon: String, label: String, value: String)],
        back: Step? = nil,
        onContinue: @escaping () -> Void
    ) -> some View {
        QuizScaffold(
            progress: Double(step.rawValue) / 10.0,
            title: title,
            subtitle: subtitle,
            canContinue: !selection.wrappedValue.isEmpty,
            onBack: {
                container.sync.track("quiz_back", ["from": String(describing: step)])
                withAnimation { step = back ?? Step(rawValue: step.rawValue - 1) ?? .landing }
            },
            onContinue: onContinue
        ) {
            VStack(spacing: 12) {
                ForEach(options, id: \.value) { option in
                    OptionCard(
                        icon: option.icon,
                        label: option.label,
                        selected: selection.wrappedValue == option.value
                    ) {
                        selection.wrappedValue = option.value
                    }
                }
            }
        }
    }

    /// First move, pictured: each choice shows the move on a mini board.
    /// Nothing is pre-selected.
    private var openingPage: some View {
        QuizScaffold(
            progress: Double(step.rawValue) / 10.0,
            title: "What's your go-to first move?",
            subtitle: "This helps calibrate your chess score.",
            canContinue: !opening.isEmpty,
            onBack: {
                container.sync.track("quiz_back", ["from": "opening"])
                withAnimation { step = .rating }
            },
            onContinue: { advance(to: .midgame) }
        ) {
            VStack(spacing: 12) {
                MoveOptionCard(title: "e4", subtitle: "King's pawn, two squares",
                               move: ("e2", "e4"), selected: opening == "e4") { opening = "e4" }
                MoveOptionCard(title: "d4", subtitle: "Queen's pawn, two squares",
                               move: ("d2", "d4"), selected: opening == "d4") { opening = "d4" }
                MoveOptionCard(title: "Nf3 / c4", subtitle: "Knight out first, or something spicy",
                               move: ("g1", "f3"), selected: opening == "hypermodern") { opening = "hypermodern" }
                MoveOptionCard(title: "No idea what those mean", subtitle: "Totally fine, we'll teach you",
                               move: nil, selected: opening == "none") { opening = "none" }
            }
        }
    }

    private var ratingPage: some View {
        QuizScaffold(
            progress: Double(step.rawValue) / 10.0,
            title: "Do you know your rating?",
            subtitle: "From chess.com, lichess, or a club.",
            canContinue: true,
            onBack: {
                container.sync.track("quiz_back", ["from": "rating"])
                withAnimation { step = .experience }
            },
            onContinue: { advance(to: playFirst ? .source : .opening) }
        ) {
            VStack(spacing: 20) {
                OptionCard(icon: "questionmark.circle", label: "I've never had a rating",
                           selected: notSure) { notSure = true }
                OptionCard(icon: "number.circle.fill", label: "Yes — let me set it",
                           selected: !notSure) { notSure = false }
                if !notSure {
                    Text("\(Int(sliderRating))")
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Slider(value: $sliderRating, in: 400...2200, step: 50)
                        .tint(.primary)
                }
            }
        }
    }

    // MARK: - Computing + score reveal

    private func startComputing() {
        container.sync.track("quiz_step", ["step": "source"])
        container.sync.track("acquisition_source", ["source": source])
        computedScore = Self.estimateScore(
            notSure: notSure, slider: Int(sliderRating), experience: experience,
            opening: opening, midgame: midgame, endgame: endgame
        )
        selfRating = computedScore
        // Play first: no score reveal; the game is next.
        withAnimation { step = playFirst ? .firstGame : .computing }
        container.sync.track("quiz_completed", [
            "goal": goal, "experience": experience,
            "rating_known": notSure ? "no" : "yes",
            "self_rating": notSure ? "" : String(Int(sliderRating)),
            "opening": opening, "midgame": midgame, "endgame": endgame,
            "hero": hero, "rivals": rivals, "source": source,
            "computed_score": String(computedScore),
        ])
        guard !playFirst else { return }
        Task { @MainActor in
            // ~5s so the % counter and checklist read as real work.
            for tick in 1...50 {
                try? await Task.sleep(for: .milliseconds(100))
                withAnimation { computeProgress = Double(tick) / 50 }
            }
            try? await Task.sleep(for: .milliseconds(500))
            withAnimation { step = .score }
        }
    }

    /// Rating estimate from the quiz signals (the slider wins when given).
    static func estimateScore(
        notSure: Bool, slider: Int, experience: String,
        opening: String, midgame: String, endgame: String
    ) -> Int {
        guard notSure else { return slider }
        var score = switch experience {
        case "some": 750
        case "years": 1000
        default: 450
        }
        let openingBonus = switch opening {
        case "e4", "d4": 80
        case "hypermodern": 140
        default: -60
        }
        let midgameBonus = switch midgame {
        case "trades": 40
        case "plans": 140
        default: -80
        }
        let endgameBonus = switch endgame {
        case "basic": 40
        case "converts": 140
        default: -80
        }
        score += openingBonus + midgameBonus + endgameBonus
        return min(2200, max(400, score))
    }

    private var computingPage: some View {
        VStack(spacing: 0) {
            Spacer()
            Text("\(Int(computeProgress * 100))%")
                .font(.system(size: 64, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text("Calculating your chess score")
                .font(.title2.bold())
                .padding(.top, 4)
            ProgressView(value: computeProgress)
                .tint(.primary)
                .padding(.horizontal, 40)
                .padding(.top, 22)
            VStack(alignment: .leading, spacing: 14) {
                computeRow("Openings", done: computeProgress > 0.25)
                computeRow("Middlegame", done: computeProgress > 0.5)
                computeRow("Endgame", done: computeProgress > 0.75)
                computeRow("Playing style", done: computeProgress >= 1)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
            .padding(.horizontal, 28)
            .padding(.top, 30)
            Spacer()
            Spacer()
        }
    }

    private func computeRow(_ label: String, done: Bool) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
            Spacer()
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? .primary : .tertiary)
        }
    }

    private var scorePage: some View {
        VStack(spacing: 0) {
            Spacer()
            Text("Your chess score")
                .font(.title2.bold())
            Text("\(shownScore)")
                .font(.system(size: 84, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(shownScore)))
                .padding(.top, 4)
                .task { await revealScore() }
            Text("We'll start Chess AI at your level — hard enough to learn from, easy enough to beat. It adapts every game.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
                .padding(.top, 14)
            Spacer()
            CapsuleCTA(label: "Continue", enabled: true) {
                withAnimation { step = .promise }
            }
        }
    }

    private var promisePage: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Our promise")
                .font(.system(size: 34, weight: .bold))
                .padding(.horizontal, 28)
                .padding(.top, 60)
            Text("Play 10 games with your AI coach and your score will be measurably higher.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 28)
                .padding(.top, 10)
            VStack(alignment: .leading, spacing: 16) {
                promiseRow("magnifyingglass", "Every mistake found and shown on the board")
                promiseRow("arrow.counterclockwise", "Replay your mistakes until you get them right")
                promiseRow("chart.line.uptrend.xyaxis", "Your score tracks every game")
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
            .padding(.horizontal, 28)
            .padding(.top, 28)
            Spacer()
            CapsuleCTA(label: "Let's go", enabled: true) {
                quizDone = true
                withAnimation { step = .signup }
            }
        }
    }

    /// Tease the reveal: climb slowly and stall ~200 below, then rush past
    /// the real score and settle back onto it.
    private func revealScore() async {
        let target = computedScore
        let stall = max(target - 200, 100)
        shownScore = max(stall - 500, 0)
        func run(to end: Int, steps: Int, ms: Int, easeOut: Bool) async {
            let start = shownScore
            for i in 1...steps {
                try? await Task.sleep(for: .milliseconds(ms))
                var t = Double(i) / Double(steps)
                if easeOut { t = 1 - (1 - t) * (1 - t) }
                withAnimation(.snappy(duration: 0.12)) {
                    shownScore = start + Int((Double(end - start) * t).rounded())
                }
            }
        }
        await run(to: stall, steps: 30, ms: 60, easeOut: true)           // slow climb
        try? await Task.sleep(for: .milliseconds(700))                    // "is that it?"
        await run(to: target + 40, steps: 10, ms: 35, easeOut: false)     // rush past
        try? await Task.sleep(for: .milliseconds(200))
        await run(to: target, steps: 6, ms: 60, easeOut: true)            // settle
    }

    private func promiseRow(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 26)
            Text(text)
                .font(.subheadline)
        }
    }


}

// MARK: - Cal AI-style building blocks

/// Back arrow + progress bar, left headline, content, pinned capsule CTA.
private struct QuizScaffold<Content: View>: View {
    let progress: Double
    let title: String
    var subtitle: String?
    let canContinue: Bool
    var onBack: (() -> Void)?
    let onContinue: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                if let onBack {
                    Button(action: onBack) {
                        Image(systemName: "arrow.left")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .background(Color(.secondarySystemBackground), in: Circle())
                    }
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
                ProgressView(value: progress)
                    .tint(.primary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)

            Text(title)
                .font(.system(size: 34, weight: .bold))
                .padding(.horizontal, 28)
                .padding(.top, 24)
            if let subtitle {
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 28)
                    .padding(.top, 6)
            }

            Spacer(minLength: 20)

            ScrollView {
                content
                    .padding(.horizontal, 24)
            }
            .scrollBounceBehavior(.basedOnSize)

            CapsuleCTA(label: "Continue", enabled: canContinue, action: onContinue)
        }
    }
}

/// White option card: icon in a soft circle, label, trailing radio;
/// selected = bold border + filled radio.
private struct OptionCard: View {
    let icon: String
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                if icon.hasPrefix("brand-") {
                    // Full-color logo from the asset catalog (Brands/).
                    Image(icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 36, height: 36)
                        .frame(width: 44, height: 44)
                } else {
                    Image(systemName: icon)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .background(Color(.secondarySystemBackground), in: Circle())
                }
                Text(label)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: selected ? "smallcircle.filled.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? .primary : .tertiary)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(.systemBackground))
                    .stroke(selected ? Color.primary : Color(.systemGray4),
                            lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
    }
}

/// Quiz card for a first move: name + plain-English line, mini board right.
private struct MoveOptionCard: View {
    let title: String
    let subtitle: String
    let move: (from: String, to: String)?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(move == nil ? .body.weight(.semibold) : .title3.weight(.bold))
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if let move {
                    MiniMoveBoard(from: move.from, to: move.to, square: 9)
                }
            }
            .foregroundStyle(.primary)
            .padding(.vertical, move == nil ? 18 : 12)
            .padding(.leading, 18)
            .padding(.trailing, 14)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(.systemBackground))
                    .stroke(selected ? Color.primary : Color(.systemGray4),
                            lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
    }
}

/// The pinned Cal AI CTA: full-width black capsule.
struct CapsuleCTA: View {
    let label: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.headline)
                .foregroundStyle(Color(.systemBackground))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 17)
                .background(enabled ? Color.primary : Color(.systemGray3), in: Capsule())
        }
        .disabled(!enabled)
        .buttonStyle(.plain)
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }
}

/// Account creation, Cal AI-style: left headline, black Apple pill,
/// outlined Google/email pills.
private struct SignupPage: View {
    @Environment(DependencyContainer.self) private var container
    /// Play first: the finished game that is waiting for the coach.
    var firstGame: GameRecord?
    private var coachReady: Bool { firstGame != nil }
    /// Sign-up is required to continue — called once a session exists.
    let onSignedIn: () -> Void
    /// "Already have an account? Sign In" — skips the onboarding paywall.
    let onExistingSignIn: () -> Void

    @State private var showEmailSheet = false
    @State private var showSignInSheet = false
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(coachReady ? "Your coach is ready" : "Save your progress")
                .font(.system(size: 34, weight: .bold))
                .padding(.horizontal, 28)
                .padding(.top, 70)
            Text(coachReady
                 ? "Create your free account to read your AI coach's review. The first one is free."
                 : "Every game, your score and coaching reports — synced automatically.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 28)
                .padding(.top, 8)

            if let firstGame {
                CoachTeaserCard(game: firstGame)
                    .padding(.horizontal, 24)
                    .padding(.top, 28)
            }

            Spacer()

            VStack(spacing: 12) {
                AppleSignInButton(sync: container.sync) { onSignedIn() }
                    .frame(height: 54)
                    .clipShape(Capsule())

                signupPill(label: "Sign up with Google", icon: "globe") {
                    container.sync.track("signup_method_tapped", ["method": "google"])
                    busy = true
                    Task { @MainActor in
                        await GoogleSignInHelper.signIn(sync: container.sync)
                        busy = false
                        if container.sync.isSignedIn { onSignedIn() }
                    }
                }

                signupPill(label: "Sign up with email", icon: "envelope") {
                    container.sync.track("signup_method_tapped", ["method": "email"])
                    showEmailSheet = true
                }

                HStack(spacing: 4) {
                    Text("Already have an account?")
                        .foregroundStyle(.secondary)
                    Button("Sign In") {
                        container.sync.track("signup_method_tapped", ["method": "existing"])
                        showSignInSheet = true
                    }
                    .fontWeight(.semibold)
                    .buttonStyle(.plain)
                }
                .font(.subheadline)
                .padding(.top, 8)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 34)
            .disabled(busy)
            .overlay {
                if busy { ProgressView() }
            }
        }
        .sheet(isPresented: $showEmailSheet) {
            AccountSheet(sync: container.sync)
                .onDisappear {
                    if container.sync.isSignedIn { onSignedIn() }
                }
        }
        .sheet(isPresented: $showSignInSheet) {
            AccountSheet(sync: container.sync)
                .onDisappear {
                    if container.sync.isSignedIn { onExistingSignIn() }
                }
        }
    }

    private func signupPill(label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                Text(label)
            }
            .font(.headline)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(
                Capsule().stroke(Color(.systemGray3), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
