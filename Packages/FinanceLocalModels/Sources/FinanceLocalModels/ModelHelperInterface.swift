import Foundation

/// The sealed helper's whole interface. The helper runs as an XPC service inside Stashed with no
/// network access and no access to the ledger: it receives files to install as read-only handles,
/// categorization requests that have already passed the privacy gate, and questions with
/// nothing from the ledger but category names and account names.
///
/// Payloads that aren't plain values travel as JSON, so the helper decodes them into fixed types.
@objc public protocol ModelHelperProtocol {
    /// The helper's installed models, as JSON `[modelID: [fileName: size]]`.
    func installedModels(reply: @escaping @Sendable (Data?, String?) -> Void)

    /// Copies one file into the helper's folder for `model`. When `sha256` is given the copy must
    /// match it; otherwise the reply carries the file's hash so it can be recorded.
    /// Replies with (sha256, error).
    func install(model: String, file: String, from handle: FileHandle, size: Int64, sha256: String?,
                 reply: @escaping @Sendable (String?, String?) -> Void)

    func remove(model: String, reply: @escaping @Sendable (String?) -> Void)

    /// Checks every file of a JSON-encoded `LocalModel` against its hashes, then loads it.
    /// A helper process loads one model in its life; Stashed starts a new one to switch.
    func load(_ model: Data, reply: @escaping @Sendable (String?) -> Void)

    /// Answers a JSON-encoded `CategorizationRequest` with JSON `[ModelAnswer]`.
    func categorize(_ request: Data, reply: @escaping @Sendable (Data?, String?) -> Void)

    /// Reads a JSON-encoded `QuestionRequest` into JSON `QuestionReading`. Code checks and runs it.
    func read(_ question: Data, reply: @escaping @Sendable (Data?, String?) -> Void)

    /// Ends the helper process, which releases the model and everything it was asked.
    func shutdown(reply: @escaping @Sendable () -> Void)
}

public enum ModelHelperInterface {
    /// The helper's bundle identifier inside Stashed.app/Contents/XPCServices.
    public static let serviceName = "com.stashed.personal.ModelHelper"

    public static func make() -> NSXPCInterface {
        NSXPCInterface(with: ModelHelperProtocol.self)
    }
}
