import Foundation

/// A Hugging Face repository's files at one revision, as its public API lists them.
/// Only this listing and the files themselves are fetched; nothing about the ledger is sent.
public struct HuggingFaceListing: Equatable, Sendable {
    public struct File: Equatable, Sendable {
        public let name: String
        public let size: Int64
        /// Known for large files stored with Git LFS. Smaller files are hashed as they install.
        public let sha256: String?
    }

    public let repository: String
    /// The exact commit the revision resolved to. Downloads use it, never a branch name.
    public let commit: String
    public let licence: String?
    /// Files Stashed will download.
    public let files: [File]
    /// Files the repository has that Stashed won't download, such as Python code or pickled weights.
    public let skipped: [String]

    /// "owner/name", each part a safe name.
    public static func isRepository(_ text: String) -> Bool {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { ModelFilePolicy.isSafeName(String($0)) }
    }

    /// The API address for a repository at a revision: a branch, a tag or a commit.
    public static func apiURL(repository: String, revision: String) throws -> URL {
        guard isRepository(repository) else { throw LocalModelError.notARepository(repository) }
        let revision = revision.trimmingCharacters(in: .whitespaces).isEmpty ? "main" : revision.trimmingCharacters(in: .whitespaces)
        guard revision.count <= 100, revision.allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) }),
              let escaped = revision.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://huggingface.co/api/models/\(repository)/revision/\(escaped)?blobs=true") else {
            throw LocalModelError.unsafeName(revision)
        }
        return url
    }

    /// Reads the API's JSON. Nested files are skipped: a model's own files sit at the top.
    public init(repository: String, json data: Data) throws {
        struct Response: Decodable {
            struct Sibling: Decodable {
                struct LFS: Decodable { let sha256: String? }
                let rfilename: String
                let size: Int64?
                let lfs: LFS?
            }
            struct Card: Decodable { let license: String? }
            let sha: String?
            let siblings: [Sibling]?
            let cardData: Card?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data), let commit = response.sha,
              commit.count == 40, commit.allSatisfy(\.isHexDigit), let siblings = response.siblings else {
            throw LocalModelError.unreadableListing
        }
        var files: [File] = []
        var skipped: [String] = []
        for sibling in siblings {
            let name = sibling.rfilename
            guard ModelFilePolicy.isAllowed(name), let size = sibling.size else {
                if ![".gitattributes", "README.md", "LICENSE", "LICENSE.txt"].contains(name) { skipped.append(name) }
                continue
            }
            let hash = sibling.lfs?.sha256.flatMap { $0.count == 64 && $0.allSatisfy(\.isHexDigit) ? $0.lowercased() : nil }
            files.append(File(name: name, size: size, sha256: hash))
        }
        self.repository = repository
        self.commit = commit.lowercased()
        self.licence = response.cardData?.license
        self.files = files.sorted { $0.name < $1.name }
        self.skipped = skipped.sorted()
    }

    /// A download URL for one file at the resolved commit.
    public func url(for file: File) -> URL? {
        URL(string: "https://huggingface.co/\(repository)/resolve/\(commit)/\(file.name)")
    }
}
