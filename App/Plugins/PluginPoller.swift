import AppKit
import Network
import AnyWhereCore

/// One active launcher owns one timer. Workers run on the existing per-pack queue.
@MainActor
final class PluginPoller: NSObject {
    let entry: PluginLauncherEntry
    private unowned let runtime: PluginCommandRuntime
    private var timer: Timer?
    private let monitor = NWPathMonitor()
    private var online = false
    private var sleeping = false
    private var busy = false
    private var paused = false
    private var refresh = true
    private var retry = Date.distantPast
    private var generation = 0
    private var config = PluginPolling()
    private var configured = false
    private var failure: String?
    private(set) var credentials = UUID()
    var verified: Bool { configured && !refresh && !paused }

    init(entry: PluginLauncherEntry, runtime: PluginCommandRuntime) {
        self.entry = entry
        self.runtime = runtime
        super.init()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        for name in [NSNotification.Name.NSSystemTimeZoneDidChange, NSNotification.Name.NSSystemClockDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(reschedule), name: name, object: nil)
        }
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self, self.online != (path.status == .satisfied) else { return }
                self.online = path.status == .satisfied
                if !self.online {
                    self.generation += 1
                    self.runtime.cancelPoll(self.entry.id)
                }
                self.reschedule()
            }
        }
        monitor.start(queue: .main)
        reload()
    }

    func reload() {
        generation += 1
        credentials = UUID()
        refresh = true
        retry = .distantPast
        paused = false
        failure = nil
        configured = false
        do {
            config = try PluginServices.store(entry).polling()
            let fields = entry.definition.settings
            let values = try PackConfiguration.store().load(actionID: entry.id, fields: fields)
            _ = try PackSettings.environment(fields: fields, values: values)
            configured = true
        } catch { failure = error.localizedDescription }
        reschedule()
    }

    func stop() {
        generation += 1
        configured = false
        timer?.invalidate()
        monitor.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    func configure(_ value: PluginPolling) throws {
        try PluginServices.store(entry).setPolling(value)
        config = value
        generation += 1
        runtime.cancelPoll(entry.id)
        reschedule()
    }

    func status() throws -> [String: Any] {
        ["config": try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)),
         "configured": configured, "online": online, "running": busy, "paused": paused,
         "verified": verified, "cooldown": retry > Date() ? retry.timeIntervalSince1970 : 0.0,
         "error": failure ?? "", "next": timer?.fireDate.timeIntervalSince1970 ?? 0.0]
    }

    @objc private func sleep() {
        sleeping = true
        generation += 1
        runtime.cancelPoll(entry.id)
        reschedule()
    }
    @objc private func wake() { sleeping = false; reschedule() }
    @objc private func reschedule() { schedule(after: 0) }

    private func schedule(after delay: TimeInterval) {
        timer?.invalidate()
        timer = nil
        defer { NotificationCenter.default.post(name: PluginCommandRuntime.storageChanged, object: entry.action.packID) }
        guard configured, online, !sleeping, !paused, !busy,
              let next = config.next(at: max(retry, Date().addingTimeInterval(delay))) else { return }
        let alarm = Timer(fire: next, interval: 0, repeats: false) { [weak self] alarm in
            Task { @MainActor in
                guard let self, self.timer === alarm else { return }
                try? await self.check(manual: false)
            }
        }
        timer = alarm
        RunLoop.main.add(alarm, forMode: .common)
    }

    func check(manual: Bool) async throws {
        guard !busy, let operation = entry.definition.commands?.poll else { throw PluginError(.busy, "Busy") }
        guard configured, !sleeping, online, retry <= Date(), manual || (!paused && inWindow) else {
            reschedule()
            throw PluginError(.denied, "Polling unavailable")
        }
        let version = generation
        busy = true
        reschedule()
        defer {
            busy = false
            schedule(after: version == generation ? Double(config.interval) : 0)
        }
        do {
            let result = try await runtime.invoke(entry: entry, operation: operation,
                params: .object(["manual": .bool(manual), "refresh": .bool(refresh), "options": .object(config.options)])) {
                    guard version == self.generation, !self.sleeping, self.online, manual || self.inWindow else {
                        throw PluginError(.cancelled, "Polling cancelled")
                    }
                }
            guard version == generation else { return }
            failure = nil
            paused = result.object?["pause"] == .bool(true)
            if case .number(let seconds) = result.object?["retryAfter"] {
                retry = Date().addingTimeInterval(min(86400, max(30, seconds)))
            } else if !paused { refresh = false }
        } catch {
            if version == generation { failure = error.localizedDescription }
            throw error
        }
    }

    private var inWindow: Bool {
        let now = Date()
        return config.next(at: now) == now
    }
}
