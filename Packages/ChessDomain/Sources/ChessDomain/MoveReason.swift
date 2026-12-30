// ChessDomain — Chessmaster
// GPL-3.0-or-later

import Foundation

/// One short sentence on why the engine's move is good. Every sentence is a
/// fact checked on the board or in the engine's own line, never a guess.
/// Android: ChessDomain/MoveReason.kt says exactly the same things.
extension BoardSetup {
    /// - Parameters:
    ///   - line: the engine's line as UCI moves, starting with the move itself.
    ///   - mate, score: the engine's verdict for the side to move.
    public func reason(line: [String], mate: Int?, score: Int?) -> String? {
        guard let first = line.first.flatMap(Step.init), let man = men[first.from] else { return nil }
        let me = man.color, enemy = me.opposite
        let after = applying(first)
        if let mate, mate > 0 { return mate == 1 ? "Checkmate." : "Starts a forced checkmate." }

        let taken = captured(by: first)
        let end = settledBalance(line, for: me)
        if let taken {
            let prize = Self.a(taken.kind)
            if after.attackers(of: first.to, by: enemy).isEmpty { return "Takes \(prize) that isn't protected." }
            if line.count > 1 {
                let reply = Step(line[1])
                if reply?.to != first.to {
                    if end >= Self.value(taken.kind) { return "Takes \(prize), and \(Self.name(enemy)) can't safely take back." }
                } else {
                    if end > 0 {
                        return Self.value(taken.kind) > Self.value(man.kind)
                            ? "Wins material: \(prize) for \(Self.a(man.kind))." : "Comes out ahead in the trade."
                    }
                    if end == 0, taken.kind == man.kind { return "Trades \(Self.word(man.kind))s." }
                    if end == 0, Self.value(taken.kind) == Self.value(man.kind) { return "An even trade: \(Self.a(man.kind)) for \(prize)." }
                }
            }
        }
        if let promotion = first.promotion { return "Turns the pawn into \(Self.a(promotion))." }
        if isInCheck(me) { return "Gets the king out of check." }

        let checks = after.isInCheck(enemy)
        // Safe where it stands: nobody can take it, or only for something dearer.
        let hunters = after.attackers(of: first.to, by: enemy).compactMap { after.men[$0]?.kind }
        let placed = after.men[first.to]?.kind ?? man.kind
        let safe = hunters.isEmpty || (!after.attackers(of: first.to, by: me).isEmpty
            && hunters.allSatisfy { Self.value($0) >= Self.value(placed) })
        let targets = after.attacks(from: first.to).compactMap { square -> Piece.Kind? in
            guard let target = after.men[square], target.color == enemy else { return nil }
            if target.kind == .king { return .king }
            let loose = after.attackers(of: square, by: enemy).isEmpty && (target.kind != .pawn || placed == .king)
            if placed == .king { return loose ? target.kind : nil }
            return loose || Self.value(target.kind) > Self.value(placed) ? target.kind : nil
        }.sorted { Self.rank($0) > Self.rank($1) }
        if safe, targets.count > 1 {
            return targets[0] == targets[1]
                ? "Attacks two \(Self.word(targets[0]))s at once."
                : "Attacks the \(Self.word(targets[0])) and the \(Self.word(targets[1])) at once."
        }
        // A quiet move whose point is a capture two plies later.
        if taken == nil, end >= 2, line.count > 2, let next = Step(line[2]) {
            var later = after
            if let reply = Step(line[1]) { later = after.applying(reply) }
            if let prize = later.captured(by: next), prize.kind != .pawn, end >= Self.value(prize.kind) {
                return "\(checks ? "Gives check and aims" : "Aims") to win \(Self.a(prize.kind))."
            }
        }
        if checks { return "Puts the king in check." }

        if man.kind == .king, abs(first.to.rawValue - first.from.rawValue) == 2 {
            return "Gets the king to safety and brings out the rook."
        }
        let wasHunted = attackers(of: first.from, by: enemy).compactMap { men[$0]?.kind }
        if man.kind != .king, man.kind != .pawn, hunters.isEmpty, !wasHunted.isEmpty,
           attackers(of: first.from, by: me).isEmpty || wasHunted.contains(where: { Self.value($0) < Self.value(man.kind) }) {
            return "Moves the \(Self.word(man.kind)) out of danger."
        }
        let saved = men.filter { square, other in
            other.color == me && other.kind != .king && other.kind != .pawn && square != first.from
                && !attackers(of: square, by: enemy).isEmpty && attackers(of: square, by: me).isEmpty
                && !after.attackers(of: square, by: me).isEmpty
        }.map(\.value.kind).max { Self.rank($0) < Self.rank($1) }
        if let saved { return "Protects the \(Self.word(saved))." }
        if safe, let target = targets.first { return "Attacks the \(Self.word(target))." }

        let file = first.to.rawValue % 8, rank = first.to.rawValue / 8
        if man.kind == .pawn, isPassed(file: file, rank: rank, me) { return "Moves the passed pawn closer to promotion." }
        if man.kind == .rook, !men.contains(where: { $0.value.kind == .pawn && $0.key.rawValue % 8 == file }) {
            return "Puts the rook on an open file."
        }
        let home = me == .white ? 0 : 7
        if man.kind == .bishop || man.kind == .knight, first.from.rawValue / 8 == home, rank != home {
            return "Brings the \(Self.word(man.kind)) into the game."
        }
        if man.kind == .pawn, (2...5).contains(file), (3...4).contains(rank) { return "Takes space in the center." }
        guard let score else { return nil }
        return score >= 50 ? "Keeps the advantage." : score > -50 ? "Keeps the game balanced." : "The best way to hold on."
    }

