import Darwin
import Foundation
import FinanceCore
import FinanceStorage
import GRDB

/// Only the script's new, private working directory is used. Process one exits
/// in a transaction with a dirty page cache. Process two reopens the same file.
enum CrashCheck {
    static func run(interrupt: Bool) throws {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("fixture.sqlite")
        let key = Data(repeating: 35, count: 32)
        let marker = Data("committed".utf8)
        let canary = "synthetic-rollback-canary"
        guard FileManager.default.fileExists(atPath: url.path) != interrupt else { exit(5) }
        if interrupt {
            do {
                let store = try LedgerStore(url: url, key: key)
                try store.setSetting(marker, for: "check")
                store.close()
            }
            var configuration = Configuration()
            configuration.prepareDatabase { db in
                try db.usePassphrase(key)
                try db.execute(sql: "PRAGMA cache_size = 4")
            }
            let connection = try DatabaseQueue(path: url.path, configuration: configuration)
            try connection.write { db -> Void in
                try db.execute(sql: "UPDATE setting SET data = ? WHERE name = 'check'", arguments: [Data(canary.utf8)])
                for index in 0..<40 {
                    let data = Data(String(repeating: canary, count: 1000).utf8)
                    try db.execute(sql: "INSERT INTO setting(name,data) VALUES (?,?)", arguments: ["write-\(index)", data])
                }
                // Bypass cleanup only in this dedicated disposable test process.
                _exit(79)
            }
        } else {
            let journal = URL(fileURLWithPath: url.path + "-journal")
            let pages = try Data(contentsOf: url), log = try Data(contentsOf: journal)
            guard !log.isEmpty, pages.count > 512_000, pages.range(of: Data(canary.utf8)) == nil,
                  log.range(of: marker) == nil else { exit(6) }
            let recovered = try LedgerStore(url: url, key: key)
            defer { recovered.close() }
            try recovered.verifyIntegrity()
            guard try recovered.setting("check") == marker else { exit(7) }
            for index in 0..<40 {
                guard try recovered.setting("write-\(index)") == nil else { exit(8) }
            }
            try recovered.setSetting(marker, for: "after")
            guard try recovered.setting("after") == marker else { exit(9) }
            print("Verified encrypted rollback and subsequent writes after process termination")
        }
    }
}
