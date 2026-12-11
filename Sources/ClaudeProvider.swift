import Foundation

/// Claude subscription limits, read with the login that Claude Code already keeps on this Mac.
///
/// Strictly read-only:
///  - the login is read from the Keychain item "Claude Code-credentials" (or, if there is none, from
///    `~/.claude/.credentials.json`); it is never written, renewed, rotated or copied to disk;
///  - only the short-lived access token is used, and it is sent to api.anthropic.com and nowhere else;
///  - the refresh token is never used. Renewing a login with it would hand this app a new token pair
///    that Claude Code does not know about and could sign Claude Code out. So when the access token
///    has run out, this app just waits: Claude Code renews its own login the next time it is used.
enum ClaudeProvider {
    static let keychainService = "Claude Code-credentials"
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    /// Same request headers as Claude Code itself sends to this endpoint.
    static let betaHeader = "oauth-2025-04-20"
    static let userAgent = "claude-code/2.1.0"

    struct Creds: Equatable {
        var accessToken: String
        var expiresAt: Date?
        var plan: String?
        func isUsable(now: Date) -> Bool {
            guard let expiresAt else { return true }
            return expiresAt.timeIntervalSince(now) > 60
        }
    }

    enum CredentialRead: Equatable {
        case found(Creds)
        case notFound
        case denied
        /// Something is stored, but not in a shape this app understands.
        case unreadable
    }

    /// Replaced by the tests and by `--demo`.
    static var credentialReader: () -> CredentialRead = readCredentials

    /// Kept in memory only, so the Keychain is not read again until the token runs out.
    private static var cached: Creds?
    static func forgetCachedLogin() { cached = nil }

    static func parseCredentials(_ data: Data) -> Creds? {
        guard let root = JSON.object(data),
              let o = root["claudeAiOauth"] as? [String: Any],
              let token = o["accessToken"] as? String, !token.isEmpty
        else { return nil }
        return Creds(accessToken: token, expiresAt: JSON.date(o["expiresAt"]), plan: o["subscriptionType"] as? String)
    }

    static func readCredentials() -> CredentialRead {
        switch Keychain.read(service: keychainService) {
        case .found(let data):
            if let c = parseCredentials(data) { return .found(c) }
            return .unreadable
        case .denied:
            return .denied
        case .failed(let status):
            Log.warn("claude: keychain read failed (\(status))")
        case .notFound:
            break
        }
        // Claude Code falls back to this file when it cannot use the Keychain.
        guard let data = try? Data(contentsOf: Paths.claudeCredentialsFile) else { return .notFound }
        if let c = parseCredentials(data) { return .found(c) }
        return .unreadable
    }

    private static var expiredError: FetchError {
        .loginExpired(L("Claude Code 的登录过期了。打开一次 Claude Code 就会恢复",
                        "The Claude Code login has expired. Open Claude Code once and this recovers"))
    }

    private static func login(now: Date) throws -> Creds {
        if let c = cached, c.isUsable(now: now) { return c }
        cached = nil
        switch credentialReader() {
        case .found(let c):
            guard c.isUsable(now: now) else { throw expiredError }
            cached = c
            return c
        case .denied:
            throw FetchError.keychainDenied
        case .notFound:
            throw FetchError.notLoggedIn(L("没找到 Claude Code 的订阅登录。请在终端运行 claude 并登录",
                                           "No Claude Code subscription login found. Run claude in Terminal and sign in"))
        case .unreadable:
            throw FetchError.notLoggedIn(L("没找到 Claude 订阅登录（用 API key 登录的 Claude Code 查不了订阅用量）",
                                           "No Claude subscription login found (an API key login has no subscription usage)"))
        }
    }

    static func fetch(now: Date = Date()) async throws -> ProviderSnapshot {
        let hadCached = cached != nil
        var creds = try login(now: now)
        var r = try await request(token: creds.accessToken)
        if r.status == 401, hadCached {
            // Claude Code may have signed in again since we last looked. Read once more, try once more.
            cached = nil
            let fresh = try login(now: now)
            if fresh.accessToken != creds.accessToken {
                creds = fresh
                r = try await request(token: creds.accessToken)
            }
        }
        switch r.status {
        case 200:
            break
        case 401:
            cached = nil
            throw expiredError
        case 403:
            throw FetchError.http(403, L("这个登录没有查看用量的权限", "this login may not read usage"))
        case 429:
            throw FetchError.rateLimited(retryAfter: HTTP.retryAfter(r.headers, now: now))
        default:
            throw FetchError.http(r.status, String(data: r.data.prefix(200), encoding: .utf8) ?? "")
        }
        guard let j = JSON.object(r.data) else { throw FetchError.invalid("usage") }
        var snap = parse(j, now: now)
        if let plan = creds.plan, !plan.isEmpty { snap.note = L("套餐：\(plan)", "Plan: \(plan)") }
        return snap
    }

