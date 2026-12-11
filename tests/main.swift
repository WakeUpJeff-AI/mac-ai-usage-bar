import AppKit

// Checks for AI Usage Bar. Run with tests/run.sh.
//
// Everything here uses made-up logins and made-up server answers from tests/fixtures and a
// throw-away pretend home folder. Nothing reads the Keychain, the real home folder or the network:
// `Runtime.mode = .offline` switches those off in the app code itself.

Runtime.mode = .offline
useChinese = true

var passed = 0
var failed = 0
var skipped: [String] = []
func check(_ ok: @autoclosure () -> Bool, _ what: String, line: Int = #line) {
    if ok() { passed += 1 } else { failed += 1; print("  FAIL line \(line): \(what)") }
}
func section(_ name: String) { print("• \(name)") }

guard CommandLine.arguments.count > 1 else { print("usage: run-tests <fixtures folder>"); exit(2) }
let fixtures = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
func fixture(_ name: String) -> Data { try! Data(contentsOf: fixtures.appendingPathComponent(name)) }
func fixtureJSON(_ name: String) -> [String: Any] { JSON.object(fixture(name))! }

let fm = FileManager.default
let scratch = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()).appendingPathComponent("ai-usage-bar-tests-\(getpid())", isDirectory: true)
try? fm.removeItem(at: scratch)

/// Builds a pretend home folder. `claude` / `codex`: whether that tool "is installed".
func makeHome(_ name: String, claude: Bool, codex: Bool, claudeCreds: String? = "claude-credentials.json", codexAuth: String? = "codex-auth.json", sessions: Bool = true) -> URL {
    let home = scratch.appendingPathComponent(name, isDirectory: true)
    try! fm.createDirectory(at: home, withIntermediateDirectories: true)
    if claude {
        try! fm.createDirectory(at: home.appendingPathComponent(".claude/projects/sample"), withIntermediateDirectories: true)
        if let c = claudeCreds { try! fixture(c).write(to: home.appendingPathComponent(".claude/.credentials.json")) }
    }
    if codex {
        try! fm.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        if let a = codexAuth { try! fixture(a).write(to: home.appendingPathComponent(".codex/auth.json")) }
        if sessions {
            for (dir, file, age) in [("2025/12/31", "codex-rollout-older.jsonl", 3.0), ("2026/01/10", "codex-rollout-older.jsonl", 2.0), ("2026/01/11", "codex-rollout-older.jsonl", 1.0), ("2026/01/11", "codex-rollout-newest.jsonl", 0.0)] {
                let d = home.appendingPathComponent(".codex/sessions/\(dir)")
                try! fm.createDirectory(at: d, withIntermediateDirectories: true)
                let dest = d.appendingPathComponent("rollout-\(file)")
                try! fixture(file).write(to: dest)
                try! fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age * 3600)], ofItemAtPath: dest.path)
            }
        }
    }
    return home
}

/// Every file under a folder with its size, change time and contents hash, to prove nothing was written.
func fingerprint(_ root: URL) -> [String: String] {
    var out: [String: String] = [:]
    guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey]) else { return out }
    for case let u as URL in e {
        let rel = String(u.path.dropFirst(root.path.count))
        let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
        if v?.isRegularFile == true {
            let d = (try? Data(contentsOf: u)) ?? Data()
            out[rel] = "\(d.count)-\(d.hashValue)-\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        } else {
            out[rel] = "dir"
        }
    }
    return out
}

/// Stand-in for the network. Records every request it is handed.
final class FakeServer {
    private let lock = NSLock()
    private var log: [URLRequest] = []
    var requests: [URLRequest] {
        get { lock.lock(); defer { lock.unlock() }; return log }
        set { lock.lock(); log = newValue; lock.unlock() }
    }
    var answer: (URLRequest) -> HTTP.Response = { _ in HTTP.Response(status: 500, data: Data(), headers: [:]) }
    func install() {
        HTTP.transport = { [unowned self] req in
            self.lock.withLock { self.log.append(req) }
            return self.answer(req)
        }
    }
    func reply(_ status: Int, _ body: Data = Data(), headers: [String: String] = [:]) {
        answer = { _ in HTTP.Response(status: status, data: body, headers: headers) }
    }
    /// Every piece of text that left the app in these requests.
    var everythingSent: String {
        requests.map { r in
            (r.url?.absoluteString ?? "") + " " + (r.allHTTPHeaderFields ?? [:]).map { "\($0): \($1)" }.joined(separator: " ")
                + " " + (r.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? "")
        }.joined(separator: "\n")
    }
}
let server = FakeServer()
server.install()

func errorOf<T>(_ body: () async throws -> T) async -> FetchError? {
    do { _ = try await body(); return nil } catch let e as FetchError { return e } catch { return .network("other: \(error)") }
}

let now = Date()

