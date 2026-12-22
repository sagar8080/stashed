import Foundation
import Testing
@testable import FinanceServices

@Suite struct ReleaseCheckTests {
    let installed = ReleaseVersion("1.1.0")!

    func answer(tag: String = "v1.2.0", page: String = "https://github.com/sagar8080/stashed/releases/tag/v1.2.0", extra: String = "") -> Data {
        Data("""
        {"tag_name":"\(tag)","html_url":"\(page)","body":"## What is new\\n- Alerts","draft":false,"prerelease":false,
         "published_at":"2026-12-20T10:00:00Z","assets":[{"name":"Stashed.zip","browser_download_url":"https://example.org/Stashed.zip"}]\(extra)}
        """.utf8)
    }

    @Test func versionsCompareByNumberNotText() throws {
        let order = ["1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-beta.2", "1.0.0-beta.11", "1.0.0", "1.2", "1.2.1", "1.10.0", "2.0.0"]
        let versions = try order.map { try #require(ReleaseVersion($0)) }
        #expect(versions == versions.shuffled().sorted())
        #expect(ReleaseVersion("v1.2") == ReleaseVersion("1.2.0+15"))
        for bad in ["", "v", "latest", "1.2.3.4", "1..2", "1.-2", "1.2.3-", "99999999999.0.0", "1.2.x"] { #expect(ReleaseVersion(bad) == nil, "\(bad)") }
    }

    @Test func readsANewerRelease() throws {
        let outcome = try ReleaseCheck.read(answer(), status: 200, headers: { _ in nil }, installed: installed)
        guard case .newer(let release) = outcome else { Issue.record("Expected a newer release"); return }
        #expect(release.version.description == "1.2.0" && release.notes.contains("Alerts") && release.published != nil)
        #expect(release.page.absoluteString == "https://github.com/sagar8080/stashed/releases/tag/v1.2.0")
    }

    @Test func sameOlderDraftAndPreviewReleasesAreNotNews() throws {
        for tag in ["v1.1.0", "1.0.9", "v1.1.0-beta.1"] {
            #expect(try ReleaseCheck.read(answer(tag: tag), status: 200, headers: { _ in nil }, installed: installed) == .current)
        }
        let preview = Data(#"{"tag_name":"v9.0.0","html_url":"","prerelease":true}"#.utf8)
        #expect(try ReleaseCheck.read(preview, status: 200, headers: { _ in nil }, installed: installed) == .current)
        #expect(try ReleaseCheck.read(Data(#"{"message":"Not Found"}"#.utf8), status: 404, headers: { _ in nil }, installed: installed) == .none)
    }

    @Test func aForeignPageOpensTheReleaseListInstead() {
        for page in ["https://example.org/sagar8080/stashed/releases/tag/v2", "http://github.com/sagar8080/stashed/releases/tag/v2", "file:///etc/hosts",
                     "https://github.com/someone/else/releases/tag/v2", "https://name@github.com/sagar8080/stashed/releases/tag/v2",
                     "https://github.com/sagar8080/stashed/releases/../../../other", "https://github.com/sagar8080/stashed/releases/%2e%2e/%2e%2e/%2e%2e/other",
                     "https://github.com/sagar8080/stashed/releases/tag/%2E%2E/%2E%2E/%2E%2E/%2E%2E/other", "https://github.com/sagar8080/stashed/releases/tag/..",
                     "https://github.com/sagar8080/stashed/releases/tag/v2/../../../../other", "https://github.com/sagar8080/stashed/releases/download/v2/Stashed.zip",
                     "https://github.com/sagar8080/stashed/releases/tag/v2?next=https://example.org", "https://github.com/sagar8080/stashed/releases/tag/v2#x",
                     "https://github.com/sagar8080/stashed/releases/tag/", "https://github.com:444/sagar8080/stashed/releases/tag/v2",
                     "https://github.com/sagar8080/stashed/releases/tag/" + String(repeating: "1", count: 65), ""] {
            #expect(ReleaseCheck.page(page) == ReleaseCheck.releases, "\(page)")
        }
    }

    @Test func limitsAndBrokenAnswersSaySo() {
        let now = Date(timeIntervalSince1970: 1_000)
        #expect(throws: ReleaseCheck.Problem.busy(until: Date(timeIntervalSince1970: 4_600))) {
            try ReleaseCheck.read(Data(), status: 403, headers: { $0 == "x-ratelimit-reset" ? "4600" : nil }, installed: installed, now: now)
        }
        #expect(throws: ReleaseCheck.Problem.busy(until: Date(timeIntervalSince1970: 1_060))) {
            try ReleaseCheck.read(Data(), status: 429, headers: { $0 == "retry-after" ? "60" : nil }, installed: installed, now: now)
        }
        #expect(throws: ReleaseCheck.Problem.busy(until: nil)) {
            try ReleaseCheck.read(Data(), status: 403, headers: { $0 == "x-ratelimit-reset" ? "5" : nil }, installed: installed, now: now)
        }
        for (data, status) in [(Data("<html>".utf8), 200), (answer(tag: "nightly"), 200), (Data(), 500), (Data(count: ReleaseCheck.largest + 1), 200)] {
            #expect(throws: ReleaseCheck.Problem.unreadable) { try ReleaseCheck.read(data, status: status, headers: { _ in nil }, installed: installed) }
        }
    }

    @Test func offlineIsItsOwnAnswerAndTheRequestSaysNothing() async {
        let check = ReleaseCheck { _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: ReleaseCheck.Problem.offline) { try await check.latest(installed: installed) }
        let request = ReleaseCheck.request
        #expect(request.url?.absoluteString == "https://api.github.com/repos/sagar8080/stashed/releases/latest" && request.httpBody == nil)
        #expect(request.allHTTPHeaderFields == ["Accept": "application/vnd.github+json", "User-Agent": "Stashed", "Accept-Language": "en"])
    }
}
