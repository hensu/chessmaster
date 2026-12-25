// Chessmaster — GPL-3.0-or-later
import SwiftUI
import BoardUI
import ChessDomain
import ClockKit
import AudioKitChess
import AnalysisKit
import EngineKit
import RatingKit
import PersistenceKit
import SupabaseSync

@Observable @MainActor
final class GameViewModel {
    private(set) var session: GameSession
    let clock: ChessClock?
    var orientation: Piece.Color
    var showResignConfirm = false
    var showGameOver = false
    /// Replay-training context: coach's advice pinned during play, and the
    /// original game's outcome for the then-vs-now comparison at the end.
    var trainingAdvice: String?
    var trainingOriginal: String?
    /// Retry-training board arrows (red = played, green = suggested).
    var trainingArrows: [BoardArrow] = []
    /// Onboarding's first game: a new player may study the board for a while,
    /// so the idle abort is off.
    var firstGame = false
    /// Aborts idle games: no first move from the player within 20 seconds.
    private var firstMoveAbortTask: Task<Void, Never>?
    var rematchRequested = false
    /// Set after a rated (engine) game ends.
    private(set) var ratingChange: (before: Glicko2Rating, after: Glicko2Rating)?
    /// Set once the finished game has been persisted (drives "Analyze").
    private(set) var savedGameRecord: GameRecord?
    /// Post-game insights: set once the automatic blunder-check finishes,
    /// with the record carrying its fresh analysisJSON.
    private(set) var postGameInsights: GameRecord?
    private(set) var preparingInsights = false

    private var container: DependencyContainer?
    private var eventTask: Task<Void, Never>?
    private var lowTimeTask: Task<Void, Never>?
    /// Warms the eval cache during play so post-game analysis opens fast.
    private var prefetcher: AnalysisPrefetcher?
    private let gameID = UUID().uuidString
    /// Live friend game: the server link (moves, clocks, endings).
    let friend: FriendGameLink?
    /// The ending came from the server (friend resigned / flagged / aborted),
    /// so there's nothing to report back.
    private var endedByServer = false
    private let startedAt = Date.now
    /// How this game began, for analytics: fresh start, resumed save, or
    /// mistake-retry training.
    private let startSource: String

    private var audio: ChessAudioPlayer? { container?.audio }

    /// Pass `resume` to continue a previously saved in-progress game.
    init(config: GameConfig, resume: InProgressGameRecord? = nil, friend: FriendGameLink? = nil) {
        let session = GameSession(config: config)
        self.session = session
        self.friend = friend
        self.orientation = config.playerColor
        self.startSource = friend != nil ? "friend" : resume != nil ? "resume"
            : config.startFEN != nil ? "training" : "new"

        if let resume, !resume.movesUCI.isEmpty {
            session.replay(movesUCI: resume.movesUCI.split(separator: " ").map(String.init))
        }
        // Rejoining a friend game already under way.
        if let friend, !friend.state.moves.isEmpty {
            session.replay(movesUCI: friend.state.moves)
        }

        if let tc = config.timeControl {
            var restored: [ClockSide: Duration] = [:]
            if let ms = resume?.whiteRemainingMs { restored[.white] = .milliseconds(ms) }
            if let ms = resume?.blackRemainingMs { restored[.black] = .milliseconds(ms) }
            let clock = ChessClock(initial: tc.initial, increment: tc.increment, restoredRemaining: restored)
            self.clock = clock
            session.clockSnapshot = { [weak clock] color in
                clock?.remaining(color.clockSide)
            }
            clock.onFlag = { [weak session, weak friend] side in
                if let friend {
                    // The server's clock decides; its verdict ends the game.
                    Task { await friend.claimTimeout() }
                } else {
                    session?.flag(side == .white ? .white : .black)
                }
            }
        } else {
            self.clock = nil
        }

        if case .engine(let level) = config.opponent {
            session.opponentProvider = EngineOpponent(
                level: level,
                blunderProbability: config.engineBlunderProbability
            )
        }
        if let friend {
            session.opponentProvider = FriendOpponent(link: friend)
        }
    }

    var isFriendGame: Bool { friend != nil }