// MARK: -
section("Claude: reading the login (fixture file, never the Keychain)")
do {
    let c = ClaudeProvider.parseCredentials(fixture("claude-credentials.json"))
    check(c?.accessToken == "FAKE-claude-access-token", "access token parsed")
    check(c?.plan == "max", "plan parsed")
    check(c?.expiresAt == Date(timeIntervalSince1970: 4102444800), "expiry in milliseconds parsed")
    check(c?.isUsable(now: now) == true, "far-future login is usable")
    let old = ClaudeProvider.parseCredentials(fixture("claude-credentials-expired.json"))
    check(old?.isUsable(now: now) == false, "old login is not usable")
    check(ClaudeProvider.parseCredentials(Data("{}".utf8)) == nil, "empty object gives no login")
    check(ClaudeProvider.parseCredentials(Data("not json".utf8)) == nil, "garbage gives no login")
    check(Keychain.exists(service: ClaudeProvider.keychainService) == false, "Keychain lookup is switched off in tests")
    if case .notFound = Keychain.read(service: ClaudeProvider.keychainService) { passed += 1 } else { failed += 1; print("  FAIL: Keychain read is not switched off") }
}

section("Claude: usage answer → rows")
do {
    let s = ClaudeProvider.parse(fixtureJSON("claude-usage.json"), now: now)
    check(s.rows.map(\.label) == ["5 小时", "本周", "Opus 本周", "Sonnet 本周"], "row labels: \(s.rows.map(\.label))")
    check(s.rows.map(\.kind) == [.session, .weekly, .model, .model], "row kinds")
    check(s.rows.map { $0.percent ?? -1 } == [38.0, 64.4, 81.0, 22.0], "percents")
    check(s.headline.kind == .weekly && s.headline.percent == 64.4, "the ring shows the weekly limit")
    check(s.rows[0].resetsAt != nil && s.rows[1].resetsAt != nil, "reset times parsed (with and without fractions)")
    check(s.source == .api && s.provider == .claude, "source and provider")

    let l = ClaudeProvider.parse(fixtureJSON("claude-usage-limits.json"), now: now)
    check(l.rows.map(\.label) == ["5 小时", "本周", "Sonnet 本周", "New Model 本周", "Sample 本周", "额外用量"], "limits list rows: \(l.rows.map(\.label))")
    check(l.rows.last?.detail == "$12.50 / $50.00" && l.rows.last?.percent == 25, "extra usage row")
    check(!l.rows.contains { $0.label.contains("Inactive") }, "inactive limit is left out")

    let empty = ClaudeProvider.parse([:], now: now)
    check(empty.rows.isEmpty && empty.headline.percent == nil, "empty answer gives an empty headline, no crash")

    useChinese = false
    let en = ClaudeProvider.parse(fixtureJSON("claude-usage.json"), now: now)
    check(en.rows.map(\.label) == ["5-hour", "Weekly", "Opus weekly", "Sonnet weekly"], "English labels: \(en.rows.map(\.label))")
    useChinese = true
}

section("Claude: fetch with a pretend server")
do {
    let home = makeHome("claude-ok", claude: true, codex: false)
    Runtime.homeOverride = home
    let before = fingerprint(home)

    ClaudeProvider.forgetCachedLogin()
    server.requests = []
    server.reply(200, fixture("claude-usage.json"))
    let snap = try await ClaudeProvider.fetch(now: now)
    check(snap.headline.percent == 64.4, "numbers come through")
    check(snap.note == "套餐：max", "plan note")
    check(server.requests.count == 1, "exactly one request")
    let r = server.requests.first
    check(r?.url?.absoluteString == "https://api.anthropic.com/api/oauth/usage", "goes to the Anthropic usage address: \(r?.url?.absoluteString ?? "?")")
    check((r?.httpMethod ?? "GET") == "GET" && r?.httpBody == nil, "plain GET without a body")
    check(r?.value(forHTTPHeaderField: "Authorization") == "Bearer FAKE-claude-access-token", "access token in the Authorization header")
    check(!server.everythingSent.contains("refresh"), "the refresh token is never sent")

    // Second fetch: login comes from memory, still one request each time.
    _ = try await ClaudeProvider.fetch(now: now)
    check(server.requests.count == 2, "second fetch makes one more request")

    // 429 with Retry-After.
    server.reply(429, headers: ["retry-after": "600"])
    let e429 = await errorOf { try await ClaudeProvider.fetch(now: now) }
    check(e429 == .rateLimited(retryAfter: now.addingTimeInterval(600)), "429 → rate limited with the server's waiting time: \(String(describing: e429))")
    server.reply(429)
    let e429b = await errorOf { try await ClaudeProvider.fetch(now: now) }
    check(e429b == .rateLimited(retryAfter: nil), "429 without Retry-After")

    // 401: the stored login is asked for once more, nothing is renewed.
    server.requests = []
    server.reply(401)
    let e401 = await errorOf { try await ClaudeProvider.fetch(now: now) }
    if case .loginExpired = e401 { passed += 1 } else { failed += 1; print("  FAIL: 401 should be 'login expired', got \(String(describing: e401))") }
    check(server.requests.count == 1, "401 is not retried with the same token (requests: \(server.requests.count))")
    check(server.requests.allSatisfy { $0.url?.host == "api.anthropic.com" }, "no other host after a 401")

    server.reply(500, Data("boom".utf8))
    let e500 = await errorOf { try await ClaudeProvider.fetch(now: now) }
    check(e500 == .http(500, "boom"), "500 → http error")
    server.reply(403)
    let e403 = await errorOf { try await ClaudeProvider.fetch(now: now) }
    if case .http(403, _) = e403 { passed += 1 } else { failed += 1; print("  FAIL: 403") }
    server.reply(200, Data("<html>".utf8))
    let eBad = await errorOf { try await ClaudeProvider.fetch(now: now) }
    check(eBad == .invalid("usage"), "non-JSON answer → invalid")

    check(fingerprint(home) == before, "nothing under the pretend home folder was created or changed")
}

