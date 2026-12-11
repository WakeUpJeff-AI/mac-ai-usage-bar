import Foundation
import CoreServices
import UserNotifications
import ServiceManagement

/// The few switches this app has. Stored in the app's own preferences; kept in memory in demo mode.
enum Settings {
    private static var memory: [String: Bool] = [:]
    private static func get(_ key: String) -> Bool {
        Runtime.isLive ? UserDefaults.standard.bool(forKey: key) : (memory[key] ?? false)
    }
    private static func set(_ key: String, _ value: Bool) {
        if Runtime.isLive { UserDefaults.standard.set(value, forKey: key) } else { memory[key] = value }
    }

    static func isEnabled(_ p: ProviderID) -> Bool { !get("hide.\(p.rawValue)") }
    static func setEnabled(_ p: ProviderID, _ on: Bool) { set("hide.\(p.rawValue)", !on) }
    static var notify: Bool {
        get { get("notify") }
        set { set("notify", newValue) }
    }
    static var introShown: Bool {
        get { get("introShown") }
        set { set("introShown", newValue) }
    }
}

/// Holds what is shown, saves it, and decides when to ask for new numbers.
///
/// The app is asleep almost all the time. It asks for new numbers only:
///  1. shortly after you used a tool: the folders where Claude Code and Codex write their session
///     files are watched (the system reports changes in batches every 10 s), and about 20 s after a
///     change that tool is refreshed, at most once every 2 minutes per tool;
///  2. when you open the menu and the numbers are older than 3 minutes;
///  3. every 30 minutes otherwise, so the reset countdowns stay right;
///  4. after "too many requests" (429) it waits as long as the server says, or 5 → 10 → 20 → 40 → 60
///     minutes. The last good numbers stay on screen with their age.
@MainActor
final class UsageStore {
    static let shared = UsageStore()

    private(set) var states: [ProviderID: ProviderState] = [:]
    /// Tools whose folder exists on this Mac.
    private(set) var installed: Set<ProviderID> = []
    var onChange: (() -> Void)?

    // `var` only so the tests can shorten them.
    var activeMinInterval: TimeInterval = 120
    var staleOnOpen: TimeInterval = 180
    var idleInterval: TimeInterval = 30 * 60
    var debounce: TimeInterval = 10
    var watchLatency: TimeInterval = 10

    private var lastFetchAttempt: [ProviderID: Date] = [:]
    private var lastActivity: [ProviderID: Date] = [:]
    private var activityTimers: [ProviderID: DispatchSourceTimer] = [:]
    private var idleTimer: DispatchSourceTimer?
    private var notified: [ProviderID: Int] = [:]
    private var eventStream: FSEventStreamRef?
    private var watchedPaths: [String] = []

    private init() {
        load()
        for p in ProviderID.allCases where states[p] == nil { states[p] = ProviderState() }
    }

    var enabled: Set<ProviderID> { Set(ProviderID.allCases.filter { Settings.isEnabled($0) }) }
    /// Tools that get a ring in the menu bar.
    var visible: [ProviderID] { ProviderID.allCases.filter { installed.contains($0) && Settings.isEnabled($0) } }

    // MARK: lifecycle

