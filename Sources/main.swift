import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let view = StatusBarView(frame: NSRect(x: 0, y: 0, width: StatusBarView.width(count: 1), height: 22))
    private let menuController = MenuController()
    private var ringCount = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Runtime.isLive, !Settings.introShown {
            guard showIntro() else { NSApp.terminate(nil); return }
            Settings.introShown = true
        }
        statusItem = NSStatusBar.system.statusItem(withLength: StatusBarView.width(count: 1))
        if let button = statusItem.button {
            view.frame = button.bounds
            view.autoresizingMask = [.width, .height]
            button.addSubview(view)
            button.setAccessibilityLabel("AI Usage Bar")
        }
        statusItem.menu = menuController.menu
        menuController.onAction = { [weak self] id in self?.handle(id) }

        let store = UsageStore.shared
        store.onChange = { [weak self] in self?.sync() }
        Log.info("launched \(appVersion)")
        store.start()
        sync()
    }

    /// Brings the menu bar item in line with the store. Redraws only if something visible changed.
    private func sync() {
        let store = UsageStore.shared
        let visible = store.visible
        let n = max(1, visible.count)
        if n != ringCount {
            ringCount = n
            statusItem.length = StatusBarView.width(count: n)
        }
        view.update(Gauge.make(states: store.states, visible: visible))
        if menuController.isOpen { menuController.rebuild() }
    }

    /// Shown once, before anything is read, so the macOS Keychain question does not come as a surprise.
    private func showIntro() -> Bool {
        let a = NSAlert()
        a.messageText = L("AI Usage Bar 会读取什么", "What AI Usage Bar reads")
        a.informativeText = L("""
            为了显示用量，它会读取这台 Mac 上已有的登录信息。只读：不修改、不续期、不另存。

            • Claude：钥匙串里的「Claude Code-credentials」，只发给 api.anthropic.com。
            • Codex：~/.codex/auth.json，只发给 chatgpt.com。

            点「开始」后，macOS 会问是否允许访问钥匙串。输入这台 Mac 的登录密码，点「始终允许」，以后就不再问。点「拒绝」也行，只是看不到 Claude 的用量。

            这不是 Anthropic 或 OpenAI 的官方工具。它用的不是公开接口，随时可能失效。
            """, """
            To show your usage, this app reads logins that already exist on this Mac. Read-only: it never changes, renews or stores them.

            • Claude: the Keychain item "Claude Code-credentials", sent only to api.anthropic.com.
            • Codex: ~/.codex/auth.json, sent only to chatgpt.com.

            After you click Start, macOS asks whether to allow Keychain access. Enter your Mac login password and choose Always Allow to stop it asking again. Deny is fine too; you just won't see Claude usage.

            This is not an official Anthropic or OpenAI tool. It uses interfaces that are not public and may stop working at any time.
            """)
        a.addButton(withTitle: L("开始", "Start"))
        a.addButton(withTitle: L("退出", "Quit"))
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }

    private func handle(_ id: String) {
        let store = UsageStore.shared
        switch id {
        case "refresh":
            store.rescan()
            store.refreshAll(reason: "manual", force: true)
        case "show.claude": store.setEnabled(.claude, !Settings.isEnabled(.claude))
        case "show.codex": store.setEnabled(.codex, !Settings.isEnabled(.codex))
        case "notify": store.setNotify(!Settings.notify)
        case "login": store.launchAtLogin.toggle()
        case "log":
            if Runtime.isLive { NSWorkspace.shared.open(Paths.logFile) }
        case "about":
            if let u = URL(string: projectURL) { NSWorkspace.shared.open(u) }
        case "quit": NSApp.terminate(nil)
        default: break
        }
    }
}

// MARK: command line

func argValue(_ name: String) -> String? {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: name), i + 1 < args.count, !args[i + 1].hasPrefix("--") else { return nil }
    return args[i + 1]
}
let args = CommandLine.arguments

if args.contains("--version") {
    print("AI Usage Bar \(appVersion)")
    exit(0)
}
if args.contains("--help") || args.contains("-h") {
    print("""
        AI Usage Bar \(appVersion)
          (no arguments)               run the menu bar app
          --preview <out.png>          draw the menu with made-up numbers and exit
          --demo                       run the menu bar app with made-up numbers (reads no login, no network)
        Options for --preview and --demo:
          --scenario <name>            \(Demo.scenarios.joined(separator: " | "))
          --lang zh|en                 language (default: system language)
          --dark                       dark picture (--preview only)
          --seconds <n>                quit after n seconds (--demo only)
        """)
    exit(0)
}
if let lang = argValue("--lang") { useChinese = lang.hasPrefix("zh") }
let scenario = argValue("--scenario") ?? "normal"

if let out = argValue("--preview") {
    Runtime.mode = .offline
    let ok = MainActor.assumeIsolated { () -> Bool in
        _ = NSApplication.shared
        return Preview.render(to: out, scenario: scenario, dark: args.contains("--dark"))
    }
    if !ok { FileHandle.standardError.write(Data("could not write \(out)\n".utf8)) }
    exit(ok ? 0 : 1)
}

if args.contains("--demo") {
    Demo.installStubs(scenario: scenario)
    // A throw-away pretend home folder, so the real one is not even looked at.
    let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()).appendingPathComponent("ai-usage-bar-demo-\(getpid())", isDirectory: true)
    let fm = FileManager.default
    if scenario != "codex-only", scenario != "none" { try? fm.createDirectory(at: home.appendingPathComponent(".claude/projects"), withIntermediateDirectories: true) }
    if scenario != "claude-only", scenario != "none" { try? fm.createDirectory(at: home.appendingPathComponent(".codex/sessions"), withIntermediateDirectories: true) }
    try? fm.createDirectory(at: home, withIntermediateDirectories: true)
    Runtime.homeOverride = home
    FileHandle.standardError.write(Data("demo mode: made-up numbers, pretend home folder \(home.path)\n".utf8))
    if let s = argValue("--seconds").flatMap(Double.init) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s) {
            try? fm.removeItem(at: home)
            exit(0)
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
