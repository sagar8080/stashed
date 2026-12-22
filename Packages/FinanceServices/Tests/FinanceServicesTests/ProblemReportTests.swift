import Foundation
import Testing
@testable import FinanceServices

@Suite struct ProblemReportTests {
    static let planted = ["PLANTED-MERCHANT", "4111222233334444", "$8,431.07", "/Users/planted/Documents/jan.pdf", "planted question about rent", "planted.name", "Planted Bank"]

    func report(_ failures: [ProblemReport.Failure] = [], version: String = "1.2.0", chip: String = "Apple M4 Pro") -> ProblemReport {
        ProblemReport(version: version, build: "16", system: .init(majorVersion: 27, minorVersion: 2, patchVersion: 0), chip: chip, memory: 24 * 1_073_741_824, failures: failures)
    }

    @Test func readsCrashesAndHangs() {
        let payload = Data("""
        {"crashDiagnostics":[{"diagnosticMetaData":{"appVersion":"1.1.0","signal":5,"exceptionType":6,"exceptionCode":1},
          "callStackTree":{"callStacks":[{"threadAttributed":false,"callStackRootFrames":[{"binaryName":"dyld","offsetIntoBinaryTextSegment":1}]},
            {"threadAttributed":true,"callStackRootFrames":[{"binaryName":"Stashed","offsetIntoBinaryTextSegment":4096,"address":99,
              "subFrames":[{"binaryName":"libswiftCore.dylib","offsetIntoBinaryTextSegment":12}]}]}]}}],
         "hangDiagnostics":[{"diagnosticMetaData":{"appVersion":"1.1.0","hangDuration":"2,5 sec"}}]}
        """.utf8)
        let text = report(ProblemReport.failures(in: payload)).text
        #expect(text == """
        Stashed problem report

        Stashed 1.2.0 (16)
        macOS 27.2.0
        Apple M4 Pro, 24 GB memory

        Crash in version 1.1.0
          exception 6, code 1, signal 5
          Stashed + 4096
          libswiftCore.dylib + 12

        Hang in version 1.1.0, 2.5 seconds

        """)
        #expect(report().text.contains("macOS has no crashes or hangs to report."))
    }

    /// Puts a planted string in every place text can be, one place at a time, with sound values elsewhere.
    @Test func plantedStringsNeverAppear() throws {
        func payload(_ keys: [String], _ secret: String) throws -> Data {
            func value(_ key: String, _ sound: Any) -> Any { keys.contains(key) ? secret : sound }
            let frame: [String: Any] = ["binaryName": value("binaryName", "Stashed"), "offsetIntoBinaryTextSegment": value("offset", 10), "binaryUUID": secret, secret: secret,
                                        "subFrames": [["binaryName": "lib" + secret + ".dylib", "offsetIntoBinaryTextSegment": 3]]]
            let meta: [String: Any] = ["appVersion": value("appVersion", "1.0"), "signal": value("signal", 6), "exceptionType": value("exceptionType", 1),
                                       "exceptionCode": value("exceptionCode", 0), "hangDuration": value("hangDuration", "3 sec"), "terminationReason": secret,
                                       "virtualMemoryRegionInfo": secret, "osVersion": secret, "deviceType": secret, "regionFormat": secret, "bundleIdentifier": secret,
                                       "objectiveCexceptionReason": ["composedMessage": secret, "arguments": [secret], "exceptionName": secret, "className": secret]]
            let item: [String: Any] = ["diagnosticMetaData": meta, "callStackTree": ["callStacks": [["threadAttributed": true, "callStackRootFrames": [frame]]]], secret: secret]
            return try JSONSerialization.data(withJSONObject: ["crashDiagnostics": [item], "hangDiagnostics": [item], "cpuExceptionDiagnostics": [item], secret: secret])
        }
        let places = ["binaryName", "offset", "appVersion", "signal", "exceptionType", "exceptionCode", "hangDuration"]
        for secret in Self.planted {
            for keys in places.map({ [$0] }) + [places] {
                let text = report(ProblemReport.failures(in: try payload(keys, secret))).text
                #expect(text.contains("Crash") && !text.contains(secret), "\(secret) through \(keys)")
                #expect(!Self.planted.contains { text.localizedCaseInsensitiveContains($0) })
            }
            #expect(!report(version: secret, chip: secret).text.contains(secret))
        }
    }

    @Test func brokenPayloadsReadAsNothing() {
        #expect(ProblemReport.failures(in: Data()).isEmpty)
        #expect(ProblemReport.failures(in: Data("[1,2]".utf8)).isEmpty)
        #expect(ProblemReport.failures(in: Data(#"{"crashDiagnostics":"no"}"#.utf8)).isEmpty)
    }
}
