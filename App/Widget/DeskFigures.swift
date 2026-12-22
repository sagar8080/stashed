import Foundation
import Security

/// The few figures the desktop widget shows. This file belongs to the app and the widget.
///
/// They leave the encrypted workspace, so they are as few as the widget needs and don't last: the app removes
/// them on lock, hide, quit and erase, and when the setting goes off. If it can't, because it crashed, the
/// widget removes them when they expire.
struct DeskFigures: Codable, Equatable, Sendable {
    struct Bill: Codable, Equatable, Sendable, Identifiable {
        var name: String
        var amount: Decimal
        var date: Date
        var id: String { "\(name)|\(date.timeIntervalSinceReferenceDate)|\(amount)" }
    }

    /// The first cash account's figure, the one Home opens with. Nil without an account to work it out for.
    var safe: Decimal?
    /// True when the balance was carried forward from older records.
    var isEstimate = false
    /// Named only when there are several cash accounts.
    var account: String?
    var from: Date
    /// The next payday, or 30 days out.
    var until: Date
    var currency: String
    var bills: [Bill]
    var expires: Date
}

/// The folder the app and its widget share. Only a signed release has one.
struct DeskShelf: Sendable {
    /// How long figures stay readable without the app renewing them.
    static let lifetime: TimeInterval = 30 * 60
    static let widget = "StashedFigures"
    private static let suffix = ".com.stashed.personal.widget"
    let folder: URL?

    static let none = DeskShelf(folder: nil)

    /// Found from this program's own entitlement, so a build signed without a team has no shelf.
    static let shared: DeskShelf = {
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String],
              let group = groups.first(where: { $0.hasSuffix(suffix) && $0.count == suffix.count + 10 }),
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return .none }
        let folder = container.appendingPathComponent("Library/Caches", isDirectory: true)
        // macOS returns a path even for a group it won't open.
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              FileManager.default.isWritableFile(atPath: folder.path) else { return .none }
        return DeskShelf(folder: folder)
    }()

    private var file: URL? { folder?.appendingPathComponent("figures.json") }

    func write(_ figures: DeskFigures) throws {
        guard let folder, var file else { throw CocoaError(.fileNoSuchFile) }
        // Written under another name with the owner's access only, then moved into place.
        let draft = folder.appendingPathComponent("figures.new")
        try? FileManager.default.removeItem(at: draft)
        guard FileManager.default.createFile(atPath: draft.path, contents: try JSONEncoder().encode(figures), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(draft.path, file.path) == 0 else {
            try? FileManager.default.removeItem(at: draft)
            throw CocoaError(.fileWriteUnknown)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    /// The figures, unless they have expired. Expired ones are removed on sight.
    func read(now: Date = .now) -> DeskFigures? {
        guard let file, let data = try? Data(contentsOf: file) else { return nil }
        guard let figures = try? JSONDecoder().decode(DeskFigures.self, from: data), figures.expires > now,
              figures.expires <= now.addingTimeInterval(Self.lifetime + 60) else { remove(); return nil }
        return figures
    }

    /// Returns whether anything was there.
    @discardableResult
    func remove() -> Bool {
        guard let folder, let file else { return false }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("figures.new"))
        return (try? FileManager.default.removeItem(at: file)) != nil
    }
}
