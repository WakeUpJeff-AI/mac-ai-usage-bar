import Foundation

/// Codex (ChatGPT subscription) limits.
///
/// Strictly read-only:
///  - the login is read from `~/.codex/auth.json`; that file is never written and the login is never renewed here;
///  - the access token is sent to chatgpt.com and nowhere else;
///  - when the login has run out or the request fails, the numbers come from the newest session log that
///    Codex itself writes under `~/.codex/sessions` (only the last part of that file is read, and nothing
///    from it leaves this Mac).
enum CodexProvider {
    static let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    static let userAgent = "AIUsageBar"
    /// How much of the end of a session log is looked at.
    static let tailBytes: UInt64 = 256 * 1024

    struct Auth: Equatable {
        var accessToken: String
        var accountID: String?
        var expiresAt: Date?
    }

    enum AuthRead: Equatable {
        case found(Auth)
        case notFound
        /// The file is there but holds no ChatGPT login (for example an API key login).
        case unreadable
    }

    /// Replaced by the tests and by `--demo`.
    static var authReader: () -> AuthRead = readAuth

    static func parseAuth(_ data: Data) -> Auth? {
        guard let j = JSON.object(data),
              let t = j["tokens"] as? [String: Any],
              let token = t["access_token"] as? String, !token.isEmpty
        else { return nil }
        return Auth(accessToken: token, accountID: t["account_id"] as? String, expiresAt: jwtExpiry(token))
    }

