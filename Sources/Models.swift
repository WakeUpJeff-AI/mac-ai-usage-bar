import Foundation

enum ProviderID: String, Codable, CaseIterable {
    case claude, codex

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        }
    }

    /// Two letters drawn under the ring in the menu bar.
    var tag: String {
        switch self {
        case .claude: return "CL"
        case .codex: return "CX"
        }
    }

    /// The command line tool whose login this app reads.
    var toolName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        }
    }
}

enum RowKind: String, Codable {
    case session    // the short window (about 5 hours)
    case weekly     // the 7-day window
    case model      // a weekly limit for one model
    case extra      // paid extra usage
    case credits
    case other
}

/// One limit, for example "5 小时" or "本周".
struct UsageRow: Codable, Equatable {
    var kind: RowKind
    var label: String
    /// 0...100 used. nil when unknown.
    var percent: Double?
    var resetsAt: Date?
    /// Text for the right-hand side when a percent alone is not enough.
    var detail: String?

    /// The reset time has passed, so the stored percent describes a window that is already over.
    func hasReset(now: Date) -> Bool {
        guard let resetsAt else { return false }
        return resetsAt <= now
    }

    /// What may be shown as "used right now".
    func currentPercent(now: Date) -> Double? { hasReset(now: now) ? nil : percent }
}

enum SnapshotSource: String, Codable {
    case api        // the vendor's usage endpoint
    case localLog   // Codex's own session log on this Mac
}

struct ProviderSnapshot: Codable, Equatable {
    var provider: ProviderID
    var rows: [UsageRow]
    /// The row shown as the ring in the menu bar.
    var headline: UsageRow
    var fetchedAt: Date
    var source: SnapshotSource
    var note: String?
}

enum FetchError: Error, Equatable {
    /// The tool is there but no usable login was found.
    case notLoggedIn(String)
    /// The login exists but has run out. The tool renews it by itself the next time it is used; this app never does.
    case loginExpired(String)
    /// The user answered "Deny" to the macOS Keychain question.
    case keychainDenied
    case rateLimited(retryAfter: Date?)
    case http(Int, String)
    case invalid(String)
    case network(String)
    case blocked(String)

    /// Stored with the state so the app knows how to treat the error after a restart.
    var kind: String {
        switch self {
        case .notLoggedIn: return "notLoggedIn"
        case .loginExpired: return "loginExpired"
        case .keychainDenied: return "keychainDenied"
        case .rateLimited: return "rateLimited"
        case .http: return "http"
        case .invalid: return "invalid"
        case .network: return "network"
        case .blocked: return "blocked"
        }
    }

    func message(now: Date = Date()) -> String {
        switch self {
        case .notLoggedIn(let m), .loginExpired(let m): return m
        case .keychainDenied:
            return L("你没有允许读取钥匙串，所以看不到 Claude 的用量。想看的话点「立即刷新」，在系统弹窗里点「始终允许」",
                     "Keychain access was not allowed, so Claude usage cannot be shown. Click Refresh Now and choose Always Allow")
        case .rateLimited:
            // The menu adds a live "next try in …" line, so no time is baked in here.
            return L("查询太频繁，被服务器限流了。会自动等一会儿再试", "Rate limited by the server. Will wait and try again")
        case .http(let code, let body):
            let short = body.replacingOccurrences(of: "\n", with: " ").prefix(80)
            return L("服务器返回错误 \(code) \(short)", "Server answered \(code) \(short)")
        case .invalid(let m): return L("返回的数据看不懂（\(m)）。接口可能改了，请更新本工具", "Unexpected answer (\(m)). The interface may have changed; please update this app")
        case .network(let m): return L("网络错误：\(m)", "Network error: \(m)")
        case .blocked(let m): return L("已拦截：\(m)", "Blocked: \(m)")
        }
    }
}

/// What the UI shows for one tool: the last good numbers plus the current problem, if any.
struct ProviderState: Codable, Equatable {
    var snapshot: ProviderSnapshot?
    var lastError: String?
    var lastErrorKind: String?
    var lastErrorAt: Date?
    var nextAllowedFetch: Date?
    var consecutiveRateLimits: Int = 0
    var isFetching: Bool = false

    enum CodingKeys: String, CodingKey {
        case snapshot, lastError, lastErrorKind, lastErrorAt, nextAllowedFetch, consecutiveRateLimits
    }

    /// Using the tool is exactly what fixes these two, so fresh activity may cut the waiting time short.
    var activityCanRetry: Bool { lastErrorKind == "loginExpired" || lastErrorKind == "notLoggedIn" }

    /// Folds one fetch result into the state. The last good numbers always stay.
    func applying(_ result: Result<ProviderSnapshot, FetchError>, now: Date = Date()) -> ProviderState {
        var st = self
        st.isFetching = false
        switch result {
        case .success(let snap):
            st.snapshot = snap
            st.lastError = nil
            st.lastErrorKind = nil
            st.lastErrorAt = nil
            st.nextAllowedFetch = nil
            st.consecutiveRateLimits = 0
        case .failure(let err):
            st.lastError = err.message(now: now)
            st.lastErrorKind = err.kind
            st.lastErrorAt = now
            let wait: TimeInterval
            switch err {
            case .rateLimited(let retryAfter):
                st.consecutiveRateLimits += 1
                // 5 → 10 → 20 → 40 → 60 minutes, or longer if the server says so.
                let backoff = min(60 * 60, 5 * 60 * pow(2, Double(st.consecutiveRateLimits - 1)))
                let until = max(retryAfter ?? .distantPast, now.addingTimeInterval(backoff))
                st.nextAllowedFetch = until
                return st
            case .keychainDenied: wait = 24 * 3600   // never nag; only "Refresh Now" asks again
            case .loginExpired: wait = 30 * 60
            case .notLoggedIn: wait = 10 * 60
            case .http(let code, _) where code == 403: wait = 30 * 60
            default: wait = 2 * 60
            }
            st.nextAllowedFetch = now.addingTimeInterval(wait)
        }
        return st
    }
}
