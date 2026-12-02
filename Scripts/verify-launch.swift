#!/usr/bin/env swift
import AppKit
import CoreGraphics

// Usage: xcrun swift Scripts/verify-launch.swift /path/to/Stashed.app
// Run in a logged-in graphical session. The check needs no Accessibility or Screen Recording access.
struct LaunchFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

final class LaunchReply: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<NSRunningApplication, Error>?
    var result: Result<NSRunningApplication, Error>? { lock.withLock { stored } }
    func finish(_ result: Result<NSRunningApplication, Error>) { lock.withLock { stored = result } }
}

// Suspend between observations so Launch Services and AppKit can deliver callbacks.
@MainActor
func wait(seconds: TimeInterval, for condition: () -> Bool) async -> Bool {
    let deadline = ProcessInfo.processInfo.systemUptime + seconds
    while !condition() {
        guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
        do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return false }
    }
    return true
}

// A timeout can race the Launch Services reply. Match a unique argument on a new
// process of the exact bundle before claiming ownership for cleanup.
func hasMarker(_ pid: pid_t, marker: String) -> Bool {
    var query = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&query, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return false }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctl(&query, 3, &bytes, &size, nil, 0) == 0 else { return false }
    return bytes[MemoryLayout<Int32>.size..<size].split(separator: 0).contains { $0.elementsEqual(marker.utf8) }
}

@MainActor
func cleanUp(_ app: NSRunningApplication) async {
    guard !app.isTerminated else { return }
    if app.terminate(), await wait(seconds: 2, for: { app.isTerminated }) { return }
    _ = app.forceTerminate()
    if !(await wait(seconds: 3, for: { app.isTerminated })) {
        FileHandle.standardError.write(Data("Cleanup timed out for the test instance (PID \(app.processIdentifier)).\n".utf8))
    }
}

func hasWorkspaceWindow(pid: pid_t) -> Bool {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return false }
    return windows.contains { window in
        guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
              window[kCGWindowLayer as String] as? Int == 0,
              (window[kCGWindowAlpha as String] as? Double ?? 0) > 0,
              let bounds = window[kCGWindowBounds as String] as? [String: Double] else { return false }
        // Exclude utility panels, tooltips and tiny bootstrap windows.
        return (bounds["Width"] ?? 0) >= 600 && (bounds["Height"] ?? 0) >= 400
    }
}

@MainActor
func verify(_ path: String) async throws {
    let url = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
    guard url.pathExtension.lowercased() == "app", let bundle = Bundle(url: url),
          let id = bundle.bundleIdentifier, let executable = bundle.executableURL,
          FileManager.default.isExecutableFile(atPath: executable.path) else {
        throw LaunchFailure("Expected a macOS app bundle containing a runnable executable at \(url.path)")
    }
    let existing = Set(NSRunningApplication.runningApplications(withBundleIdentifier: id).map(\.processIdentifier))
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    config.allowsRunningApplicationSubstitution = false
    config.addsToRecentItems = false
    config.promptsUserIfNeeded = false
    config.arguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES", "-menuBarEnabled", "NO",
                        "-autoSync", "NO"]
    let marker = "stashed-smoke-" + UUID().uuidString
    config.arguments += ["-stashedSmokeRun", marker]
    let reply = LaunchReply()
    NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
        if let app { reply.finish(.success(app)) }
        else { reply.finish(.failure(error ?? LaunchFailure("Launch Services returned no process."))) }
    }
    guard await wait(seconds: 20, for: { reply.result != nil }), let result = reply.result else {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
            let pid = app.processIdentifier
            if pid > 0, !existing.contains(pid), app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == url.path,
               hasMarker(pid, marker: marker) { await cleanUp(app) }
        }
        throw LaunchFailure("Launch Services did not return a process for \(url.path) within 20 seconds.")
    }
    let app = try result.get()
    let pid = app.processIdentifier
    guard pid > 0, !existing.contains(pid), app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == url.path else {
        throw LaunchFailure("Launch Services did not return a new instance of the requested bundle (PID \(pid)).")
    }

    do {
        var firstVisible: TimeInterval?
        let settled = await wait(seconds: 20) {
            if app.isTerminated { return true }
            guard app.isFinishedLaunching, hasWorkspaceWindow(pid: pid) else {
                firstVisible = nil
                return false
            }
            let now = ProcessInfo.processInfo.systemUptime
            if let firstVisible { return now - firstVisible >= 3 }
            firstVisible = now
            return false
        }
        guard !app.isTerminated else { throw LaunchFailure("PID \(pid) exited during startup before the window settled.") }
        guard settled else {
            throw LaunchFailure("PID \(pid) did not finish launching with a continuously visible workspace window within 20 seconds.")
        }
        // A normal quit after the settling interval also exercises the application's event loop.
        guard app.terminate(), await wait(seconds: 6, for: { app.isTerminated }) else {
            throw LaunchFailure("PID \(pid) opened its window but did not respond to a normal quit.")
        }
    } catch {
        await cleanUp(app)
        throw error
    }
    print("PASS  \(url.path) (PID \(pid)) launched, displayed a stable workspace window, and quit normally.")
}

do {
    guard CommandLine.arguments.count == 2 else { throw LaunchFailure("Usage: verify-launch.swift /path/to/Stashed.app") }
    try await verify(CommandLine.arguments[1])
} catch {
    FileHandle.standardError.write(Data("Launch check failed: \(error)\n".utf8))
    exit(1)
}