    /// The expiry time written inside a JWT, if the token is one. Nothing is verified; this only avoids
    /// sending a token that is already known to be out of date.
    static func jwtExpiry(_ token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let d = Data(base64Encoded: b64), let j = JSON.object(d), let exp = JSON.double(j["exp"]) else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    static func readAuth() -> AuthRead {
        guard let data = try? Data(contentsOf: Paths.codexAuth) else { return .notFound }
        if let a = parseAuth(data) { return .found(a) }
        return .unreadable
    }

    private static var expiredError: FetchError {
        .loginExpired(L("Codex 的登录过期了。运行一次 Codex 就会恢复", "The Codex login has expired. Run Codex once and this recovers"))
    }

    static func fetch(now: Date = Date()) async throws -> ProviderSnapshot {
        let auth: Auth
        switch authReader() {
        case .found(let a):
            auth = a
        case .notFound, .unreadable:
            if let local = readLocal(now: now) { return local }
            throw FetchError.notLoggedIn(L("没找到 Codex 的 ChatGPT 登录。请运行 codex 并用 ChatGPT 账号登录",
                                           "No ChatGPT login for Codex found. Run codex and sign in with ChatGPT"))
        }
        if let exp = auth.expiresAt, exp.timeIntervalSince(now) <= 60 {
            // Known to be out of date: do not send it. Codex renews it the next time it runs.
            if let local = readLocal(now: now) { return local }
            throw expiredError
        }
        var req = URLRequest(url: usageURL)
        req.setValue("Bearer \(auth.accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let a = auth.accountID { req.setValue(a, forHTTPHeaderField: "ChatGPT-Account-Id") }
        let r: HTTP.Response
        do { r = try await HTTP.send(req) } catch let e as FetchError {
            if case .network = e, let local = readLocal(now: now) { return local }
            throw e
        }
        switch r.status {
        case 200:
            guard let j = JSON.object(r.data) else { throw FetchError.invalid("usage") }
            return parseAPI(j, now: now)
        case 401, 403:
            if let local = readLocal(now: now) { return local }
            throw expiredError
        case 429:
            // Always back off, even if the local log could fill in: do not keep knocking on a busy server.
            throw FetchError.rateLimited(retryAfter: HTTP.retryAfter(r.headers, now: now))
        default:
            if let local = readLocal(now: now) { return local }
            throw FetchError.http(r.status, String(data: r.data.prefix(200), encoding: .utf8) ?? "")
        }
    }

    // MARK: parsing

    private static func windowRow(_ w: [String: Any]?, eventTime: Date? = nil, fallbackLabel: String) -> UsageRow? {
        guard let w, let pct = JSON.double(w["used_percent"]) else { return nil }
        let secs = JSON.double(w["limit_window_seconds"]) ?? (JSON.double(w["window_minutes"]).map { $0 * 60 }) ?? 0
        let kind: RowKind
        let label: String
        switch Int(secs) {
        case 0: kind = .other; label = fallbackLabel
        case ..<(6 * 3600): kind = .session; label = L("5 小时", "5-hour")
        case ..<(2 * 86400): kind = .other; label = L("\(Int(secs / 3600)) 小时", "\(Int(secs / 3600))-hour")
        case (6 * 86400)...: kind = .weekly; label = L("本周", "Weekly")
        default: kind = .other; label = L("\(Int(secs / 86400)) 天", "\(Int(secs / 86400))-day")
        }
        var resets = JSON.date(w["reset_at"]) ?? JSON.date(w["resets_at"])
        if resets == nil, let s = JSON.double(w["resets_in_seconds"]) ?? JSON.double(w["reset_after_seconds"]) {
            resets = (eventTime ?? Date()).addingTimeInterval(s)
        }
        return UsageRow(kind: kind, label: label, percent: pct, resetsAt: resets, detail: nil)
    }

    private static func assemble(primary: UsageRow?, secondary: UsageRow?, credits: [String: Any]?, plan: String?,
                                 fetchedAt: Date, source: SnapshotSource) -> ProviderSnapshot {
        // Short window first, long one second, whatever the server calls them.
        var rows = [primary, secondary].compactMap { $0 }.sorted { ($0.kind == .session ? 0 : 1) < ($1.kind == .session ? 0 : 1) }
        if let bal = JSON.double(credits?["balance"]) {
            rows.append(UsageRow(kind: .credits, label: L("Credits 余额", "Credits left"), percent: nil, resetsAt: nil, detail: String(format: "%.0f", bal)))
        }
        let headline = rows.first(where: { $0.kind == .weekly }) ?? rows.first
            ?? UsageRow(kind: .weekly, label: L("本周", "Weekly"), percent: nil, resetsAt: nil, detail: L("无数据", "no data"))
        return ProviderSnapshot(provider: .codex, rows: rows, headline: headline, fetchedAt: fetchedAt, source: source,
                                note: plan.map { L("套餐：\($0)", "Plan: \($0)") })
    }

    static func parseAPI(_ j: [String: Any], now: Date = Date()) -> ProviderSnapshot {
        let rl = j["rate_limit"] as? [String: Any]
        return assemble(primary: windowRow(rl?["primary_window"] as? [String: Any], eventTime: now, fallbackLabel: L("主窗口", "Primary")),
                        secondary: windowRow(rl?["secondary_window"] as? [String: Any], eventTime: now, fallbackLabel: L("次窗口", "Secondary")),
                        credits: j["credits"] as? [String: Any], plan: j["plan_type"] as? String,
                        fetchedAt: now, source: .api)
    }

    // MARK: local session log (fallback)

    /// Newest `*.jsonl` under `sessions/YYYY/MM/DD`.
    static func newestSessionFile(in sessions: URL = Paths.codexSessions) -> URL? {
        let fm = FileManager.default
        func newestNumberedDir(_ u: URL) -> URL? {
            (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil))?
                .filter { Int($0.lastPathComponent) != nil }
                .max { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
        }
        guard let y = newestNumberedDir(sessions), let m = newestNumberedDir(y), let d = newestNumberedDir(m),
              let files = try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return nil }
        func modified(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return files.filter { $0.pathExtension == "jsonl" }.max { modified($0) < modified($1) }
    }

    /// The newest `token_count` event in the last `tailBytes` of a session log.
    static func lastRateLimits(inTailOf file: URL) -> (limits: [String: Any], at: Date?)? {
        guard let h = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size - min(size, tailBytes))
        guard let data = try? h.readToEnd(), !data.isEmpty else { return nil }
        let needle = Data("\"token_count\"".utf8)
        var end = data.endIndex
        // Walk backwards from the end, one matching line at a time.
        while let hit = data.range(of: needle, options: .backwards, in: data.startIndex..<end) {
            let lineStart = data[data.startIndex..<hit.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
            let lineEnd = data[hit.upperBound..<data.endIndex].firstIndex(of: 0x0A) ?? data.endIndex
            if let j = JSON.object(data.subdata(in: lineStart..<lineEnd)),
               let p = j["payload"] as? [String: Any], (p["type"] as? String) == "token_count",
               let rl = p["rate_limits"] as? [String: Any] {
                return (rl, JSON.date(j["timestamp"]))
            }
            if lineStart == data.startIndex { break }
            end = lineStart
        }
        return nil
    }

    static func readLocal(now: Date = Date(), sessions: URL = Paths.codexSessions) -> ProviderSnapshot? {
        guard let file = newestSessionFile(in: sessions), let found = lastRateLimits(inTailOf: file) else { return nil }
        let rl = found.limits
        let primary = windowRow(rl["primary"] as? [String: Any], eventTime: found.at, fallbackLabel: L("主窗口", "Primary"))
        let secondary = windowRow(rl["secondary"] as? [String: Any], eventTime: found.at, fallbackLabel: L("次窗口", "Secondary"))
        guard primary != nil || secondary != nil else { return nil }
        return assemble(primary: primary, secondary: secondary, credits: rl["credits"] as? [String: Any], plan: rl["plan_type"] as? String,
                        fetchedAt: found.at ?? now, source: .localLog)
    }
}
