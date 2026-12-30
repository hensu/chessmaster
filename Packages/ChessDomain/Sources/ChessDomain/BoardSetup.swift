// ChessDomain — Chessmaster
// GPL-3.0-or-later

import Foundation

/// A position put together by hand or read from a photo: pieces on squares
/// plus whose turn it is, with no history. It may be impossible while it is
/// being edited, so check `problem` before giving `fen` to the engine
/// (Stockfish does not survive illegal positions).
public struct BoardSetup: Equatable, Sendable {
    public struct Man: Hashable, Sendable {
        public let kind: Piece.Kind
        public let color: Piece.Color

        public init(_ kind: Piece.Kind, _ color: Piece.Color) {
            self.kind = kind
            self.color = color
        }
    }

    public enum Problem: Equatable, Sendable {
        case kingCount(Piece.Color)
        case pawnOnEdge
        case tooManyPieces(Piece.Color)
        /// The side that just moved is in check, so it can't have moved.
        case opponentInCheck
    }

    public private(set) var men: [Square: Man] = [:]
    public var sideToMove: Piece.Color

    /// - Parameter placement: the first field of a FEN.
    public init?(placement: String, sideToMove: Piece.Color) {
        self.sideToMove = sideToMove
        let rows = placement.split(separator: "/", omittingEmptySubsequences: false)
        guard rows.count == 8 else { return nil }
        for (row, text) in rows.enumerated() {
            var file = 0
            for character in text {
                if let empty = character.wholeNumberValue, (1...8).contains(empty) {
                    file += empty
                } else if let kind = Self.kinds[Character(character.lowercased())], file < 8 {
                    men[Self.square(file: file, rank: 7 - row)!] =
                        Man(kind, character.isUppercase ? .white : .black)
                    file += 1
                } else {
                    return nil
                }
            }
            guard file == 8 else { return nil }
        }
    }

    public subscript(square: Square) -> Man? {
        get { men[square] }
        set { men[square] = newValue }
    }

    public var boardPieces: [BoardPiece] {
        men.map { BoardPiece(id: $0.key.rawValue, kind: $0.value.kind, color: $0.value.color, square: $0.key) }
            .sorted { $0.id < $1.id }
    }

    /// The same picture read from the other side of the table (a1 ↔ h8).
    public mutating func rotate() {
        men = Dictionary(uniqueKeysWithValues: men.map { (Square(rawValue: 63 - $0.key.rawValue)!, $0.value) })
    }

    /// A quarter turn clockwise, for a picture taken from the side.
    public mutating func quarterTurn() {
        men = Dictionary(uniqueKeysWithValues: men.map {
            let (file, rank) = ($0.key.rawValue % 8, $0.key.rawValue / 8)
            return (Square(rawValue: (7 - file) * 8 + rank)!, $0.value)
        })
    }

    // MARK: - Legality

    public var problem: Problem? {
        for color in Piece.Color.allCases {
            let own = men.values.filter { $0.color == color }
            if own.count(where: { $0.kind == .king }) != 1 { return .kingCount(color) }
            if own.count > 16 || own.count(where: { $0.kind == .pawn }) > 8 { return .tooManyPieces(color) }
        }
        if men.contains(where: { $0.value.kind == .pawn && [0, 7].contains($0.key.rawValue / 8) }) {
            return .pawnOnEdge
        }
        return isInCheck(sideToMove.opposite) ? .opponentInCheck : nil
    }

    public func isInCheck(_ color: Piece.Color) -> Bool {
        guard let king = men.first(where: { $0.value == Man(.king, color) })?.key else { return false }
        let file = king.rawValue % 8, rank = king.rawValue / 8
        func enemy(_ df: Int, _ dr: Int, _ kinds: Set<Piece.Kind>) -> Bool {
            guard let square = Self.square(file: file + df, rank: rank + dr), let man = men[square] else { return false }
            return man.color != color && kinds.contains(man.kind)
        }
        let towardEnemy = color == .white ? 1 : -1
        if enemy(-1, towardEnemy, [.pawn]) || enemy(1, towardEnemy, [.pawn]) { return true }
        for (a, b) in [(1, 2), (2, 1), (-1, 2), (-2, 1), (1, -2), (2, -1), (-1, -2), (-2, -1)]
        where enemy(a, b, [.knight]) { return true }
        for df in -1...1 {
            for dr in -1...1 where (df, dr) != (0, 0) {
                if enemy(df, dr, [.king]) { return true }
                let sliders: Set<Piece.Kind> = df == 0 || dr == 0 ? [.rook, .queen] : [.bishop, .queen]
                for step in 1...7 {
                    guard let square = Self.square(file: file + df * step, rank: rank + dr * step) else { break }
                    if men[square] != nil {
                        if enemy(df * step, dr * step, sliders) { return true }
                        break
                    }
                }
            }
        }
        return false
    }

    // MARK: - FEN

    /// Full FEN. A photo can't show whether the king or a rook has moved, so
    /// castling is allowed whenever both are on their home squares.
    public var fen: String {
        let rows = (0..<8).reversed().map { rank in
            var row = "", empty = 0
            for file in 0..<8 {
                guard let man = men[Self.square(file: file, rank: rank)!] else { empty += 1; continue }
                if empty > 0 { row += "\(empty)"; empty = 0 }
                let letter = Self.letters[man.kind]!
                row += man.color == .white ? letter.uppercased() : letter
            }
            return empty > 0 ? row + "\(empty)" : row
        }
        var castling = ""
        if men[.e1] == Man(.king, .white) {
            if men[.h1] == Man(.rook, .white) { castling += "K" }
            if men[.a1] == Man(.rook, .white) { castling += "Q" }
        }
        if men[.e8] == Man(.king, .black) {
            if men[.h8] == Man(.rook, .black) { castling += "k" }
            if men[.a8] == Man(.rook, .black) { castling += "q" }
        }
        return "\(rows.joined(separator: "/")) \(sideToMove == .white ? "w" : "b") \(castling.isEmpty ? "-" : castling) - 0 1"
    }

    private static let letters: [Piece.Kind: String] =
        [.king: "k", .queen: "q", .rook: "r", .bishop: "b", .knight: "n", .pawn: "p"]
    private static let kinds: [Character: Piece.Kind] =
        ["k": .king, "q": .queen, "r": .rook, "b": .bishop, "n": .knight, "p": .pawn]

    private static func square(file: Int, rank: Int) -> Square? {
        (0..<8).contains(file) && (0..<8).contains(rank) ? Square(rawValue: rank * 8 + file) : nil
    }
}