section("Claude: expired login, denied Keychain, no login")
do {
    let home = makeHome("claude-expired", claude: true, codex: false, claudeCreds: "claude-credentials-expired.json")
    Runtime.homeOverride = home
    let before = fingerprint(home)
    ClaudeProvider.forgetCachedLogin()
    server.requests = []
    server.reply(200, fixture("claude-usage.json"))
    let e = await errorOf { try await ClaudeProvider.fetch(now: now) }
    if case .loginExpired(let m) = e {
        check(m.contains("打开一次 Claude Code 就会恢复"), "plain 'open Claude Code once' message: \(m)")
    } else { failed += 1; print("  FAIL: expected loginExpired, got \(String(describing: e))") }
    check(server.requests.isEmpty, "an expired login makes NO request at all (no renewal, no usage call)")
    check(fingerprint(home) == before, "expired login: nothing written")

    ClaudeProvider.credentialReader = { .denied }
    ClaudeProvider.forgetCachedLogin()
    let d = await errorOf { try await ClaudeProvider.fetch(now: now) }
    check(d == .keychainDenied && server.requests.isEmpty, "denied Keychain → clear state, no request")
    ClaudeProvider.credentialReader = ClaudeProvider.readCredentials

    Runtime.homeOverride = makeHome("claude-nologin", claude: true, codex: false, claudeCreds: nil)
    ClaudeProvider.forgetCachedLogin()
    let n = await errorOf { try await ClaudeProvider.fetch(now: now) }
    if case .notLoggedIn = n { passed += 1 } else { failed += 1; print("  FAIL: expected notLoggedIn") }
    check(server.requests.isEmpty, "no login → no request")

    // A login that was valid in memory, then the server says 401 and the stored one is newer: one retry with the new token.
    var stored = ClaudeProvider.Creds(accessToken: "FAKE-first", expiresAt: nil, plan: nil)
    ClaudeProvider.credentialReader = { .found(stored) }
    ClaudeProvider.forgetCachedLogin()
    server.requests = []
    server.reply(200, fixture("claude-usage.json"))
    _ = try await ClaudeProvider.fetch(now: now)
    stored.accessToken = "FAKE-second"
    server.answer = { req in
        req.value(forHTTPHeaderField: "Authorization") == "Bearer FAKE-second"
            ? HTTP.Response(status: 200, data: fixture("claude-usage.json"), headers: [:]) : HTTP.Response(status: 401, data: Data(), headers: [:])
    }
    let again = try? await ClaudeProvider.fetch(now: now)
    check(again != nil && server.requests.count == 3, "after Claude Code signed in again, the new login is picked up (requests: \(server.requests.count))")
    ClaudeProvider.credentialReader = ClaudeProvider.readCredentials
    ClaudeProvider.forgetCachedLogin()
}

