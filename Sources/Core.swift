import Foundation

// Shared plumbing: language, run mode, paths, log, HTTP, JSON helpers.

let appVersion = "1.0.0"
let appBundleID = "io.github.wakeupjeff-ai.ai-usage-bar"
let projectURL = "https://github.com/WakeUpJeff-AI/mac-ai-usage-bar"

// MARK: language (Chinese on a Chinese system, English everywhere else)

var useChinese = (Locale.preferredLanguages.first ?? "").hasPrefix("zh")
func L(_ zh: String, _ en: String) -> String { useChinese ? zh : en }

// MARK: run mode

enum Runtime {
    enum Mode {
        /// The real app: may read the logins described in the README and call the two usage endpoints.
        case live
        /// `--demo`: the real menu bar UI fed with made-up numbers. No Keychain, no network, no settings, no files written.
        case demo
        /// `--preview` and the test runner: nothing but pure code.
        case offline
    }
    static var mode: Mode = .live
    static var isLive: Bool { mode == .live }
    /// Tests and the demo point this at a throw-away folder so the real home folder is never touched.
    static var homeOverride: URL?
}

// MARK: paths

enum Paths {
    static var home: URL { Runtime.homeOverride ?? FileManager.default.homeDirectoryForCurrentUser }

    // Other apps' files. This app only ever reads them.
    static var claudeDir: URL { home.appendingPathComponent(".claude", isDirectory: true) }
    static var claudeProjects: URL { claudeDir.appendingPathComponent("projects", isDirectory: true) }
    static var claudeCredentialsFile: URL { claudeDir.appendingPathComponent(".credentials.json") }
    static var codexDir: URL { home.appendingPathComponent(".codex", isDirectory: true) }
    static var codexSessions: URL { codexDir.appendingPathComponent("sessions", isDirectory: true) }
    static var codexAuth: URL { codexDir.appendingPathComponent("auth.json") }

    // This app's own files.
    static var appSupport: URL { home.appendingPathComponent("Library/Application Support/\(appBundleID)", isDirectory: true) }
    static var stateFile: URL { appSupport.appendingPathComponent("state.json") }
    static var logFile: URL { home.appendingPathComponent("Library/Logs/ai-usage-bar.log") }

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}

// MARK: log (never contains tokens; capped in size)

enum Log {
    static let maxBytes: UInt64 = 512 * 1024
    private static let queue = DispatchQueue(label: "log", qos: .utility)
    private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()

    static func info(_ s: String) { write("INFO", s) }
    static func warn(_ s: String) { write("WARN", s) }

    private static func write(_ level: String, _ s: String) {
        let line = "\(stamp.string(from: Date())) \(level) \(s)\n"
        switch Runtime.mode {
        case .offline: return
        case .demo: FileHandle.standardError.write(Data(line.utf8))
        case .live: queue.async { append(line) }
        }
    }

    /// Appends one line to the log file. When the file has grown past `maxBytes` it is emptied first.
    static func append(_ line: String) {
        let url = Paths.logFile
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? UInt64, size > maxBytes {
            // Start over instead of growing forever.
            try? Data().write(to: url)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(line.utf8))
        } else {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(line.utf8).write(to: url)
        }
    }
}

// MARK: HTTP (two hosts, no redirects, no cookies, no cache)

/// Refuses every redirect, so a login token can never be forwarded to a host other than the one it was sent to.
final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum HTTP {
    /// The only hosts this app talks to. The Claude token goes to the first, the Codex token to the second.
    static let allowedHosts: Set<String> = ["api.anthropic.com", "chatgpt.com"]

    struct Response {
        let status: Int
        let data: Data
        let headers: [String: String]
    }

    /// Replaced by the tests and by `--demo` so no real request is made there.
    static var transport: (URLRequest) async throws -> Response = liveTransport

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.waitsForConnectivity = false
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.urlCredentialStorage = nil
        return URLSession(configuration: c, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }()

    static func send(_ req: URLRequest) async throws -> Response {
        guard let url = req.url, url.scheme == "https", let host = url.host, allowedHosts.contains(host) else {
            throw FetchError.blocked("host not allowed: \(req.url?.host ?? "?")")
        }
        return try await transport(req)
    }

    static func liveTransport(_ req: URLRequest) async throws -> Response {
        guard Runtime.isLive else { throw FetchError.blocked("network is off in this mode") }
        do {
            let (data, resp) = try await session.data(for: req)
            let http = resp as? HTTPURLResponse
            var headers: [String: String] = [:]
            for (k, v) in http?.allHeaderFields ?? [:] {
                if let k = k as? String, let v = v as? String { headers[k.lowercased()] = v }
            }
            return Response(status: http?.statusCode ?? 0, data: data, headers: headers)
        } catch {
            throw FetchError.network(error.localizedDescription)
        }
    }

    private static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        return f
    }()

    /// `Retry-After` as seconds or as an HTTP date. Header names are expected in lower case.
    static func retryAfter(_ headers: [String: String], now: Date = Date()) -> Date? {
        guard let raw = headers["retry-after"]?.trimmingCharacters(in: .whitespaces) else { return nil }
        if let s = TimeInterval(raw) { return now.addingTimeInterval(s) }
        return httpDate.date(from: raw)
    }
}

// MARK: JSON helpers

enum JSON {
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()

    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// ISO 8601 text, or a Unix time in seconds or milliseconds.
    static func date(_ any: Any?) -> Date? {
        if let s = any as? String {
            if let d = isoFractional.date(from: s) ?? isoPlain.date(from: s) { return d }
            if let n = Double(s) { return date(n) }
            return nil
        }
        // Above 1e11 it cannot be seconds (that would be the year 5138), so it is milliseconds.
        if let n = double(any) { return Date(timeIntervalSince1970: n > 1e11 ? n / 1000 : n) }
        return nil
    }

    static func double(_ any: Any?) -> Double? {
        if any is Bool { return nil }
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String { return Double(s) }
        return nil
    }
}

// MARK: text formatting

enum Formatters {
    /// "3天4小时" / "3d 4h"
    static func relative(until date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(date.timeIntervalSince(now)))
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        if d > 0 { return L("\(d)天\(h)小时", "\(d)d \(h)h") }
        if h > 0 { return L("\(h)小时\(m)分", "\(h)h \(m)m") }
        if m > 0 { return L("\(m)分钟", "\(m)m") }
        return L("\(s)秒", "\(s)s")
    }

    /// "5分钟前" / "5m ago"
    static func age(since date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return L("刚刚", "just now") }
        if s < 3600 { return L("\(s / 60)分钟前", "\(s / 60)m ago") }
        if s < 86400 { return L("\(s / 3600)小时前", "\(s / 3600)h ago") }
        return L("\(s / 86400)天前", "\(s / 86400)d ago")
    }

    static func money(_ v: Double) -> String { String(format: "$%.2f", v) }
}
