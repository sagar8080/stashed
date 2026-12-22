import Foundation

/// A version number as releases write it: 1.4.0, or 1.4.0-beta.2 before it.
public struct ReleaseVersion: Comparable, Sendable, CustomStringConvertible {
    let numbers: [Int]
    let preview: [String]

    /// Accepts a tag's leading "v" and missing parts, so "v1.2" is 1.2.0. Nil for anything else.
    public init?(_ text: String) {
        let trimmed = text.hasPrefix("v") || text.hasPrefix("V") ? String(text.dropFirst()) : text
        // Build metadata after "+" never decides which version is newer.
        let core = trimmed.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let halves = core.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let parts = halves[0].split(separator: ".", omittingEmptySubsequences: false)
        let values = parts.compactMap { part in part.count <= 9 && !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil }
        guard (1...3).contains(parts.count), values.count == parts.count else { return nil }
        let tail = halves.count == 2 ? halves[1].split(separator: ".", omittingEmptySubsequences: false).map(String.init) : []
        guard halves.count == 1 || tail.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else { return nil }
        numbers = values + Array(repeating: 0, count: 3 - values.count)
        preview = tail
    }

    public var description: String {
        numbers.map(String.init).joined(separator: ".") + (preview.isEmpty ? "" : "-" + preview.joined(separator: "."))
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.numbers != rhs.numbers { return lhs.numbers.lexicographicallyPrecedes(rhs.numbers) }
        // A preview comes before its release.
        if lhs.preview.isEmpty || rhs.preview.isEmpty { return !lhs.preview.isEmpty && rhs.preview.isEmpty }
        for (left, right) in zip(lhs.preview, rhs.preview) where left != right {
            switch (Int(left), Int(right)) {
            case let (a?, b?): return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return left < right
            }
        }
        return lhs.preview.count < rhs.preview.count
    }
}

/// A published release and where to read about it.
public struct AppRelease: Equatable, Sendable {
    public let version: ReleaseVersion
    public let notes: String
    public let page: URL
    public let published: Date?
}

/// Asks GitHub for the latest public release. The request says nothing about the person, their Mac or their
/// workspace, and nothing is downloaded: the person gets the new version from the release page.
public struct ReleaseCheck: Sendable {
    public enum Outcome: Equatable, Sendable {
        case newer(AppRelease)
        case current
        /// The project has no published release.
        case none
    }

    public enum Problem: Error, Equatable, Sendable {
        case offline
        /// GitHub limits how often one network address may ask. The date is when it answers again.
        case busy(until: Date?)
        case unreadable
    }

    static let repository = "sagar8080/stashed"
    public static let releases = URL(string: "https://github.com/" + repository + "/releases")!
    public static let issues = URL(string: "https://github.com/" + repository + "/issues")!
    static let largest = 1 << 20

    let fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public init() {
        self.init(fetch: { request in
            let settings = URLSessionConfiguration.ephemeral
            settings.httpCookieStorage = nil
            settings.urlCache = nil
            settings.timeoutIntervalForRequest = 15
            settings.timeoutIntervalForResource = 30
            let session = URLSession(configuration: settings, delegate: SameHost(), delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            // Stops reading at the limit, whatever length the answer claims.
            let (bytes, response) = try await session.bytes(for: request)
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > Self.largest { break }
            }
            return (data, response)
        })
    }

    init(fetch: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) { self.fetch = fetch }

    static var request: URLRequest {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/" + repository + "/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // GitHub requires a name. The system's own would add the app's and macOS's versions.
        request.setValue("Stashed", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        return request
    }

    public func latest(installed: ReleaseVersion) async throws(Problem) -> Outcome {
        let data: Data, response: URLResponse
        do { (data, response) = try await fetch(Self.request) } catch { throw .offline }
        guard let http = response as? HTTPURLResponse else { throw .unreadable }
        return try Self.read(data, status: http.statusCode, headers: { http.value(forHTTPHeaderField: $0) }, installed: installed)
    }

    static func read(_ data: Data, status: Int, headers: (String) -> String?, installed: ReleaseVersion, now: Date = .now) throws(Problem) -> Outcome {
        switch status {
        case 200: break
        case 404: return .none
        case 403, 429:
            let reset = headers("x-ratelimit-reset").flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
            let retry = headers("retry-after").flatMap(TimeInterval.init).map { now.addingTimeInterval($0) }
            throw .busy(until: [retry, reset].compactMap(\.self).first { $0 > now })
        default: throw .unreadable
        }
        guard data.count <= largest else { throw .unreadable }
        struct Payload: Decodable {
            let tag_name: String
            let html_url: String
            let body: String?
            let draft: Bool?
            let prerelease: Bool?
            let published_at: String?
        }
        guard let release = try? JSONDecoder().decode(Payload.self, from: data), let version = ReleaseVersion(release.tag_name) else { throw .unreadable }
        guard release.draft != true, release.prerelease != true, version > installed else { return .current }
        return .newer(AppRelease(version: version, notes: String((release.body ?? "").prefix(20_000)), page: page(release.html_url),
                                 published: release.published_at.flatMap { try? Date($0, strategy: .iso8601) }))
    }

    /// Only a page of this project's own releases ever opens. Anything else opens the list of them.
    static func page(_ text: String) -> URL {
        // Matched as written: an encoded "%2e%2e" is a parent folder to a browser. A tag needs none of the characters left out.
        let prefix = releases.absoluteString + "/tag/", tag = text.dropFirst(prefix.count)
        guard text.hasPrefix(prefix), (1...64).contains(tag.utf8.count), !tag.contains(".."),
              tag.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "._+-".utf8.contains($0) }),
              let url = URL(string: text) else { return releases }
        return url
    }

    /// Follows a redirect only within GitHub's API, which moves a renamed project.
    private final class SameHost: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            request.url?.scheme == "https" && request.url?.host() == "api.github.com" ? request : nil
        }
    }
}
