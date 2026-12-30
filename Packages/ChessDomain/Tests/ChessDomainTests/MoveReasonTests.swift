import Foundation
import Testing
@testable import ChessDomain

private func reason(_ placement: String, _ line: String, white: Bool = true, mate: Int? = nil, score: Int? = 0) -> String? {
    BoardSetup(placement: placement, sideToMove: white ? .white : .black)?
        .reason(line: line.split(separator: " ").map(String.init), mate: mate, score: score)
}

@Suite struct MoveReasonTests {
    @Test func saysWhyAMoveIsGood() {
        #expect(reason("6k1/5ppp/8/8/8/8/5PPP/R5K1", "a1a8", mate: 1) == "Checkmate.")
        #expect(reason("r5rk/5p1p/5R2/4B3/8/8/7P/7K", "f6a6 f7f6 e5f6", mate: 3) == "Starts a forced checkmate.")
        #expect(reason("6k1/8/8/3n4/8/8/8/3R2K1", "d1d5 g8f7") == "Takes a knight that isn't protected.")
        #expect(reason("6k1/8/4p3/3q4/8/8/8/3R2K1", "d1d5 e6d5") == "Wins material: a queen for a rook.")
        #expect(reason("3r2k1/8/8/8/8/8/8/3R1RK1", "d1d8 g8g7") == "Takes a rook that isn't protected.")
        #expect(reason("3r1rk1/8/8/8/8/8/8/3R1RK1", "d1d8 f8d8") == "Trades rooks.")
        #expect(reason("r5k1/8/8/3N4/8/8/8/6K1", "d5c7 a8a2") == "Attacks the rook.")
        #expect(reason("r3k3/8/8/3N4/8/8/8/6K1", "d5c7 e8d7 c7a8") == "Attacks the king and the rook at once.")
        #expect(reason("6k1/P7/8/8/8/8/8/6K1", "a7a8q g8g7") == "Turns the pawn into a queen.")
        #expect(reason("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR", "e2e4 e7e5") == "Takes space in the center.")
        #expect(reason("rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR", "f1c4 b8c6") == "Brings the bishop into the game.")
        #expect(reason("4k3/8/8/8/8/8/5PPP/4K2R", "e1g1 e8d7") == "Gets the king to safety and brings out the rook.")
        #expect(reason("4k3/8/8/3pP3/8/8/8/4K3", "e5d6 e8d7") == "Takes a pawn that isn't protected.") // en passant
        #expect(reason("6k1/8/8/8/8/8/8/6K1", "nonsense") == nil)
    }

    /// Writes what every puzzle's solution gets, to compare with Android and
    /// check against python-chess. REASONS_OUT=<file>.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["REASONS_OUT"] != nil))
    func writeAll() throws {
        struct File: Decodable { struct P: Decodable { let id: String, fen: String, moves: [String] }; let puzzles: [P] }
        let json = URL(fileURLWithPath: #filePath).appending(path: "../../../../../Chessmaster/Resources/Learn/puzzles.json").standardizedFileURL
        let out = try JSONDecoder().decode(File.self, from: Data(contentsOf: json)).puzzles.flatMap { puzzle -> [String] in
            let fields = puzzle.fen.split(separator: " ")
            var board = BoardSetup(placement: String(fields[0]), sideToMove: fields[1] == "w" ? .white : .black)!
            return puzzle.moves.indices.map { i in
                let text = board.reason(line: Array(puzzle.moves[i...]), mate: nil, score: 0) ?? "-"
                let row = "\(puzzle.id)|\(i)|\(board.fen)|\(puzzle.moves[i])|\(text)"
                board = board.applying(BoardSetup.Step(puzzle.moves[i])!)
                return row
            }
        }
        try out.joined(separator: "\n").write(toFile: ProcessInfo.processInfo.environment["REASONS_OUT"]!, atomically: true, encoding: .utf8)
    }
}