    /// Fresh server state for a friend game: adopt its clocks, and end the
    /// game here if it ended there (resignation, timeout, abort).
    private func applyFriendState(_ state: FriendGameState) {
        guard session.status.isPlaying else { return }
        if state.isOver, let result = state.domainResult {
            endedByServer = true
            switch result {
            case .win(let winner, .resignation): session.resign(winner.opposite)
            case .win(let winner, .timeout): session.flag(winner.opposite)
            case .aborted: session.abort()
            default: break   // mate/draws: the board reaches them itself
            }
            if session.status.isPlaying { endedByServer = false }
            return
        }
        guard let clock, state.moves.count == session.moveHistory.count else { return }
        if state.moves.count >= 2, clock.running == nil {
            clock.start(session.sideToMove.clockSide)
        }
        clock.sync(
            white: .milliseconds(state.whiteMs),
            black: .milliseconds(state.blackMs),
            runningElapsed: .milliseconds(state.turnElapsedMs))
    }

    /// Reports a local ending (resign, mate, draw, abort) to the server.
    private func reportFriendEnd(_ result: GameResult) {
        guard let friend, !endedByServer else { return }
        let termination: String
        switch result {
        case .aborted: termination = "aborted"
        case .win(_, .timeout): return   // claimed via the clock
        default: termination = result.terminationString ?? "agreement"
        }
        Task { await friend.end(termination: termination) }
    }

    func attach(container: DependencyContainer) {
        self.container = container
    }

