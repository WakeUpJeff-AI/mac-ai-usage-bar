import Foundation

/// Made-up numbers for `--preview` (README picture) and `--demo` (the real menu bar UI without any
/// login). Nothing here comes from a real account.
enum Demo {
    static let scenarios = ["normal", "high", "claude-only", "codex-only", "expired", "ratelimited", "loading", "none"]

    private static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f.string(from: d)
    }

    /// Shaped like an answer of the Claude usage endpoint.
    static func claudeJSON(now: Date, high: Bool = false) -> [String: Any] {
        [
            "five_hour": ["utilization": high ? 93 : 38, "resets_at": iso(now.addingTimeInterval(2 * 3600 + 13 * 60))],
            "seven_day": ["utilization": high ? 91 : 64, "resets_at": iso(now.addingTimeInterval(3 * 86400 + 4 * 3600))],
            "seven_day_opus": ["utilization": high ? 97 : 81, "resets_at": iso(now.addingTimeInterval(3 * 86400 + 4 * 3600))],
            "seven_day_sonnet": ["utilization": 22, "resets_at": iso(now.addingTimeInterval(3 * 86400 + 4 * 3600))],
        ]
    }

    /// Shaped like an answer of the Codex usage endpoint.
    static func codexJSON(now: Date, high: Bool = false) -> [String: Any] {
        [
            "plan_type": "plus",
            "rate_limit": [
                "primary_window": ["used_percent": high ? 74 : 12, "limit_window_seconds": 18000, "reset_at": Int(now.timeIntervalSince1970) + 4 * 3600 + 40 * 60],
                "secondary_window": ["used_percent": high ? 78 : 47, "limit_window_seconds": 604800, "reset_at": Int(now.timeIntervalSince1970) + 5 * 86400 + 9 * 3600],
            ],
        ]
    }

    struct Scene {
        var states: [ProviderID: ProviderState] = [:]
        var installed: Set<ProviderID> = [.claude, .codex]
        var enabled: Set<ProviderID> = [.claude, .codex]
    }

    /// A finished picture of the app's state, for `--preview`.
    static func scene(_ name: String, now: Date) -> Scene {
        var claude = ClaudeProvider.parse(claudeJSON(now: now, high: name == "high"), now: now.addingTimeInterval(-4 * 60))
        claude.note = L("套餐：max", "Plan: max")
        let codex = CodexProvider.parseAPI(codexJSON(now: now, high: name == "high"), now: now.addingTimeInterval(-9 * 60))
        var s = Scene()
        s.states[.claude] = ProviderState(snapshot: claude)
        s.states[.codex] = ProviderState(snapshot: codex)
        switch name {
        case "claude-only":
            s.installed = [.claude]; s.states[.codex] = nil
        case "codex-only":
            s.installed = [.codex]; s.states[.claude] = nil
        case "expired":
            var old = claude
            old.fetchedAt = now.addingTimeInterval(-26 * 3600)
            for i in old.rows.indices where old.rows[i].kind == .session { old.rows[i].resetsAt = now.addingTimeInterval(-21 * 3600) }
            s.states[.claude] = ProviderState(snapshot: old)
                .applying(.failure(.loginExpired(L("Claude Code 的登录过期了。打开一次 Claude Code 就会恢复", "The Claude Code login has expired. Open Claude Code once and this recovers"))), now: now.addingTimeInterval(-5 * 60))
        case "ratelimited":
            s.states[.codex] = ProviderState(snapshot: codex)
                .applying(.failure(.rateLimited(retryAfter: now.addingTimeInterval(8 * 60))), now: now.addingTimeInterval(-60))
        case "loading":
            var a = ProviderState(); a.isFetching = true
            s.states[.claude] = a; s.states[.codex] = a
        case "none":
            s.installed = []; s.states = [:]
        default:
            break
        }
        return s
    }

    /// Makes the real app loop run on made-up answers: fake logins, fake server, no Keychain, no network.
    static func installStubs(scenario: String) {
        Runtime.mode = .demo
        let far = Date().addingTimeInterval(365 * 86400)
        ClaudeProvider.credentialReader = {
            scenario == "expired" ? .found(.init(accessToken: "demo", expiresAt: Date().addingTimeInterval(-3600), plan: "max"))
                                  : .found(.init(accessToken: "demo", expiresAt: far, plan: "max"))
        }
        CodexProvider.authReader = { .found(.init(accessToken: "demo", accountID: nil, expiresAt: far)) }
        HTTP.transport = { req in
            let now = Date()
            let host = req.url?.host ?? ""
            if scenario == "ratelimited", host == "chatgpt.com" {
                return HTTP.Response(status: 429, data: Data(), headers: ["retry-after": "480"])
            }
            let body = host == "chatgpt.com" ? codexJSON(now: now, high: scenario == "high") : claudeJSON(now: now, high: scenario == "high")
            return HTTP.Response(status: 200, data: (try? JSONSerialization.data(withJSONObject: body)) ?? Data(), headers: [:])
        }
    }
}
