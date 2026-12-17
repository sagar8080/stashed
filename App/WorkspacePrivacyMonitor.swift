import AppKit

/// Only input delivered to Stashed extends the session. Event contents are never retained.
@MainActor
final class WorkspacePrivacyMonitor {
    private let defaultInterval: TimeInterval
    private var idleInterval: TimeInterval
    private let lock: @MainActor () -> Void
    private var lastActivity: TimeInterval?
    private var timer: Timer?
    private var inputMonitor: Any?
    private var observations: [NSObjectProtocol] = []

    init(idleInterval: TimeInterval, lock: @escaping @MainActor () -> Void) {
        defaultInterval = idleInterval
        self.idleInterval = idleInterval
        self.lock = lock
    }

    func start() {
        guard inputMonitor == nil else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observations.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lock() }
            })
        }
        observations.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.lock() } })
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown,
                .otherMouseDown, .scrollWheel, .leftMouseDragged, .gesture]) { [weak self] event in
            MainActor.assumeIsolated { self?.receivedInput() }
            return event
        }
    }

    func arm(after interval: TimeInterval? = nil) {
        disarm()
        idleInterval = interval ?? defaultInterval
        lastActivity = ProcessInfo.processInfo.systemUptime
        schedule(after: idleInterval)
    }

    func disarm() {
        timer?.invalidate()
        timer = nil
        lastActivity = nil
    }

    private func receivedInput() {
        guard let lastActivity else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // A delayed timer must not let the first click after a timeout revive the old session.
        if now - lastActivity >= idleInterval { lock() }
        else { self.lastActivity = now }
    }

    private func schedule(after delay: TimeInterval) {
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let lastActivity = self.lastActivity else { return }
                let remaining = self.idleInterval - (ProcessInfo.processInfo.systemUptime - lastActivity)
                if remaining <= 0 { self.lock() }
                else { self.schedule(after: remaining) }
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}
