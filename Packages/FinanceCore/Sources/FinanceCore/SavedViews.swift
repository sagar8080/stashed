import Foundation

/// The Transactions filters the person kept under a name. A month isn't part of it, so the view follows the
/// month on screen unless it covers all time.
public struct SavedView: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var text = ""
    /// Raw values of the screen's own choices. One a later version doesn't know falls back to its default.
    public var scope: String?
    public var order: String?
    public var flow: String?
    public var currency: String?
    public var accountID: String?
    public var category: String?
    public var merchant: String?
    public var budget: String?
    public var tagID: String?
    public var day: Date?
    public var allTime = false

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }

    // Views saved before a field existed still load.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        text = try values.decodeIfPresent(String.self, forKey: .text) ?? ""
        scope = try values.decodeIfPresent(String.self, forKey: .scope)
        order = try values.decodeIfPresent(String.self, forKey: .order)
        flow = try values.decodeIfPresent(String.self, forKey: .flow)
        currency = try values.decodeIfPresent(String.self, forKey: .currency)
        accountID = try values.decodeIfPresent(String.self, forKey: .accountID)
        category = try values.decodeIfPresent(String.self, forKey: .category)
        merchant = try values.decodeIfPresent(String.self, forKey: .merchant)
        budget = try values.decodeIfPresent(String.self, forKey: .budget)
        tagID = try values.decodeIfPresent(String.self, forKey: .tagID)
        day = try values.decodeIfPresent(Date.self, forKey: .day)
        allTime = try values.decodeIfPresent(Bool.self, forKey: .allTime) ?? false
    }

    /// Everything here that could name a merchant.
    public var words: [String] { [name, text, merchant].compactMap { $0 }.filter { !$0.isEmpty } }
}

public struct SavedViews: Codable, Equatable, Sendable {
    /// In the person's order.
    public private(set) var views: [SavedView] = []

    public init() {}

    public init(from decoder: any Decoder) throws {
        views = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent([SavedView].self, forKey: .views) ?? []
    }

    private func isFree(_ name: String, except id: UUID? = nil) -> Bool {
        !views.contains { $0.id != id && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    /// False for a blank name or one another view has.
    @discardableResult
    public mutating func add(_ view: SavedView) -> Bool {
        guard let name = TagBook.cleaned(view.name), isFree(name) else { return false }
        var view = view
        view.name = name
        views.append(view)
        return true
    }

    @discardableResult
    public mutating func rename(_ id: UUID, to name: String) -> Bool {
        guard let name = TagBook.cleaned(name), isFree(name, except: id), let index = views.firstIndex(where: { $0.id == id }) else { return false }
        views[index].name = name
        return true
    }

    /// Moves a view past the one next to it among `shown`, so views that are out of sight never take a turn.
    public mutating func move(_ id: UUID, by offset: Int, among shown: [UUID]? = nil) {
        let order = shown ?? views.map(\.id)
        guard let place = order.firstIndex(of: id), order.indices.contains(place + offset),
              let from = views.firstIndex(where: { $0.id == id }), let to = views.firstIndex(where: { $0.id == order[place + offset] }) else { return }
        views.insert(views.remove(at: from), at: to)
    }

    /// The view and where it was, so it can be put back.
    public mutating func remove(_ id: UUID) -> (view: SavedView, position: Int)? {
        guard let index = views.firstIndex(where: { $0.id == id }) else { return nil }
        return (views.remove(at: index), index)
    }

    public mutating func restore(_ view: SavedView, at position: Int) {
        guard !views.contains(where: { $0.id == view.id }) else { return }
        views.insert(view, at: min(max(0, position), views.count))
    }
}
