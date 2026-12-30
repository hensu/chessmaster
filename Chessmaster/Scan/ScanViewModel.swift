// Chessmaster — GPL-3.0-or-later
import SwiftUI
import BoardUI
import ChessDomain
import EngineKit
import SupabaseSync

/// Photo → position → best move. The backend only reads the picture; the
/// player confirms the board, and Stockfish on the phone picks the move.
@Observable @MainActor
final class ScanViewModel {
    struct Suggestion: Identifiable {
        let id: String   // UCI
        let san: String
        let detail: String
        let arrow: BoardArrow
        let isCastling: Bool
        /// Why the move is good, in one sentence.
        let reason: String?
        /// What the engine expects the opponent to play next.
        let reply: String?
        let replyArrow: BoardArrow?
    }

    private(set) var photo: UIImage?
    private(set) var reading = false
    private(set) var thinking = false
    private(set) var setup: BoardSetup?
    private(set) var orientation: Piece.Color = .white
    var selected: Square?
    private(set) var suggestions: [Suggestion] = []
    /// Every best move solid; the reply dotted, only to the first one so the
    /// board stays readable. Our move is drawn on top.
    var arrows: [BoardArrow] {
        [suggestions.first?.replyArrow].compactMap { $0 } + suggestions.map(\.arrow)
    }
    private(set) var evaluation: String?
    private(set) var message: String?
    /// Platinum's scans for the month are used up, and Diamond has more.
    private(set) var limitReached = false
    /// Scans left this month.
    private(set) var remaining: Int?
    /// The photographed board lies a quarter turn wrong; false once the player turns ours.
    private(set) var colorsOff = false

    private var container: DependencyContainer?
    private var source = ""
    /// The player's thumbs on this result.
    private(set) var liked: Bool?
    /// What the player corrected on this board: piece, to_move, photo_side, turn.
    private var changes: Set<String> = []
    private var readSeconds: Double?
    private var speed: String?
    /// The last board the player confirmed. Another photo within a few minutes
    /// is taken to be the same game.
    private var confirmed: (board: String, at: Date)?
    /// "To move" and "Photo taken from" as the player last left them; the next
    /// photo within a few minutes starts with the same ones.
    private var settings: (sideToMove: Piece.Color, orientation: Piece.Color, at: Date)?
    private static let sameGame: TimeInterval = 5 * 60
    private var searchTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?

    func attach(_ container: DependencyContainer) { self.container = container }

    /// Every scan event carries the plan and where the picture came from.
    func track(_ step: String, _ props: [String: String] = [:]) {
        guard let container else { return }
        var props = props
        props["plan"] = container.entitlements.plan.rawValue
        if props["source"] == nil { props["source"] = source }
        container.sync.track("board_scan_\(step)", props)
    }

    func rate(_ up: Bool) {
        guard liked == nil else { return }
        liked = up
        track("rated", ["rating": up ? "up" : "down"].merging(outcome) { a, _ in a })
    }

    /// What this scan was like, for the result and its rating.
    private var outcome: [String: String] {
        var props = ["edited": changes.isEmpty ? "false" : "true",
                     "changes": changes.isEmpty ? "none" : changes.sorted().joined(separator: ",")]
        props["seconds"] = readSeconds.map(Self.seconds)
        props["speed"] = speed
        return props
    }