    private static func request(token: String) async throws -> HTTP.Response {
        var req = URLRequest(url: usageURL)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(betaHeader, forHTTPHeaderField: "anthropic-beta")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return try await HTTP.send(req)
    }

    static func weeklyLabel(_ name: String) -> String { L("\(name) 本周", "\(name) weekly") }

    static func parse(_ j: [String: Any], now: Date = Date()) -> ProviderSnapshot {
        func window(_ key: String, _ kind: RowKind, _ label: String) -> UsageRow? {
            guard let w = j[key] as? [String: Any] else { return nil }
            return UsageRow(kind: kind, label: label, percent: JSON.double(w["utilization"]), resetsAt: JSON.date(w["resets_at"]), detail: nil)
        }
        var rows: [UsageRow] = []
        if let r = window("five_hour", .session, L("5 小时", "5-hour")) { rows.append(r) }
        let weekly = window("seven_day", .weekly, L("本周", "Weekly"))
        if let weekly { rows.append(weekly) }

        // Weekly limits for single models: older flat keys, then the newer `limits` list.
        var seen = Set<String>()
        if let r = window("seven_day_opus", .model, weeklyLabel("Opus")) { rows.append(r); seen.insert("opus") }
        if let r = window("seven_day_sonnet", .model, weeklyLabel("Sonnet")) { rows.append(r); seen.insert("sonnet") }
        let skip: Set<String> = ["seven_day_opus", "seven_day_sonnet", "seven_day_oauth_apps"]
        for k in j.keys.sorted() where k.hasPrefix("seven_day_") && !skip.contains(k) {
            guard let w = j[k] as? [String: Any], let pct = JSON.double(w["utilization"]) else { continue }
            let name = k.replacingOccurrences(of: "seven_day_", with: "").replacingOccurrences(of: "_", with: " ").capitalized
            if seen.insert(name.lowercased()).inserted {
                rows.append(UsageRow(kind: .model, label: weeklyLabel(name), percent: pct, resetsAt: JSON.date(w["resets_at"]), detail: nil))
            }
        }
        if let limits = j["limits"] as? [[String: Any]] {
            for l in limits {
                guard let pct = JSON.double(l["percent"]) ?? JSON.double(l["utilization"]) else { continue }
                if let active = l["is_active"] as? Bool, !active { continue }
                let model = (l["scope"] as? [String: Any])?["model"] as? [String: Any]
                let name = (model?["display_name"] as? String) ?? (model?["id"] as? String) ?? (l["kind"] as? String) ?? L("限额", "Limit")
                guard seen.insert(name.lowercased()).inserted else { continue }
                let group = (l["group"] as? String) ?? "weekly"
                let label = group.contains("week") ? weeklyLabel(name) : "\(name) \(group)"
                rows.append(UsageRow(kind: .model, label: label, percent: pct, resetsAt: JSON.date(l["resets_at"]), detail: nil))
            }
        }
        if let extra = j["extra_usage"] as? [String: Any], (extra["is_enabled"] as? Bool) == true {
            let used = JSON.double(extra["used_credits"]) ?? 0
            let limit = JSON.double(extra["monthly_limit"])
            let detail = limit.map { "\(Formatters.money(used)) / \(Formatters.money($0))" } ?? Formatters.money(used)
            rows.append(UsageRow(kind: .extra, label: L("额外用量", "Extra usage"), percent: JSON.double(extra["utilization"]), resetsAt: nil, detail: detail))
        }
        let headline = weekly ?? rows.first
            ?? UsageRow(kind: .weekly, label: L("本周", "Weekly"), percent: nil, resetsAt: nil, detail: L("无数据", "no data"))
        return ProviderSnapshot(provider: .claude, rows: rows, headline: headline, fetchedAt: now, source: .api, note: nil)
    }
}