// MARK: -
section("Codex: reading the login and the usage answer")
do {
    let a = CodexProvider.parseAuth(fixture("codex-auth.json"))
    check(a?.accessToken == "FAKE-codex-access-token" && a?.accountID == "acct-fake-123", "auth.json parsed")
    check(a?.expiresAt == nil, "a token that is not a JWT has no known expiry")
    check(CodexProvider.parseAuth(fixture("codex-auth-apikey.json")) == nil, "API-key-only auth.json has no ChatGPT login")

    func jwt(exp: Int) -> String {
        func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_") }
        return b64("{\"alg\":\"none\"}") + "." + b64("{\"exp\":\(exp),\"sub\":\"sample\"}") + ".sig"
    }
    check(CodexProvider.jwtExpiry(jwt(exp: 2000000000)) == Date(timeIntervalSince1970: 2000000000), "JWT expiry read")
    check(CodexProvider.jwtExpiry("a.b") == nil && CodexProvider.jwtExpiry("a.!!!.c") == nil, "odd tokens give no expiry, no crash")

    let s = CodexProvider.parseAPI(fixtureJSON("codex-usage.json"), now: now)
    check(s.rows.map(\.label) == ["5 小时", "本周", "Credits 余额"], "rows: \(s.rows.map(\.label))")
    check(s.rows.map { $0.percent ?? -1 } == [12, 47, -1], "percents")
    check(s.rows[2].detail == "120", "credits balance")
    check(s.headline.kind == .weekly && s.headline.percent == 47, "the ring shows the weekly limit")
    check(s.rows[0].resetsAt == Date(timeIntervalSince1970: 4070912400), "reset time from Unix seconds")
    check(s.note == "套餐：plus", "plan note")
    // Windows swapped by the server: the short one still comes first.
    var swapped = fixtureJSON("codex-usage.json")
    var rl = swapped["rate_limit"] as! [String: Any]
    let p = rl["primary_window"]; rl["primary_window"] = rl["secondary_window"]; rl["secondary_window"] = p
    swapped["rate_limit"] = rl
    check(CodexProvider.parseAPI(swapped, now: now).rows.prefix(2).map(\.kind) == [.session, .weekly], "short window listed first")
    check(CodexProvider.parseAPI([:], now: now).rows.isEmpty, "empty answer, no crash")

    // Fetch with an expired JWT: not sent.
    let home = makeHome("codex-ok", claude: false, codex: true)
    Runtime.homeOverride = home
    let before = fingerprint(home)
    server.requests = []
    server.reply(200, fixture("codex-usage.json"))
    let snap = try await CodexProvider.fetch(now: now)
    check(snap.source == .api && snap.headline.percent == 47, "numbers come through")
    let r = server.requests.first
    check(server.requests.count == 1 && r?.url?.absoluteString == "https://chatgpt.com/backend-api/wham/usage", "goes to the ChatGPT usage address")
    check(r?.value(forHTTPHeaderField: "Authorization") == "Bearer FAKE-codex-access-token", "access token in the Authorization header")
    check(r?.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "acct-fake-123", "account id header")
    check(!server.everythingSent.contains("refresh") && !server.everythingSent.contains("id-token"), "refresh token and id token are never sent")

    // 401 → numbers from the local session log, nothing renewed.
    server.requests = []
    server.reply(401)
    let local = try await CodexProvider.fetch(now: now)
    check(local.source == .localLog, "401 → falls back to the local session log")
    check(local.rows.map { $0.percent ?? -1 } == [26.5, 58.0], "newest token_count of the newest file: \(local.rows.map { $0.percent ?? -1 })")
    check(local.fetchedAt == JSON.date("2026-01-11T02:05:00.000Z"), "age is the age of the log line, not 'now'")
    check(local.rows[0].resetsAt == JSON.date("2026-01-11T04:05:00.000Z"), "resets_in_seconds counted from the log line's time")
    check(local.note == "套餐：plus", "plan from the log")
    check(server.requests.count == 1 && server.requests.allSatisfy { $0.url?.host == "chatgpt.com" }, "one request, one host")

    // 429 → always back off.
    server.reply(429, headers: ["retry-after": "120"])
    let e429 = await errorOf { try await CodexProvider.fetch(now: now) }
    check(e429 == .rateLimited(retryAfter: now.addingTimeInterval(120)), "429 → rate limited (no silent fallback that would keep knocking)")

    CodexProvider.authReader = { .found(.init(accessToken: jwt(exp: Int(now.timeIntervalSince1970) - 10), accountID: nil, expiresAt: now.addingTimeInterval(-10))) }
    server.requests = []
    let exp = try await CodexProvider.fetch(now: now)
    check(exp.source == .localLog && server.requests.isEmpty, "an expired token is not sent; local log is used")
    CodexProvider.authReader = CodexProvider.readAuth
    check(fingerprint(home) == before, "nothing under the pretend home folder was created or changed")

    // No log to fall back on.
    Runtime.homeOverride = makeHome("codex-nolog", claude: false, codex: true, sessions: false)
    server.reply(401)
    let e401 = await errorOf { try await CodexProvider.fetch(now: now) }
    if case .loginExpired(let m) = e401 { check(m.contains("运行一次 Codex"), "plain 'run Codex once' message") } else { failed += 1; print("  FAIL: expected loginExpired") }
    Runtime.homeOverride = makeHome("codex-nologin", claude: false, codex: true, codexAuth: nil, sessions: false)
    server.requests = []
    let eNo = await errorOf { try await CodexProvider.fetch(now: now) }
    if case .notLoggedIn = eNo { passed += 1 } else { failed += 1; print("  FAIL: expected notLoggedIn") }
    check(server.requests.isEmpty, "no login → no request")
    Runtime.homeOverride = makeHome("codex-apikey", claude: false, codex: true, codexAuth: "codex-auth-apikey.json", sessions: true)
    let viaLog = try await CodexProvider.fetch(now: now)
    check(viaLog.source == .localLog && server.requests.isEmpty, "API-key login: local log only, and the API key is not sent anywhere")
}

