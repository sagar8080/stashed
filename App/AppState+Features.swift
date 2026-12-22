import Foundation

/// One feature's saved settings and records. Each keeps its own document inside `PlanningRecords`,
/// so it is encrypted with the ledger, held in memory for the sample and dropped on lock.
///
/// Decode every field with `decodeIfPresent`, so a document saved before a field existed still loads.
protocol WorkspaceFeature: Codable, Equatable, Sendable {
    /// Never reuse or rename a key: a saved document is found by it.
    static var key: String { get }
    init()
}

extension PlanningRecords {
    /// The saved document, or a new one. A document this version can't read counts as new here and stays
    /// saved until the person changes something in that feature.
    func feature<Feature: WorkspaceFeature>(_ type: Feature.Type = Feature.self) -> Feature {
        features[Feature.key].flatMap { try? JSONDecoder().decode(Feature.self, from: $0) } ?? Feature()
    }

    mutating func setFeature<Feature: WorkspaceFeature>(_ value: Feature) throws {
        guard value != feature(Feature.self) else { return }
        let encoder = JSONEncoder()
        // Sorted, so the same settings always save as the same bytes.
        encoder.outputFormatting = .sortedKeys
        features[Feature.key] = value == Feature() ? nil : try encoder.encode(value)
    }
}

extension AppState {
    func feature<Feature: WorkspaceFeature>(_ type: Feature.Type = Feature.self) -> Feature { records.feature(type) }

    /// Changes one feature's document and saves it. False when the workspace is locked or can't be written.
    @discardableResult
    func updateFeature<Feature: WorkspaceFeature>(_ type: Feature.Type = Feature.self, _ change: (inout Feature) -> Void) -> Bool {
        guard isReady, !isLocked else { return false }
        var value = feature(type)
        change(&value)
        var failure: (any Error)?
        let saved = updateRecords { records in
            do { try records.setFeature(value) } catch { failure = error }
        }
        if let failure { errorMessage = failure.localizedDescription; return false }
        return saved
    }
}
