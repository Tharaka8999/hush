import SwiftUI
import HushCore

/// Collects lookups from network threads so the interface can refresh once a second.
final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [DNSServer.Event] = []
    func add(_ event: DNSServer.Event) { lock.withLock { events.append(event) } }
    func drain() -> [DNSServer.Event] { lock.withLock { defer { events = [] }; return events } }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    enum State: Equatable { case off, starting, on, paused(until: Date), stopping }

    struct Lookup: Identifiable {
        let name: String
        var blocked: Bool
        var count: Int
        var id: String { name }
    }

    @Published var state: State = .off
    @Published var problem: String?
    @Published var lookups: [Lookup] = []
    @Published var total = 0
    @Published var blockedTotal = 0
    @Published var settings: Settings
    @Published var listCount = 0
    @Published var updatingList = false
    @Published var listProblem: String?

    private let storage = Storage.current
    private let policy = Policy()
    private let recorder = Recorder()
    private var server: DNSServer?
    private var system: SystemDNS!
    private var refresh: Task<Void, Never>?
    private var resume: Task<Void, Never>?

    init() {
        settings = storage.loadSettings()
        applyRules()
        system = SystemDNS { Task { @MainActor in AppModel.shared.networkChanged() } }
        let storage = storage
        Task {
            let list = await Task.detached { storage.loadList() }.value
            use(list)
        }
    }

    // MARK: Status

    var isOn: Bool {
        switch state {
        case .off, .stopping: return false
        default: return true
        }
    }

    var isBusy: Bool { state == .starting || state == .stopping }
    var needsRestore: Bool { server != nil }

    var title: String {
        switch state {
        case .off: return "Ad blocking is off"
        case .starting: return "Turning on…"
        case .on: return "Blocking ads"
        case .paused(.distantFuture): return "Paused"
        case .paused(let until): return "Paused until \(until.formatted(date: .omitted, time: .shortened))"
        case .stopping: return "Turning off…"
        }
    }

    var menuBarSymbol: String {
        switch state {
        case .on: return "shield.lefthalf.filled"
        case .paused: return "pause.circle"
        default: return "shield.slash"
        }
    }

    // MARK: Turning on and off

    func turnOn() async {
        guard state == .off else { return }
        state = .starting
        problem = nil
        do {
            let upstreams = system.servers()
            guard !upstreams.isEmpty else { throw Problem("Connect to a network first. Hush couldn't find its DNS servers.") }
            if listIsStale { await updateList() }

            let server = DNSServer(policy: policy)
            server.setUpstreams(upstreams)
            let recorder = recorder
            server.onEvent = { recorder.add($0) }
            try server.start()
            self.server = server

            try Data().write(to: storage.flag)
            try await Privileged.enable(flag: storage.flag)
            guard await macIsUsingFilter() else {
                throw Problem("macOS isn't sending lookups to Hush. A VPN or DNS profile may be in control. Your normal DNS settings are back.")
            }
            policy.setPaused(false)
            total = 0
            blockedTotal = 0
            lookups = []
            _ = recorder.drain()
            startRefreshing()
            state = .on
        } catch {
            await shutDown()
            // If restoring DNS failed, that message matters more than the original error.
            if server == nil { problem = error.localizedDescription }
        }
    }

    func turnOff() async {
        guard server != nil, !isBusy else { return }
        await shutDown()
    }

    /// Removes the DNS entry first and stops the filter only once it's gone, so lookups never hit a dead server.
    private func shutDown() async {
        state = .stopping
        resume?.cancel()
        policy.setPaused(true)
        // Only the copy that started the filter may stop it.
        if server != nil { try? FileManager.default.removeItem(at: storage.flag) }
        if server != nil, !(await overrideGone(within: 4)) {
            try? await Privileged.remove()
            guard await overrideGone(within: 2) else {
                problem = "Hush couldn't restore DNS, so it's still passing lookups through unfiltered. Try again, or restart your Mac."
                state = .paused(until: .distantFuture)
                return
            }
        }
        refresh?.cancel()
        server?.stop()
        server = nil
        state = .off
    }

    private func overrideGone(within seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while system.overrideActive {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return true
    }

    /// Looks up one-time names through macOS and checks that they reach the filter.
    private func macIsUsingFilter() async -> Bool {
        for _ in 0..<12 {
            let name = UUID().uuidString.lowercased() + Policy.selfCheckSuffix
            DispatchQueue.global().async {
                var result: UnsafeMutablePointer<addrinfo>?
                if getaddrinfo(name, nil, nil, &result) == 0 { freeaddrinfo(result) }
            }
            try? await Task.sleep(for: .milliseconds(500))
            if policy.consumeCheck(name) { return true }
        }
        return false
    }

    private func networkChanged() {
        let servers = system.servers()
        if !servers.isEmpty { server?.setUpstreams(servers) }
        if server != nil, !isBusy, !system.overrideActive {
            problem = "Something else changed the Mac's DNS settings, so Hush turned off."
            Task { await shutDown() }
        }
    }

    // MARK: Pausing

    func pause(minutes: Int) {
        guard state == .on else { return }
        let until = Date().addingTimeInterval(Double(minutes) * 60)
        policy.setPaused(true)
        state = .paused(until: until)
        resume = Task {
            // Checks the clock so the pause ends on time even if the Mac slept.
            while Date() < until {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
            }
            endPause()
        }
    }

    func endPause() {
        guard case .paused = state else { return }
        resume?.cancel()
        policy.setPaused(false)
        problem = nil
        state = .on
    }

    // MARK: Activity

    private func startRefreshing() {
        refresh?.cancel()
        refresh = Task {
            var nextListCheck = Date().addingTimeInterval(3600)
            while !Task.isCancelled {
                record(recorder.drain())
                if Date() > nextListCheck {
                    nextListCheck = Date().addingTimeInterval(3600)
                    if listIsStale { Task { await updateList() } }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func record(_ events: [DNSServer.Event]) {
        guard !events.isEmpty else { return }
        var latest = lookups
        for event in events {
            let index = latest.firstIndex { $0.name == event.name }
            var lookup = index.map { latest.remove(at: $0) } ?? Lookup(name: event.name, blocked: false, count: 0)
            lookup.blocked = event.blocked
            lookup.count += 1
            latest.insert(lookup, at: 0)
        }
        lookups = Array(latest.prefix(200))
        total += events.count
        blockedTotal += events.count { $0.blocked }
    }

    // MARK: Rules

    func allow(_ name: String) { setRule(name, allow: true) }
    func block(_ name: String) { setRule(name, allow: false) }

    @discardableResult
    func setRule(_ input: String, allow: Bool) -> Bool {
        guard let name = Blocklist.normalize(input) else { return false }
        if allow { settings.allowed.insert(name); settings.blocked.remove(name) }
        else { settings.blocked.insert(name); settings.allowed.remove(name) }
        for index in lookups.indices where Blocklist.matches(lookups[index].name, in: [name]) { lookups[index].blocked = !allow }
        saveRules()
        return true
    }

    func removeRule(_ name: String) {
        settings.allowed.remove(name)
        settings.blocked.remove(name)
        saveRules()
    }

    private func saveRules() {
        applyRules()
        save()
    }

    private func applyRules() { policy.setRules(allowed: settings.allowed, blocked: settings.blocked) }

    private func save() {
        do { try storage.save(settings) } catch { problem = "Your changes couldn't be saved: \(error.localizedDescription)" }
    }

    // MARK: Blocklist

    private func use(_ list: Blocklist) {
        policy.setBlocklist(list)
        listCount = list.count
    }

    func updateList() async {
        guard !updatingList else { return }
        updatingList = true
        listProblem = nil
        defer { updatingList = false }
        let storage = storage
        let (failed, list) = await Task.detached { (await storage.downloadLists(), storage.loadList()) }.value
        use(list)
        if failed.isEmpty {
            settings.listUpdated = .now
            save()
        } else {
            listProblem = "Couldn't update \(failed.formatted()). Hush will try again and keeps using what it already has."
        }
    }

    /// Popup networks change domains constantly, so day-old lists are refreshed.
    private var listIsStale: Bool {
        storage.isMissingList || (settings.listUpdated.map { $0.timeIntervalSinceNow < -86400 } ?? true)
    }
}

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