    private static func seconds(_ value: Double) -> String { String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value) }

    func stop() {
        readTask?.cancel()
        searchTask?.cancel()
        reading = false
        thinking = false
    }

    /// Throws this scan away, also while the photo is still being read. "To
    /// move" and "Photo taken from" stay as they were for the next one.
    func discard() {
        track("discarded")
        stop()
        clearResult()
        photo = nil
        setup = nil
        selected = nil
        colorsOff = false
        limitReached = false
    }

    // MARK: - Reading the photo

    func read(_ image: UIImage?, source: String) {
        guard let container else { return }
        stop()
        clearResult()
        guard let small = image.map(Self.downscaled), let jpeg = small.jpegData(compressionQuality: 0.85) else {
            message = "That picture couldn't be opened. Try another one."
            return
        }
        photo = small
        setup = nil
        limitReached = false
        selected = nil
        changes = []
        readSeconds = nil
        speed = nil
        reading = true
        self.source = source
        let previous = confirmed.flatMap { Date.now.timeIntervalSince($0.at) < Self.sameGame ? $0.board : nil }
        if let at = settings?.at, Date.now.timeIntervalSince(at) >= Self.sameGame { settings = nil }
        let viewedFrom = settings.map { $0.orientation == .black ? "black" : "white" }
        track("started", ["same_game": previous == nil ? "false" : "true"])
        let start = ContinuousClock.now
        func elapsed() -> Double { (ContinuousClock.now - start) / .seconds(1) }
        readTask = Task { [weak self] in
            do {
                let scan = if let preview = Self.preview(viewedFrom: viewedFrom) { preview } else {
                    try await container.sync.scanBoard(jpeg: jpeg, previous: previous, viewedFrom: viewedFrom)
                }
                guard !Task.isCancelled else { return }
                self?.readSeconds = elapsed()
                self?.speed = scan.speed
                self?.load(scan)
                self?.track("read", ["seconds": Self.seconds(elapsed()), "speed": scan.speed ?? "normal"])
            } catch {
                guard !Task.isCancelled, let self else { return }
                let reason = error as? BoardScanError ?? .unavailable
                track("failed", ["reason": reason.rawValue, "seconds": Self.seconds(elapsed())])
                limitReached = reason == .limitReached && container.entitlements.plan != .diamond
                message = switch reason {
                case .boardNotFound: "No full chess board found in that picture. Get all 64 squares in view and try again."
                case .notEntitled: "We couldn't confirm your plan yet. Please try again in a minute."
                case .limitReached: container.entitlements.plan == .diamond
                    ? "You've used all 300 Diamond scans for this month. They reset on the 1st."
                    : "You've used all 100 Platinum scans for this month. They reset on the 1st. Diamond has 300."
                case .unavailable: "The photo couldn't be read right now. Check your connection and try again."
                }
            }
            self?.reading = false
        }
    }

    func load(_ scan: BoardScan) {
        remaining = scan.remaining
        colorsOff = scan.colorsOff == true
        orientation = scan.viewedFrom == "black" ? .black : .white
        // As on the last photo; else, unless the picture says otherwise, it's
        // the turn of whoever is asking.
        let side: Piece.Color = settings?.sideToMove ?? scan.sideToMove.map { $0 == "black" ? .black : .white } ?? orientation
        guard var board = BoardSetup(placement: scan.placement, sideToMove: side) else {
            message = "The photo couldn't be read right now. Please try again."
            return
        }
        // A king in check settles whose turn it is.
        if board.problem == .opponentInCheck {
            board.sideToMove = side.opposite
            if board.problem != nil { board.sideToMove = side }
        }
        setup = board
    }

    #if DEBUG
    func previewPhoto(path: String) { photo = UIImage(contentsOfFile: path) }
    #endif

    /// --preview-scan=<FEN placement> also stands in for the backend.
    static func preview(viewedFrom: String? = nil) -> BoardScan? {
        #if DEBUG
        let key = "--preview-scan="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(key) }.map {
            BoardScan(placement: String($0.dropFirst(key.count)), sideToMove: nil, viewedFrom: viewedFrom ?? "white",
                      colorsOff: ProcessInfo.processInfo.arguments.contains("--preview-scan-colors-off"))
        }
        #else
        return nil
        #endif
    }

    // MARK: - Fixing the board

    func setSelected(to man: BoardSetup.Man?) {
        guard let selected else { return }
        edit("piece") { $0[selected] = man }
        self.selected = nil
    }

    var sideToMove: Piece.Color {
        get { setup?.sideToMove ?? .white }
        set { edit("to_move") { $0.sideToMove = newValue } }
    }

    /// The side at the bottom of the picture. Changing it keeps the picture
    /// as it is and renames the squares.
    var bottomSide: Piece.Color {
        get { orientation }
        set {
            guard newValue != orientation else { return }
            orientation = newValue
            selected = nil
            edit("photo_side") { $0.rotate() }
        }
    }

    /// For a picture taken from the side of the board.
    func turnBoard() {
        selected = nil
        colorsOff = false
        edit("turn") { $0.quarterTurn() }
    }

    private func edit(_ what: String, _ change: (inout BoardSetup) -> Void) {
        guard var board = setup else { return }
        change(&board)
        guard board != setup else { return }
        setup = board
        remember()
        if changes.insert(what).inserted { track("changed", ["change": what]) }
        clearResult()
    }

    private func remember() {
        guard let setup else { return }
        settings = (setup.sideToMove, orientation, .now)
    }

    private func clearResult() {
        searchTask?.cancel()
        thinking = false
        suggestions = []
        liked = nil
        evaluation = nil
        message = nil
    }

    private func kings(_ color: Piece.Color) -> Int {
        setup?.boardPieces.count { $0.kind == .king && $0.color == color } ?? 0
    }

    /// Says on the button itself why it can't be used yet.
    var findTitle: String {
        switch setup?.problem {
        case nil: "Find the best move"
        case .kingCount(let color) where kings(color) == 0: "Add the \(Self.name(color).lowercased()) king first"
        default: "Fix the board first"
        }
    }

    var problemText: String? {
        switch setup?.problem {
        case .kingCount(let color):
            kings(color) == 0
                ? "\(Self.name(color)) king is missing. Tap a square to fix it."
                : "\(Self.name(color)) has more than one king. Tap a square to fix it."
        case .pawnOnEdge: "Pawns can't stand on the first or last row. Tap a square to fix it."
        case .tooManyPieces(let color): "\(Self.name(color)) has too many pieces. Tap a square to fix it."
        case .opponentInCheck:
            "\(Self.name(sideToMove.opposite)) is in check, so it must be \(Self.name(sideToMove.opposite))'s turn."
        case nil: nil
        }
    }

    // MARK: - Best move

    func findBestMove() {
        guard let setup, setup.problem == nil, !thinking else { return }
        clearResult()
        selected = nil
        let fen = setup.fen
        confirmed = (fen.split(separator: " ").prefix(2).joined(separator: " "), .now)
        remember()
        guard let position = Position(fen: fen) else { return }
        let board = Board(position: position)
        let canMove = position.pieces.contains {
            $0.color == setup.sideToMove && !board.legalMoves(forPieceAt: $0.square).isEmpty
        }
        guard canMove else {
            message = setup.isInCheck(setup.sideToMove)
                ? "Checkmate. \(Self.name(setup.sideToMove.opposite)) has won."
                : "Stalemate. The game is a draw."
            return
        }
        thinking = true
        searchTask = Task { [weak self] in
            let best = await Self.search(fen: fen)
            guard !Task.isCancelled, let self else { return }
            thinking = false
            suggestions = best.compactMap { Self.suggestion($0, setup: setup) }
            guard let first = best.first, !suggestions.isEmpty else {
                message = "The engine couldn't finish. Please try again."
                return
            }
            evaluation = Self.evaluation(first, side: setup.sideToMove)
            track("solved", ["count": String(suggestions.count)].merging(outcome) { a, _ in a })
        }
    }

    private static func search(fen: String) async -> [CandidateMove] {
        guard let big = StockfishNets.big, let small = StockfishNets.small else { return [] }
        let engine = UCIEngine.shared
        do {
            try await engine.startIfNeeded(evalFileBig: big, evalFileSmall: small)
            // Full strength, whatever level the last game was played at.
            return try await engine.searchCandidates(
                fen: fen, movetimeMs: 2500, count: 4, options: StrengthLevel.level(10).uciOptions
            ).equallyStrong()
        } catch {
            return []
        }
    }

    private static func suggestion(_ candidate: CandidateMove, setup: BoardSetup) -> Suggestion? {
        guard let move = OpponentMove(uci: candidate.moveUCI) else { return nil }
        let session = GameSession(config: GameConfig(startFEN: setup.fen, opponent: .humanLocal))
        session.start()
        guard let piece = session.piece(at: move.from) else { return nil }
        if session.attemptUserMove(from: move.from, to: move.to) == .needsPromotion {
            session.completePromotion(to: move.promotion ?? .queen)
        }
        guard let played = session.moveHistory.last else { return nil }
        let castling = played.san.hasPrefix("O-O")
        var detail = "\(name(piece.kind)) from \(move.from.notation) to \(move.to.notation)"
        if let promotion = move.promotion { detail += ", becomes a \(name(promotion).lowercased())" }
        if castling { detail = played.san.hasPrefix("O-O-O") ? "Castle queenside" : "Castle kingside" }
        var reply: String?, replyArrow: BoardArrow?
        if candidate.line.count > 1, let next = OpponentMove(uci: candidate.line[1]) {
            if session.attemptUserMove(from: next.from, to: next.to) == .needsPromotion {
                session.completePromotion(to: next.promotion ?? .queen)
            }
            if session.moveHistory.count == 2, let answer = session.moveHistory.last {
                reply = "\(name(setup.sideToMove.opposite)) likely plays \(answer.san)"
                replyArrow = BoardArrow(from: next.from, to: next.to, color: .orange, dotted: true)
            }
        }
        return Suggestion(id: candidate.moveUCI, san: played.san, detail: detail,
                          arrow: BoardArrow(from: move.from, to: move.to, color: .green),
                          isCastling: castling,
                          reason: setup.reason(line: candidate.line, mate: candidate.scoreMate, score: candidate.scoreCp),
                          reply: reply, replyArrow: replyArrow)
    }

    private static func evaluation(_ best: CandidateMove, side: Piece.Color) -> String {
        if let mate = best.scoreMate {
            return "\(name(mate > 0 ? side : side.opposite)) mates in \(abs(mate))"
        }
        let score = best.scoreCp ?? 0
        guard abs(score) >= 50 else { return "The position is about equal" }
        let words = abs(score) >= 300 ? "is winning" : abs(score) >= 150 ? "is clearly better" : "is slightly better"
        return "\(name(score > 0 ? side : side.opposite)) \(words)"
    }

    static func name(_ color: Piece.Color) -> String { color == .white ? "White" : "Black" }

    static func name(_ kind: Piece.Kind) -> String {
        switch kind {
        case .king: "King"
        case .queen: "Queen"
        case .rook: "Rook"
        case .bishop: "Bishop"
        case .knight: "Knight"
        case .pawn: "Pawn"
        }
    }

    /// Upright and at most 1600 px on the long side: enough to tell the
    /// pieces apart, small enough to send quickly.
    private static func downscaled(_ image: UIImage) -> UIImage {
        let scale = min(1, 1600 / max(image.size.width * image.scale, image.size.height * image.scale))
        let size = CGSize(width: image.size.width * image.scale * scale,
                          height: image.size.height * image.scale * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