    func start() {
        rescan()
        // A timer with a wide leeway: the system may fire it together with other work instead of
        // waking the Mac just for this app.
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + idleInterval, repeating: idleInterval, leeway: .seconds(Int(idleInterval / 6)))
        t.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.rescan()
                self?.refreshAll(reason: "heartbeat")
            }
        }
        t.resume()
        idleTimer = t
        refreshAll(reason: "launch")
    }

    /// A tool counts as installed when its folder in the home folder exists. Nothing is created.
    static func detectInstalled() -> Set<ProviderID> {
        var s = Set<ProviderID>()
        if Paths.isDirectory(Paths.claudeDir) { s.insert(.claude) }
        if Paths.isDirectory(Paths.codexDir) { s.insert(.codex) }
        return s
    }

    /// Looks again at which tools exist. Cheap: four `stat` calls.
    func rescan() {
        let now = Self.detectInstalled()
        let changed = now != installed
        installed = now
        let paths = [Paths.claudeProjects, Paths.codexSessions].filter { Paths.isDirectory($0) }.map(\.path)
        if paths != watchedPaths { startWatching(paths) }
        if changed { onChange?() }
    }

    // MARK: asking for new numbers

    func refreshAll(reason: String, force: Bool = false) {
        for p in visible { refresh(p, reason: reason, force: force) }
    }

    func refreshIfStale(reason: String) {
        let now = Date()
        for p in visible {
            let age = states[p]?.snapshot.map { now.timeIntervalSince($0.fetchedAt) } ?? .infinity
            if age > staleOnOpen { refresh(p, reason: reason) }
        }
    }

    /// - force: the user asked. Skips every waiting time.
    /// - ignoreCooldown: skips only the waiting time after an error, not the 2-minute spacing.
    func refresh(_ p: ProviderID, reason: String, force: Bool = false, ignoreCooldown: Bool = false) {
        guard visible.contains(p) else { return }
        var st = states[p] ?? ProviderState()
        let now = Date()
        if st.isFetching { return }
        if !force {
            if !ignoreCooldown, let until = st.nextAllowedFetch, until > now { return }
            if let last = lastFetchAttempt[p], now.timeIntervalSince(last) < activeMinInterval, st.snapshot != nil || st.lastError != nil { return }
        }
        lastFetchAttempt[p] = now
        st.isFetching = true
        states[p] = st
        onChange?()
        Task.detached(priority: .utility) {
            let result: Result<ProviderSnapshot, FetchError>
            do {
                switch p {
                case .claude: result = .success(try await ClaudeProvider.fetch())
                case .codex: result = .success(try await CodexProvider.fetch())
                }
            } catch let e as FetchError {
                result = .failure(e)
            } catch {
                result = .failure(.network(error.localizedDescription))
            }
            await MainActor.run { UsageStore.shared.apply(p, result, reason: reason) }
        }
    }

    private func apply(_ p: ProviderID, _ result: Result<ProviderSnapshot, FetchError>, reason: String) {
        let before = states[p] ?? ProviderState()
        let after = before.applying(result)
        states[p] = after
        switch result {
        case .success(let snap):
            let head = snap.headline.percent.map { String(format: "%.0f%%", $0) } ?? "-"
            Log.info("\(p.rawValue) ok (\(reason)): \(head) via \(snap.source.rawValue)")
            maybeNotify(p, snap)
        case .failure(let err):
            // Log a problem once, not every time it repeats.
            if before.lastErrorKind != err.kind || err.kind == "rateLimited" {
                Log.warn("\(p.rawValue) \(err.kind) (\(reason)): \(err.message())")
            }
        }
        save()
        onChange?()
    }

    func setEnabled(_ p: ProviderID, _ on: Bool) {
        Settings.setEnabled(p, on)
        if p == .claude, !on { ClaudeProvider.forgetCachedLogin() }
        onChange?()
        if on { refresh(p, reason: "turned on", force: true) }
    }

    // MARK: notifications (off until the user turns them on)

    /// The notification centre aborts the process when it is not running from an app bundle.
    static var notificationsAvailable: Bool { Runtime.isLive && Bundle.main.bundleIdentifier != nil }

    func setNotify(_ on: Bool) {
        Settings.notify = on
        if on, Self.notificationsAvailable {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                if !granted { Log.warn("notifications are not allowed in System Settings") }
            }
        }
    }

    private func maybeNotify(_ p: ProviderID, _ snap: ProviderSnapshot) {
        guard Settings.notify, Self.notificationsAvailable, let pct = snap.headline.percent else { return }
        let level = pct >= 95 ? 2 : (pct >= 80 ? 1 : 0)
        let prev = notified[p] ?? 0
        guard level > prev else { notified[p] = level; return }
        notified[p] = level
        let c = UNMutableNotificationContent()
        c.title = L("\(p.displayName) 用量 \(Int(pct))%", "\(p.displayName) usage \(Int(pct))%")
        c.body = snap.headline.resetsAt.map {
            L("\(snap.headline.label)额度，\(Formatters.relative(until: $0))后重置", "\(snap.headline.label) limit, resets in \(Formatters.relative(until: $0))")
        } ?? snap.headline.label
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "\(p.rawValue)-\(level)", content: c, trigger: nil))
    }

    // MARK: open at login

    var launchAtLogin: Bool {
        get { Runtime.isLive && Bundle.main.bundleIdentifier != nil && SMAppService.mainApp.status == .enabled }
        set {
            guard Runtime.isLive, Bundle.main.bundleIdentifier != nil else { return }
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { Log.warn("open at login: \(error.localizedDescription)") }
        }
    }

    // MARK: noticing that a tool was used (FSEvents)

    private func startWatching(_ paths: [String]) {
        if let old = eventStream {
            FSEventStreamStop(old); FSEventStreamInvalidate(old); FSEventStreamRelease(old)
            eventStream = nil
        }
        watchedPaths = paths
        guard !paths.isEmpty else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, _, _ in
            guard let info else { return }
            let store = Unmanaged<UsageStore>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
            var hit = Set<ProviderID>()
            for path in paths.prefix(count) {
                if path.contains("/.claude/projects") { hit.insert(.claude) }
                if path.contains("/.codex/sessions") { hit.insert(.codex) }
                if hit.count == ProviderID.allCases.count { break }
            }
            // The stream is scheduled on the main queue, so this already runs on the main thread.
            MainActor.assumeIsolated { for p in hit { store.noteActivity(p) } }
        }
        // Folder-level events, delivered in batches every `watchLatency` seconds: the app wakes a few
        // times a minute while a tool is busy and not at all while nothing happens.
        guard let stream = FSEventStreamCreate(nil, callback, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                               watchLatency, FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)) else {
            Log.warn("could not watch for activity"); return
        }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        FSEventStreamStart(stream)
        eventStream = stream
        Log.info("watching \(paths.count) folder(s) for activity")
    }

    /// Called for every batch of file changes. Does almost nothing unless no refresh is queued yet.
    func noteActivity(_ p: ProviderID) {
        guard visible.contains(p) else { return }
        let now = Date()
        lastActivity[p] = now
        guard activityTimers[p] == nil else { return }
        // Not sooner than `debounce` from now, and not sooner than 2 minutes after the last attempt.
        let sinceLast = lastFetchAttempt[p].map { now.timeIntervalSince($0) } ?? .infinity
        scheduleActivityRefresh(p, after: max(debounce, activeMinInterval - sinceLast), mayWaitAgain: true)
    }

    private func scheduleActivityRefresh(_ p: ProviderID, after delay: TimeInterval, mayWaitAgain: Bool) {
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + delay, leeway: .milliseconds(Int(min(2, delay / 5) * 1000)))
        t.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.activityTimers[p]?.cancel()
                self.activityTimers[p] = nil
                // Something was written a moment ago: give the tool a few seconds to finish, once.
                if mayWaitAgain, let last = self.lastActivity[p], Date().timeIntervalSince(last) < self.debounce {
                    self.scheduleActivityRefresh(p, after: self.debounce, mayWaitAgain: false)
                    return
                }
                self.refresh(p, reason: "activity", ignoreCooldown: self.states[p]?.activityCanRetry ?? false)
            }
        }
        activityTimers[p] = t
        t.resume()
    }

    // MARK: saving the last numbers (no tokens, only what the menu shows)

    private func load() {
        guard Runtime.isLive, let d = try? Data(contentsOf: Paths.stateFile) else { return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        if let s = try? dec.decode([String: ProviderState].self, from: d) {
            for (k, v) in s { if let p = ProviderID(rawValue: k) { states[p] = v } }
        }
    }

    private func save() {
        guard Runtime.isLive else { return }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        let dict = Dictionary(uniqueKeysWithValues: states.map { ($0.key.rawValue, $0.value) })
        guard let d = try? enc.encode(dict) else { return }
        try? FileManager.default.createDirectory(at: Paths.appSupport, withIntermediateDirectories: true)
        try? d.write(to: Paths.stateFile, options: .atomic)
    }
}
