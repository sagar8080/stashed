import AppKit

/// Copies a secret, such as the recovery key, so it doesn't linger: clipboard managers that
/// honour the nspasteboard.org markers neither show nor keep it, and Stashed clears it after a
/// minute or when the workspace locks, unless something else has been copied since.
@MainActor
enum SensitivePasteboard {
    static let lifetime: Duration = .seconds(60)
    private static var copiedChange: Int?
    private static var expiry: Task<Void, Never>?

    static func copy(_ text: String, board: NSPasteboard = .general) {
        board.clearContents()
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        board.declareTypes([.string, concealed, transient], owner: nil)
        board.setString(text, forType: .string)
        board.setData(Data(), forType: concealed)
        board.setData(Data(), forType: transient)
        copiedChange = board.changeCount
        expiry?.cancel()
        expiry = Task {
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled else { return }
            clearIfStillOurs(board: board)
        }
    }

    /// Clears the clipboard if it still holds what Stashed copied.
    static func clearIfStillOurs(board: NSPasteboard = .general) {
        expiry?.cancel()
        expiry = nil
        guard let change = copiedChange else { return }
        copiedChange = nil
        if board.changeCount == change { board.clearContents() }
    }
}