    func start() {
        guard session.status == .idle else { return }
        eventTask = Task { [weak self] in
            guard let events = self?.session.events else { return }
            for await event in events {
                guard let self else { return }
                self.handle(event)
            }
        }
        if let friend {
            friend.onState = { [weak self] state in self?.applyFriendState(state) }
            friend.start()
        }
        session.start()

        // Lichess-style abort: a game nobody starts playing shouldn't count.
        // Training replays are exempt (thinking there is the whole point),
        // and friend games have an Abort button instead.
        if !isTraining && !isFriendGame && !firstGame {
            firstMoveAbortTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard let self, self.session.status.isPlaying else { return }
                let userMoved = self.session.moveHistory.contains {
                    self.session.isUserControlled($0.mover)
                }
                if !userMoved { self.session.abort() }
            }
        }
    }

    private func handle(_ event: GameEvent) {
        switch event {
        case .gameStarted:
            audio?.play(.gameStart)
            // Friend games: each side's first move is free (server rule);
            // the clock starts once both have moved.
            if !isFriendGame || session.moveHistory.count >= 2 {
                clock?.start(session.sideToMove.clockSide)
            }
            if let friend { applyFriendState(friend.state) }
            startLowTimeWatcher()
            container?.sync.track("game_start", analyticsGameProps)
            if isFriendGame { container?.sync.track("friend_game_started", analyticsGameProps) }
            startPrefetch()
        case .movePlayed(let move):
            clock?.press(move.mover.clockSide)
            if let friend {
                if session.moveHistory.count == 2 { clock?.start(session.sideToMove.clockSide) }
                if session.isUserControlled(move.mover) {
                    Task { await friend.send(ply: move.ply, uci: move.uci) }
                } else {
                    applyFriendState(friend.state)
                }
            }
            audio?.play(soundEffect(for: move))
            if move.isCapture || move.givesCheck {
                UIImpactFeedbackGenerator(style: move.givesCheck ? .heavy : .medium)
                    .impactOccurred()
            }
            saveInProgressSnapshot()
            if session.isUserControlled(move.mover) {
                firstMoveAbortTask?.cancel()
            }
            // Warm the position we just reached, then hand the engine back to
            // whoever moves next (the opponent gets priority).
            prefetcher?.enqueue(fen: session.currentFEN)
            updatePrefetchTurn()
        case .gameEnded(let result):
            prefetcher?.stop()
            clock?.stop()
            lowTimeTask?.cancel()
            firstMoveAbortTask?.cancel()
            audio?.play(.gameEnd)
            if isFriendGame {
                reportFriendEnd(result)
                friend?.stop()
            } else {
                try? container?.inProgress.clear()
            }
            if result != .aborted {
                applyRating(for: result)
                saveFinishedGame(result: result)
                // Auto mode adapts the per-time-control level after each rated
                // engine game: a completed win/loss streak nudges it ±1.
                if ratingChange != nil, case .engine = session.config.opponent,
                   (UserDefaults.standard.string(forKey: "play.levelMode") ?? "auto") == "auto" {
                    let cat = session.config.timeControl?.category ?? .classical
                    let outcome = normalizedResult(result)
                    let didWin: Bool? = outcome == "win" ? true : outcome == "loss" ? false : nil
                    AdaptiveLevel.recordResult(
                        for: cat, didWin: didWin,
                        seedRating: container?.ratings.rating(for: cat) ?? Glicko2Rating())
                }
                var props = analyticsGameProps
                props["result"] = normalizedResult(result)
                props["termination"] = result.terminationString
                props["rated"] = ratingChange != nil ? "true" : "false"
                props["moves"] = String(session.moveHistory.count)
                props["duration_s"] = String(Int(Date.now.timeIntervalSince(startedAt)))
                container?.sync.track("game_finished", props)
                if isFriendGame { container?.sync.track("friend_game_finished", props) }
                if let games = try? container?.games.recentGames() {
                    StreakNotifier.refresh(games: games)
                    // Chess.com-style: ask for loud notifications at a high-intent
                    // moment — after a win, or by the 3rd game so players who keep
                    // losing are still asked once.
                    if case .engine = session.config.opponent,
                       !ProcessInfo.processInfo.arguments.contains("--uitest"),
                       normalizedResult(result) == "win" || games.count >= 3 {
                        // By the 3rd game a player who turned notifications
                        // off is asked once more (our own alert → Settings).
                        if games.count >= 3, let sync = container?.sync {
                            Task { await NotificationPermission.askOrNudge(source: "games", sync: sync) }
                        } else {
                            Task { await NotificationPermission.requestFullIfNeeded() }
                        }
                    }
                    if normalizedResult(result) == "win", let container {
                        ReviewPrompt.maybeRequest(trigger: isFriendGame ? "friend_win" : "win", container: container)
                    }
                }
                if let container { ReengagementNotifier.refresh(container: container) }
                // Decisive games go straight to the analysis review; the
                // sheet only appears when no auto-analysis is coming.
                showGameOver = !preparingInsights
            }
        }
    }

    private func saveInProgressSnapshot() {
        // Friend games live on the server; a local snapshot would resume
        // them as a hot-seat game.
        guard session.status.isPlaying, !isFriendGame, let container else { return }
        try? container.inProgress.save(makeInProgressRecord(session: session, clock: clock))
    }

    private func saveFinishedGame(result: GameResult) {
        guard let container else { return }
        let config = session.config
        let record = GameRecord(
            id: gameID,
            startedAt: startedAt,
            endedAt: .now,
            opponentType: config.opponentTypeString,
            engineLevel: config.engineLevelValue,
            playerColor: config.playerColor == .black ? "black" : "white",
            tcInitialSeconds: config.timeControl.map { Int($0.initial.components.seconds) },
            tcIncrementSeconds: config.timeControl.map { Int($0.increment.components.seconds) },
            result: result.resultString,
            termination: result.terminationString,
            pgn: session.pgn,
            finalFEN: session.currentFEN,
            ratingCategory: ratingChange != nil ? (config.timeControl?.category ?? .classical).rawValue : nil,
            ratingBefore: ratingChange?.before.rating,
            ratingAfter: ratingChange?.after.rating
        )
        try? container.games.save(record)
        savedGameRecord = record
        if !isTraining { CoachHabit.gameFinished(record, container: container) }
        // History row references the game row — must come after the save.
        if ratingChange != nil {
            container.ratings.recordHistory(
                gameID: gameID,
                category: config.timeControl?.category ?? .classical
            )
        }
        // Signed-in users sync every finished game, free or premium.
        if container.sync.isSignedIn {
            Task { [weak container] in
                await container?.sync.pushPending()
            }
        }
        runPostGameAnalysis(record: record)
    }

    /// Spins up the background eval prefetcher for a fresh game and warms the
    /// starting position. Skipped for training games (never analyzed).
    private func startPrefetch() {
        guard !isTraining, let prefetcher = AnalysisPrefetcher() else { return }
        self.prefetcher = prefetcher
        prefetcher.reset()
        prefetcher.enqueue(fen: session.currentFEN)
        updatePrefetchTurn()
    }

    /// Prefetch only while the engine is otherwise idle: run during the user's
    /// thinking time, pause the moment it's the engine opponent's turn.
    private func updatePrefetchTurn() {
        guard let prefetcher else { return }
        if session.isUserControlled(session.sideToMove) {
            prefetcher.resume()
        } else {
            prefetcher.pause()
        }
    }

    /// Runs the on-device engine analysis automatically after every real game,
    /// so insights are ready to show without digging for them. Engine analysis
    /// is free for everyone; the AI report inside it is the paywall.
    private func runPostGameAnalysis(record: GameRecord) {
        // Engine analysis is free for everyone; the AI report inside is the
        // paywall. Skip only training games and games too short to analyze.
        guard !isTraining,
              session.moveHistory.count >= 4,
              let big = StockfishNets.big, let small = StockfishNets.small
        else { return }
        preparingInsights = true
        let pgn = record.pgn
        Task { @MainActor [weak self] in
            defer { self?.preparingInsights = false }
            let analyzer = GameAnalyzer(evalFileBig: big, evalFileSmall: small)
            guard let analysis = try? await analyzer.analyze(pgn: pgn, movetimeMs: 250),
                  let data = try? JSONEncoder().encode(analysis)
            else {
                self?.showGameOver = true   // analysis failed: fall back
                return
            }
            guard let self, let container = self.container else { return }
            try? container.games.updateAnalysis(
                id: record.id,
                analysisJSON: String(decoding: data, as: UTF8.self)
            )
            self.postGameInsights = try? container.games.game(id: record.id)
        }
    }

    /// Engine games are rated; the level's calibrated estimate stands in
    /// as the opponent's rating (lichess model, one period per game).
    private func applyRating(for result: GameResult) {
        // Training games (custom start position) are unrated.
        guard session.config.startFEN == nil else { return }
        guard case .engine(let level) = session.config.opponent,
              let ratings = container?.ratings else { return }
        let score: Double
        switch result {
        case .win(let color, _): score = session.isUserControlled(color) ? 1 : 0
        case .draw: score = 0.5
        case .aborted: return
        }
        let category = session.config.timeControl?.category ?? .classical
        ratingChange = ratings.applyGame(
            category: category,
            opponentRating: Double(StrengthLevel.level(level).ratingEstimate),
            score: score
        )
    }

    private func soundEffect(for move: PlayedMove) -> SoundEffect {
        if move.givesCheck { return .check }
        if move.isPromotion { return .promote }
        if move.isCastle { return .castle }
        if move.isCapture { return .capture }
        return .move
    }

    /// Plays a single warning tick when the user's clock first dips under 10s.
    private func startLowTimeWatcher() {
        guard let clock else { return }
        let userSide = session.config.playerColor.clockSide
        lowTimeTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.session.status.isPlaying else { return }
                if clock.remaining(userSide) < .seconds(10), clock.running == userSide {
                    self.audio?.play(.lowTime)
                    return
                }
            }
        }
    }

    var title: String {
        if let tc = session.config.timeControl {
            return isFriendGame ? "\(tc.label) vs \(friend?.opponentName ?? "Friend")"
                : "\(tc.label) \(tc.category.rawValue.capitalized)"
        }
        return "Casual"
    }

    func playerName(for color: Piece.Color) -> String {
        switch session.config.opponent {
        case .humanLocal:
            return color == .white ? "White" : "Black"
        case .engine(let level):
            return session.isUserControlled(color)
                ? "You"
                : "Level \(level) · \(StrengthLevel.level(level).displayName)"
        case .friend:
            return session.isUserControlled(color) ? "You" : (friend?.opponentName ?? "Friend")
        }
    }

    /// True when this is a retry-training game (custom start vs engine).
    var isTraining: Bool {
        session.config.startFEN != nil && session.config.opponent != .humanLocal
    }

    // MARK: - Material

    private static let pieceValues: [Piece.Kind: Int] = [
        .pawn: 1, .knight: 3, .bishop: 3, .rook: 5, .queen: 9,
    ]
    private static let initialCounts: [Piece.Kind: Int] = [
        .pawn: 8, .knight: 2, .bishop: 2, .rook: 2, .queen: 1,
    ]

    /// Opponent pieces this side has won so far, biggest first.
    func capturedPieces(by color: Piece.Color) -> [Piece.Kind] {
        var remaining: [Piece.Kind: Int] = [:]
        for piece in session.boardPieces where piece.color == color.opposite {
            remaining[piece.kind, default: 0] += 1
        }
        return Self.initialCounts
            .sorted { Self.pieceValues[$0.key] ?? 0 > Self.pieceValues[$1.key] ?? 0 }
            .flatMap { kind, initial in
                Array(repeating: kind, count: max(0, initial - remaining[kind, default: 0]))
            }
    }

    /// Point edge for this side from the pieces still on the board
    /// (positive = ahead; promotion-safe, unlike counting captures).
    func materialAdvantage(for color: Piece.Color) -> Int {
        session.boardPieces.reduce(0) { total, piece in
            let value = Self.pieceValues[piece.kind] ?? 0
            return total + (piece.color == color ? value : -value)
        }
    }

    /// Shared dimensions for game_start / game_finished.
    private var analyticsGameProps: [String: String] {
        let config = session.config
        return [
            "source": startSource,
            "time_class": config.timeControl?.category.rawValue ?? "untimed",
            "time_control": config.timeControl?.label ?? "untimed",
            "level": config.engineLevelValue.map(String.init) ?? "human",
            "level_mode": UserDefaults.standard.string(forKey: "play.levelMode") ?? "auto",
            "color": config.playerColor == .black ? "black" : "white",
            "rated": config.engineLevelValue != nil && config.startFEN == nil ? "true" : "false",
            "opponent": config.opponentTypeString,
            "training": isTraining ? "true" : "false",
        ]
    }

    /// "win"/"loss"/"draw" from the player's side for engine games;
    /// hot-seat games keep the absolute result.
    private func normalizedResult(_ result: GameResult) -> String {
        let raw = result.resultString
        guard session.config.opponent != .humanLocal else { return raw }
        switch raw {
        case "whiteWin": return session.config.playerColor == .white ? "win" : "loss"
        case "blackWin": return session.config.playerColor == .black ? "win" : "loss"
        default: return raw
        }
    }

    /// Training verdict from the game result: winning the retry (or holding
    /// a draw) counts as applying the lesson.
    var trainingPassed: Bool? {
        guard isTraining, case .finished(let result) = session.status else { return nil }
        switch result {
        case .win(let color, _): return session.isUserControlled(color)
        case .draw: return true
        case .aborted: return nil
        }
    }

    /// A human word with the result — praise for wins, a lift for losses.
    var encouragement: String {
        let headline = resultHeadline
        let pool: [String]
        if isFriendGame {
            pool = headline.contains("won")
                ? ["Bragging rights are yours. 🏆", "Great game — send a rematch invite!"]
                : headline.contains("lost")
                    ? ["Good fight. Review it and get your revenge.", "Close one — run it back!"]
                    : ["Evenly matched — a rematch decides it."]
        } else if headline.contains("won") || headline.contains("passed") {
            pool = [
                "Beautiful chess — you outplayed the AI. 👏",
                "Clean win. Your training is paying off.",
                "That's how it's done. Keep the momentum!",
            ]
        } else if headline.contains("lost") || headline.contains("Not this time") {
            pool = [
                "Good fight. One lesson from this game and it was worth it.",
                "Every loss is a lesson — see where it turned.",
                "Chess AI is relentless — you're getting closer every game.",
            ]
        } else {
            pool = [
                "Holding the AI to a draw is solid chess.",
                "A hard-earned half point — nice defending.",
            ]
        }
        return pool[abs(headline.hashValue % pool.count)]
    }

    var resultHeadline: String {
        guard case .finished(let result) = session.status else { return "" }
        if let passed = trainingPassed {
            return passed ? "Training passed! 🎉" : "Not this time"
        }
        switch result {
        case .win(let color, _):
            if session.config.opponent == .humanLocal {
                return color == .white ? "White wins" : "Black wins"
            }
            return session.isUserControlled(color) ? "You won!" : "You lost"
        case .draw: return "Draw"
        case .aborted: return "Game aborted"
        }
    }

    var resultDetail: String {
        guard case .finished(let result) = session.status else { return "" }
        switch result {
        case .win(_, .checkmate): return "by checkmate"
        case .win(_, .resignation): return "by resignation"
        case .win(_, .timeout): return "on time"
        case .draw(.stalemate): return "by stalemate"
        case .draw(.repetition): return "by threefold repetition"
        case .draw(.fiftyMoves): return "by the fifty-move rule"
        case .draw(.insufficientMaterial): return "by insufficient material"
        case .draw(.agreement): return "by agreement"
        case .aborted: return ""
        }
    }
}

extension Piece.Color {
    var clockSide: ClockSide { self == .white ? .white : .black }
}
