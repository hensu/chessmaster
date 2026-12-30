// SupabaseSync — Chessmaster
// GPL-3.0-or-later

import Foundation
import Supabase

/// What the backend read from a photo of a board.
public struct BoardScan: Decodable, Sendable {
    /// First field of a FEN.
    public let placement: String
    /// "white" / "black", or nil when the picture doesn't show whose turn it is.
    public let sideToMove: String?
    /// Which side is at the bottom of the picture.
    public let viewedFrom: String
    /// Scans left this month, when known.
    public let remaining: Int?
    /// "fast" (Diamond's first scans of the month) or "normal".
    public let speed: String?
    /// The board lies a quarter turn wrong: its square colors are the opposite of ours.
    public let colorsOff: Bool?

    enum CodingKeys: String, CodingKey {
        case placement, remaining, speed
        case sideToMove = "side_to_move"
        case viewedFrom = "viewed_from"
        case colorsOff = "colors_off"
    }

    public init(placement: String, sideToMove: String?, viewedFrom: String, remaining: Int? = nil, speed: String? = nil, colorsOff: Bool? = nil) {
        self.placement = placement
        self.sideToMove = sideToMove
        self.viewedFrom = viewedFrom
        self.remaining = remaining
        self.speed = speed
        self.colorsOff = colorsOff
    }
}

public enum BoardScanError: String, Error, Sendable {
    case boardNotFound, notEntitled, limitReached, unavailable
}

extension SyncService {
    /// Reads the position in a photo (paid; the server checks the plan again).
    /// `previous`: the board the player confirmed minutes ago, as
    /// "<FEN placement> w|b"; the server uses it to correct misread pieces.
    /// `viewedFrom`: the side the player said that photo was taken from.
    public func scanBoard(jpeg: Data, previous: String? = nil, viewedFrom: String? = nil) async throws -> BoardScan {
        if !isSignedIn { await signInAnonymously() }
        do {
            var body = ["image": jpeg.base64EncodedString()]
            body["previous"] = previous
            body["viewed_from"] = viewedFrom
            return try await invokeFunction("scan-board", body: body)
        } catch let FunctionsError.httpError(code, _) {
            switch code {
            case 422: throw BoardScanError.boardNotFound
            case 403: throw BoardScanError.notEntitled
            case 429: throw BoardScanError.limitReached
            default: throw BoardScanError.unavailable
            }
        } catch {
            throw BoardScanError.unavailable
        }
    }
}
