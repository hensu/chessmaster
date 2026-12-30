// ChessDomain — Chessmaster
// GPL-3.0-or-later

import Testing
@testable import ChessDomain

@Suite struct BoardSetupTests {
    private func setup(_ placement: String, _ side: Piece.Color = .white) -> BoardSetup {
        BoardSetup(placement: placement, sideToMove: side)!
    }

    @Test func roundTripsTheStartPosition() {
        let start = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR"
        #expect(setup(start).fen == start + " w KQkq - 0 1")
        #expect(setup(start).problem == nil)
        #expect(Position(fen: setup(start).fen) != nil)
    }

    @Test func rejectsMalformedPlacements() {
        for bad in ["", "8/8/8", "9/8/8/8/8/8/8/8", "7/8/8/8/8/8/8/8", "x7/8/8/8/8/8/8/8", "ppppppppp/8/8/8/8/8/8/8"] {
            #expect(BoardSetup(placement: bad, sideToMove: .white) == nil, "\(bad)")
        }
    }

    @Test func castlingOnlyFromHomeSquares() {
        #expect(setup("r3k3/8/8/8/8/8/8/4K2R", .black).fen.contains(" b Kq "))
        #expect(setup("4k3/8/8/8/8/8/8/3K3R").fen.contains(" w - "))
    }

    @Test func findsImpossiblePositions() {
        #expect(setup("8/8/8/8/8/8/8/4K3").problem == .kingCount(.black))
        #expect(setup("4k3/8/8/8/8/8/8/K3K3").problem == .kingCount(.white))
        #expect(setup("4k2P/8/8/8/8/8/8/4K3").problem == .pawnOnEdge)
        #expect(setup("4k3/8/p7/pppppppp/8/8/8/4K3").problem == .tooManyPieces(.black))
        // Kings side by side.
        #expect(setup("8/8/8/8/8/8/3k4/4K3").problem == .opponentInCheck)
    }

    @Test func seesChecksFromEveryPiece() {
        // White to move with Black's king attacked is impossible; blocked lines are fine.
        for placement in ["4k3/8/8/8/8/8/8/K3R3", "4k3/8/8/1B6/8/8/8/K7", "4k3/3P4/8/8/8/8/8/K7",
                          "4k3/8/3N4/8/8/8/8/K7", "4k3/8/8/7Q/8/8/8/K7"] {
            #expect(setup(placement).problem == .opponentInCheck, "\(placement)")
            #expect(setup(placement, .black).problem == nil, "\(placement)")
        }
        #expect(setup("4k3/4p3/8/8/8/8/8/K3R3").problem == nil)
        // Pawns attack forwards only.
        #expect(setup("3P4/4k3/8/8/8/8/8/K7").problem == .pawnOnEdge)
        #expect(setup("8/3P4/4k3/8/8/8/8/K7").problem == nil)
    }

    @Test func twoQuarterTurnsAreAHalfTurn() {
        var quarters = BoardSetup(placement: "6k1/5ppp/8/8/8/8/5PPP/R5K1", sideToMove: .white)!
        var half = quarters
        quarters.quarterTurn()
        #expect(quarters[.a8]?.kind == .rook)
        quarters.quarterTurn()
        half.rotate()
        #expect(quarters == half)
    }

    @Test func rotatingTwiceIsTheSameBoard() {
        var board = setup("q6k/8/8/8/8/8/1P6/K7")
        board.rotate()
        #expect(board[.h8] == .init(.king, .white))
        #expect(board[.h1] == .init(.queen, .black))
        board.rotate()
        #expect(board == setup("q6k/8/8/8/8/8/1P6/K7"))
    }
}