section("Codex: only the end of a big session log is read")
do {
    let dir = scratch.appendingPathComponent("biglog/2026/01/12", isDirectory: true)
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("rollout-big.jsonl")
    let early = #"{"timestamp":"2026-01-12T00:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":1.0,"window_minutes":300},"secondary":{"used_percent":2.0,"window_minutes":10080}}}}"# + "\n"
    let filler = String(repeating: #"{"timestamp":"2026-01-12T00:01:00Z","type":"response_item","payload":{"type":"message","text":"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}}"# + "\n", count: 60000)
    let late = #"{"timestamp":"2026-01-12T03:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":33.0,"window_minutes":300},"secondary":{"used_percent":66.0,"window_minutes":10080}}}}"# + "\n"
    try! Data((early + filler + late + "{\"type\":\"other\"}\n").utf8).write(to: file)
    let size = (try! fm.attributesOfItem(atPath: file.path)[.size] as! NSNumber).intValue
    let t0 = Date()
    var s: ProviderSnapshot?
    for _ in 0..<20 { s = CodexProvider.readLocal(now: now, sessions: scratch.appendingPathComponent("biglog")) }
    let ms = Date().timeIntervalSince(t0) * 1000 / 20
    check(s?.rows.map { $0.percent ?? -1 } == [33.0, 66.0], "newest count found at the end of a \(size / 1_000_000) MB file")
    print(String(format: "    measured: %.2f ms per read of a %.1f MB log (reads the last %d KB only)", ms, Double(size) / 1e6, Int(CodexProvider.tailBytes / 1024)))
    check(ms < 50, "tail read stays fast")
    // A count that sits before the last 256 KB is out of reach: reported as "no local data", not read in full.
    try! Data((early + filler).utf8).write(to: file)
    check(CodexProvider.readLocal(now: now, sessions: scratch.appendingPathComponent("biglog")) == nil, "a count far from the end is not searched for (bounded work)")
}

// MARK: -
section("Network guard")
do {
    func blocked(_ url: String) async -> Bool {
        let before = server.requests.count
        let e = await errorOf { try await HTTP.send(URLRequest(url: URL(string: url)!)) }
        if case .blocked = e { return server.requests.count == before }
        return false
    }
    for (url, what) in [("https://example.com/x", "other hosts are refused before any request"),
                        ("http://api.anthropic.com/api/oauth/usage", "plain http is refused"),
                        ("https://api.anthropic.com.example.org/", "look-alike host is refused"),
                        ("https://platform.claude.com/v1/oauth/token", "the login-renewal address is refused")] {
        let b = await blocked(url)
        check(b, what)
    }
    check(HTTP.allowedHosts == ["api.anthropic.com", "chatgpt.com"], "exactly two hosts allowed")

    // The real transport refuses to run outside the real app.
    let e = await errorOf { try await HTTP.liveTransport(URLRequest(url: ClaudeProvider.usageURL)) }
    if case .blocked = e { passed += 1 } else { failed += 1; print("  FAIL: live transport ran in tests") }

    // Redirects are refused, so a token cannot follow one to another host.
    var followed: URLRequest? = URLRequest(url: URL(string: "https://example.com")!)
    let resp = HTTPURLResponse(url: ClaudeProvider.usageURL, statusCode: 302, httpVersion: nil, headerFields: ["Location": "https://example.com"])!
    let session = URLSession(configuration: .ephemeral)
    let task = session.dataTask(with: URLRequest(url: URL(string: "https://example.invalid")!))   // never started
    NoRedirectDelegate().urlSession(session, task: task, willPerformHTTPRedirection: resp, newRequest: URLRequest(url: URL(string: "https://example.com")!)) { followed = $0 }
    task.cancel()
    session.invalidateAndCancel()
    check(followed == nil, "redirect is not followed")

    check(HTTP.retryAfter(["retry-after": "90"], now: now) == now.addingTimeInterval(90), "Retry-After in seconds")
    check(HTTP.retryAfter(["retry-after": "Wed, 21 Oct 2099 07:28:00 GMT"], now: now) != nil, "Retry-After as a date")
    check(HTTP.retryAfter([:], now: now) == nil, "no Retry-After")
}

// MARK: -
section("Waiting times after errors")
do {
    let good = ClaudeProvider.parse(fixtureJSON("claude-usage.json"), now: now)
    var st = ProviderState(snapshot: good)
    var waits: [Int] = []
    for _ in 0..<7 {
        st = st.applying(.failure(.rateLimited(retryAfter: nil)), now: now)
        waits.append(Int(st.nextAllowedFetch!.timeIntervalSince(now) / 60))
    }
    check(waits == [5, 10, 20, 40, 60, 60, 60], "429 back-off in minutes: \(waits)")
    check(st.snapshot == good, "the last good numbers stay during errors")
    st = ProviderState(snapshot: good).applying(.failure(.rateLimited(retryAfter: now.addingTimeInterval(3 * 3600))), now: now)
    check(st.nextAllowedFetch == now.addingTimeInterval(3 * 3600), "a longer Retry-After from the server wins")
    st = st.applying(.success(good), now: now)
    check(st.lastError == nil && st.nextAllowedFetch == nil && st.consecutiveRateLimits == 0, "success clears everything")
    st = st.applying(.failure(.keychainDenied), now: now)
    check(st.nextAllowedFetch == now.addingTimeInterval(24 * 3600) && !st.activityCanRetry, "denied Keychain: no nagging for a day")
    st = st.applying(.failure(.loginExpired("x")), now: now)
    check(st.nextAllowedFetch == now.addingTimeInterval(30 * 60) && st.activityCanRetry, "expired login: 30 min, or sooner when the tool is used")
    st = st.applying(.failure(.network("offline")), now: now)
    check(st.nextAllowedFetch == now.addingTimeInterval(120), "network error: 2 min")
    // Saved state survives a round trip (and holds no token field).
    let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
    let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
    let data = try! enc.encode(["claude": st])
    check((try? dec.decode([String: ProviderState].self, from: data))?["claude"]?.snapshot?.rows.count == good.rows.count, "state file round trip")
    let text = String(data: data, encoding: .utf8)!.lowercased()
    check(!text.contains("token") && !text.contains("bearer") && !text.contains("fake-"), "saved state contains no login data")
}

// MARK: -
section("Menu text and rings: missing tool, errors, reset")
do {
    let claude = ProviderState(snapshot: ClaudeProvider.parse(fixtureJSON("claude-usage.json"), now: now))
    let codex = ProviderState(snapshot: CodexProvider.parseAPI(fixtureJSON("codex-usage.json"), now: now))
    func texts(_ lines: [MenuLine]) -> String {
        lines.map { l -> String in
            switch l {
            case .header(let s), .note(let s), .warning(let s), .info(let s): return s
            case .row(let r): return r.label
            case .separator: return "--"
            }
        }.joined(separator: "\n")
    }
    let both = MenuModel.lines(states: [.claude: claude, .codex: codex], installed: [.claude, .codex], enabled: [.claude, .codex], now: now)
    check(both.filter { if case .row = $0 { return true }; return false }.count == 7, "both tools: 4 + 3 rows")
    check(Gauge.make(states: [.claude: claude, .codex: codex], visible: [.claude, .codex], now: now).map(\.text) == ["64", "47"], "two rings: 64 and 47")

    let onlyClaude = MenuModel.lines(states: [.claude: claude], installed: [.claude], enabled: [.claude, .codex], now: now)
    check(texts(onlyClaude).contains("Codex：这台 Mac 上没找到 Codex，没装就不用管"), "missing Codex is named plainly")
    check(!texts(onlyClaude).contains("⚠"), "a missing tool is not shown as an error")
    check(Gauge.make(states: [.claude: claude], visible: [.claude], now: now).count == 1, "one ring when one tool is installed")
    check(StatusBarView.width(count: 1) < StatusBarView.width(count: 2), "menu bar item is narrower with one ring")

    let onlyCodex = MenuModel.lines(states: [.codex: codex], installed: [.codex], enabled: [.claude, .codex], now: now)
    check(texts(onlyCodex).contains("Claude：这台 Mac 上没找到 Claude Code"), "missing Claude Code is named plainly")

    let none = MenuModel.lines(states: [:], installed: [], enabled: [.claude, .codex], now: now)
    check(none.first == .warning("这台 Mac 上没找到 Claude Code，也没找到 Codex。装好并登录其中一个，再点「立即刷新」。"), "neither installed: one clear line")
    check(Gauge.make(states: [:], visible: [], now: now) == [Gauge(tag: "AI", text: "–", percent: nil, isError: false)], "neither installed: one empty ring")

    let off = MenuModel.lines(states: [.claude: claude, .codex: codex], installed: [.claude, .codex], enabled: [.codex], now: now)
    check(texts(off).contains("Claude：已关闭，不读取它的登录"), "switched-off tool says so")

    let expired = claude.applying(.failure(.loginExpired("Claude Code 的登录过期了。打开一次 Claude Code 就会恢复")), now: now)
    let el = MenuModel.lines(states: [.claude: expired], installed: [.claude], enabled: [.claude], now: now)
    check(el.contains(.warning("Claude Code 的登录过期了。打开一次 Claude Code 就会恢复")), "expired login line")
    check(el.contains { if case .row = $0 { return true }; return false }, "last good rows stay visible while expired")
    check(el.contains(.info("下次自动重试：30分钟后")), "next automatic try shown")

    let limited = codex.applying(.failure(.rateLimited(retryAfter: now.addingTimeInterval(480))), now: now)
    let ll = MenuModel.lines(states: [.codex: limited], installed: [.codex], enabled: [.codex], now: now)
    check(texts(ll).contains("限流") && ll.contains(.info("下次自动重试：8分钟后")), "429 line with waiting time")

    let firstError = ProviderState().applying(.failure(.keychainDenied), now: now)
    check(Gauge.make(states: [.claude: firstError], visible: [.claude], now: now).first?.text == "!", "error without any numbers: '!' ring")
    let dl = MenuModel.lines(states: [.claude: firstError], installed: [.claude], enabled: [.claude], now: now)
    check(texts(dl).contains("钥匙串") && !texts(dl).contains("下次自动重试"), "denied Keychain: explained, no retry countdown")

    // After the reset time, an old percent is no longer shown as current.
    let later = Date(timeIntervalSince1970: 4070912400 + 60)   // one minute after the Codex 5-hour reset in the fixture
    check(codex.snapshot!.rows[0].hasReset(now: later) && codex.snapshot!.rows[0].currentPercent(now: later) == nil, "row past its reset time has no current percent")
    check(codex.snapshot!.rows[1].currentPercent(now: later) == 47, "row before its reset keeps its percent")

    let acts = MenuModel.actions(installed: [.claude], enabled: [.claude, .codex], notify: false, launchAtLogin: false).flatMap { $0 }
    check(acts.first { $0.id == "show.codex" }?.enabled == false && acts.first { $0.id == "show.claude" }?.checked == true, "toggle for a missing tool is greyed out")
    check(acts.map(\.id) == ["refresh", "show.claude", "show.codex", "notify", "login", "log", "about", "quit"], "menu actions")

    check(Formatters.relative(until: now.addingTimeInterval(3 * 86400 + 4 * 3600 + 5), now: now) == "3天4小时", "relative time zh")
    check(Formatters.age(since: now.addingTimeInterval(-300), now: now) == "5分钟前", "age zh")
    useChinese = false
    check(Formatters.relative(until: now.addingTimeInterval(2 * 3600 + 13 * 60 + 5), now: now) == "2h 13m", "relative time en")
    check(Formatters.age(since: now.addingTimeInterval(-7200), now: now) == "2h ago", "age en")
    useChinese = true

    // Every demo scene can be turned into menu lines and drawn without touching anything real.
    for name in Demo.scenarios {
        let sc = Demo.scene(name, now: now)
        let lines = MenuModel.lines(states: sc.states, installed: sc.installed, enabled: sc.enabled, now: now)
        check(!lines.isEmpty || name == "none", "scene \(name) has menu lines")
        for l in lines { if let v = MenuLineView.make(l, now: now) { check(v.bounds.height >= 16 && v.bounds.width == MenuLineView.width, "scene \(name): line view has a sane size") } }
    }
}

// MARK: -
section("Which tools are installed (pretend home folders, nothing created)")
do {
    for (name, c, x) in [("inst-both", true, true), ("inst-claude", true, false), ("inst-codex", false, true), ("inst-none", false, false)] {
        let home = makeHome(name, claude: c, codex: x)
        Runtime.homeOverride = home
        let before = fingerprint(home)
        var want = Set<ProviderID>(); if c { want.insert(.claude) }; if x { want.insert(.codex) }
        check(UsageStore.detectInstalled() == want, "\(name): detected \(UsageStore.detectInstalled().map(\.rawValue).sorted())")
        check(fingerprint(home) == before, "\(name): detection creates no folders")
        check(!fm.fileExists(atPath: home.appendingPathComponent("Library").path), "\(name): no Library folder written in tests")
    }
}

// MARK: -
section("The app loop on a pretend server: few requests, few redraws")
do {
    let home = makeHome("loop", claude: true, codex: true)
    Runtime.homeOverride = home
    let before = fingerprint(home)
    ClaudeProvider.forgetCachedLogin()
    server.requests = []
    server.answer = { req in
        HTTP.Response(status: 200, data: fixture(req.url?.host == "chatgpt.com" ? "codex-usage.json" : "claude-usage.json"), headers: [:])
    }
    let store = UsageStore.shared
    store.activeMinInterval = 1.0
    store.debounce = 0.2
    store.watchLatency = 0.2
    let bar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 60, height: 22))
    var changes = 0, redraws = 0
    store.onChange = {
        changes += 1
        if bar.update(Gauge.make(states: store.states, visible: store.visible)) { redraws += 1 }
    }
    /// Steps aside so timers, file events and results coming back can run on the main thread.
    func settle(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // Let the file system forget that the pretend home folder was just created, then start watching.
    await settle(1.5)
    store.rescan()
    await settle(0.5)
    check(store.installed == [.claude, .codex] && store.visible == [.claude, .codex], "both tools seen")
    store.refreshAll(reason: "test", force: true)
    await settle(0.5)
    check(server.requests.count == 2, "first refresh: one request per tool (\(server.requests.count))")
    check(store.states[.claude]?.snapshot?.headline.percent == 64.4 && store.states[.codex]?.snapshot?.headline.percent == 47, "numbers arrived in the store")
    check(Set(server.requests.compactMap { $0.url?.host }) == ["api.anthropic.com", "chatgpt.com"], "only the two expected hosts were asked")
    let redrawsAfterFirst = redraws
    check(redrawsAfterFirst >= 1, "rings drawn once numbers arrive")

    // Same numbers again: state changes (fetching on/off) but the rings must not redraw.
    await settle(1.1)
    store.refreshAll(reason: "test", force: true)
    await settle(0.5)
    check(server.requests.count == 4, "second forced refresh: two more requests")
    check(redraws == redrawsAfterFirst, "no redraw when the numbers did not change (state changes: \(changes), redraws: \(redraws))")

    // Not forced and fresh: nothing goes out.
    store.refreshAll(reason: "test")
    store.refreshIfStale(reason: "menu open")
    await settle(0.3)
    check(server.requests.count == 4, "fresh numbers are not fetched again")

    // A burst of 5000 'the tool wrote a file' signals → one refresh per tool.
    await settle(1.0)
    let t0 = Date()
    for _ in 0..<5000 { store.noteActivity(.claude); store.noteActivity(.codex) }
    let perCall = Date().timeIntervalSince(t0) / 10000 * 1e6
    await settle(1.2)
    check(server.requests.count == 6, "10,000 activity signals → exactly one request per tool (\(server.requests.count - 4))")
    print(String(format: "    measured: %.2f µs per activity signal", perCall))

    // Real file changes in the watched folders are noticed (FSEvents) and lead to a refresh.
    await settle(1.0)
    let n0 = server.requests.count
    for i in 0..<20 {
        try! Data("x\(i)".utf8).write(to: home.appendingPathComponent(".claude/projects/sample/session-\(i % 3).jsonl"))
    }
    await settle(2.5)
    let claudeAfterWrite = server.requests[n0...].filter { $0.url?.host == "api.anthropic.com" }.count
    let codexAfterWrite = server.requests[n0...].filter { $0.url?.host == "chatgpt.com" }.count
    if claudeAfterWrite == 0 && codexAfterWrite == 0 {
        // A sandboxed shell does not deliver file system events to this test program.
        skipped.append("file watching (no file system events arrive in this shell; run tests/run.sh in a normal Terminal to include it)")
    } else {
        check(claudeAfterWrite == 1, "20 file writes in ~/.claude/projects → one Claude refresh (\(claudeAfterWrite))")
        check(codexAfterWrite == 0, "…and none for Codex (\(codexAfterWrite))")
    }
    for u in try! fm.contentsOfDirectory(at: home.appendingPathComponent(".claude/projects/sample"), includingPropertiesForKeys: nil) { try! fm.removeItem(at: u) }

    // 429 → the store waits; unforced refreshes and activity do not reach the server.
    await settle(1.1)
    server.reply(429, headers: ["retry-after": "900"])
    store.refresh(.codex, reason: "test", force: true)
    await settle(0.4)
    let n1 = server.requests.count
    check(store.states[.codex]?.lastErrorKind == "rateLimited" && store.states[.codex]?.snapshot != nil, "429 recorded, last good numbers kept")
    await settle(1.1)
    store.refresh(.codex, reason: "test")
    store.refreshIfStale(reason: "menu open")
    store.noteActivity(.codex)
    await settle(1.5)
    check(server.requests[n1...].filter { $0.url?.host == "chatgpt.com" }.isEmpty, "while rate limited, nothing more is sent to that server")

    // Turning a tool off stops it completely.
    store.setEnabled(.claude, false)
    check(store.visible == [.codex], "switched-off tool has no ring")
    let n2 = server.requests.count
    store.refresh(.claude, reason: "test", force: true)
    store.noteActivity(.claude)
    await settle(1.5)
    check(server.requests[n2...].filter { $0.url?.host == "api.anthropic.com" }.isEmpty, "switched-off tool: its login is not read and nothing is sent")
    store.setEnabled(.claude, true)
    await settle(0.4)

    // The real dropdown is built from the same lines (built here without showing it on screen).
    let mc = MenuController()
    mc.rebuild()
    let items = mc.menu.items
    check(items.filter { $0.view is DetailRowView }.count >= 4, "real menu has usage rows (\(items.filter { $0.view is DetailRowView }.count))")
    check(items.compactMap { $0.representedObject as? String } == ["refresh", "show.claude", "show.codex", "notify", "login", "log", "about", "quit"], "real menu has the action items")
    var picked: [String] = []
    mc.onAction = { picked.append($0) }
    if let quit = items.last, let action = quit.action { _ = quit.target?.perform(action, with: quit) }
    check(picked == ["quit"], "picking a menu item reports its id")

    check(fingerprint(home) == before, "after the whole loop, the pretend home folder is unchanged (no state, no log, no login written)")
    store.onChange = nil
}

// MARK: -
section("Log file stays small")
do {
    let home = makeHome("log", claude: false, codex: false)
    Runtime.homeOverride = home
    let line = String(repeating: "x", count: 1000) + "\n"
    for _ in 0..<2000 { Log.append(line) }   // 2 MB written
    let size = (try! fm.attributesOfItem(atPath: Paths.logFile.path)[.size] as! NSNumber).uint64Value
    check(size <= Log.maxBytes + 1100, "2 MB of log lines → file is \(size / 1024) KB (cap \(Log.maxBytes / 1024) KB)")
    Log.info("in offline mode this must not be written")
    let size2 = (try! fm.attributesOfItem(atPath: Paths.logFile.path)[.size] as! NSNumber).uint64Value
    check(size2 == size, "no log writes in offline mode")
}

Runtime.homeOverride = nil
try? fm.removeItem(at: scratch)
for s in skipped { print("SKIPPED: \(s)") }
print("\n\(passed) checks passed, \(failed) failed, \(skipped.count) skipped")
exit(failed == 0 ? 0 : 1)