    // MARK: - Moves

    struct Step {
        let from: Square, to: Square, promotion: Piece.Kind?

        init?(_ uci: String) {
            let c = Array(uci.utf8)
            guard c.count >= 4, let from = Step.square(c[0], c[1]), let to = Step.square(c[2], c[3]) else { return nil }
            self.from = from
            self.to = to
            promotion = c.count > 4 ? [113: .queen, 114: .rook, 98: .bishop, 110: .knight][c[4]] : nil
        }

        private static func square(_ file: UInt8, _ rank: UInt8) -> Square? {
            guard (97...104).contains(file), (49...56).contains(rank) else { return nil }
            return Square(rawValue: Int(rank - 49) * 8 + Int(file - 97))
        }
    }

    /// The square of the man a move takes, en passant included.
    private func takenSquare(_ step: Step) -> Square? {
        guard let man = men[step.from] else { return nil }
        if let other = men[step.to] { return other.color == man.color ? nil : step.to }
        guard man.kind == .pawn, step.from.rawValue % 8 != step.to.rawValue % 8 else { return nil }
        return Square(rawValue: step.from.rawValue / 8 * 8 + step.to.rawValue % 8)
    }

    func captured(by step: Step) -> Man? { takenSquare(step).flatMap { men[$0] } }

    func applying(_ step: Step) -> BoardSetup {
        var next = self
        next.sideToMove = sideToMove.opposite
        guard let man = men[step.from] else { return next }
        if let taken = takenSquare(step) { next[taken] = nil }
        next[step.from] = nil
        next[step.to] = step.promotion.map { Man($0, man.color) } ?? man
        let jump = step.to.rawValue - step.from.rawValue
        if man.kind == .king, abs(jump) == 2,
           let corner = Square(rawValue: jump > 0 ? step.from.rawValue + 3 : step.from.rawValue - 4),
           let beside = Square(rawValue: step.from.rawValue + jump / 2) {
            next[beside] = next[corner]
            next[corner] = nil
        }
        return next
    }

    /// Material won (pawns) by `color` once the captures at the start of the
    /// line are over: up to the opponent's first quiet reply, or the first
    /// quiet move after a capture.
    private func settledBalance(_ line: [String], for color: Piece.Color) -> Int {
        func balance(_ board: BoardSetup) -> Int {
            board.men.values.reduce(0) { $0 + (($1.color == color) ? 1 : -1) * Self.value($1.kind) }
        }
        var board = self, traded = false
        for (i, uci) in line.prefix(8).enumerated() {
            guard let step = Step(uci) else { break }
            let captures = board.captured(by: step) != nil || step.promotion != nil
            if !captures, traded || i > 2 { break }
            traded = traded || captures
            board = board.applying(step)
        }
        return balance(board) - balance(self)
    }

    // MARK: - Attacks

    /// Squares the man on `square` attacks (a pawn: its two diagonals).
    func attacks(from square: Square) -> [Square] {
        guard let man = men[square] else { return [] }
        let file = square.rawValue % 8, rank = square.rawValue / 8
        func at(_ df: Int, _ dr: Int) -> Square? {
            (0..<8).contains(file + df) && (0..<8).contains(rank + dr) ? Square(rawValue: (rank + dr) * 8 + file + df) : nil
        }
        let straight = [(1, 0), (-1, 0), (0, 1), (0, -1)], diagonal = [(1, 1), (1, -1), (-1, 1), (-1, -1)]
        func slide(_ ways: [(Int, Int)]) -> [Square] {
            var seen: [Square] = []
            for (df, dr) in ways {
                for step in 1...7 {
                    guard let next = at(df * step, dr * step) else { break }
                    seen.append(next)
                    if men[next] != nil { break }
                }
            }
            return seen
        }
        switch man.kind {
        case .pawn: return [-1, 1].compactMap { at($0, man.color == .white ? 1 : -1) }
        case .knight:
            return [(1, 2), (2, 1), (-1, 2), (-2, 1), (1, -2), (2, -1), (-1, -2), (-2, -1)].compactMap { at($0.0, $0.1) }
        case .king: return (straight + diagonal).compactMap { at($0.0, $0.1) }
        case .rook: return slide(straight)
        case .bishop: return slide(diagonal)
        case .queen: return slide(straight + diagonal)
        }
    }

    func attackers(of square: Square, by color: Piece.Color) -> [Square] {
        men.filter { $0.value.color == color && attacks(from: $0.key).contains(square) }.map(\.key)
    }

    private func isPassed(file: Int, rank: Int, _ color: Piece.Color) -> Bool {
        !men.contains {
            $0.value.kind == .pawn && $0.value.color != color && abs($0.key.rawValue % 8 - file) <= 1
                && (color == .white ? $0.key.rawValue / 8 > rank : $0.key.rawValue / 8 < rank)
        }
    }

    // MARK: - Words

    private static func value(_ kind: Piece.Kind) -> Int {
        switch kind {
        case .king: 0
        case .queen: 9
        case .rook: 5
        case .bishop, .knight: 3
        case .pawn: 1
        }
    }

    /// Which target to name first.
    private static func rank(_ kind: Piece.Kind) -> Int { kind == .king ? 10 : kind == .bishop ? 4 : value(kind) }

    private static func word(_ kind: Piece.Kind) -> String {
        switch kind {
        case .king: "king"
        case .queen: "queen"
        case .rook: "rook"
        case .bishop: "bishop"
        case .knight: "knight"
        case .pawn: "pawn"
        }
    }

    private static func a(_ kind: Piece.Kind) -> String { "a \(word(kind))" }
    private static func name(_ color: Piece.Color) -> String { color == .white ? "White" : "Black" }
}
