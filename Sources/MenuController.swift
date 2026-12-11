import AppKit

// MARK: what the dropdown says (plain data, so it can be tested and drawn for the README picture)

enum MenuLine: Equatable {
    case header(String)
    case row(UsageRow)
    case note(String)
    case warning(String)
    case info(String)
    case separator
}

struct MenuAction: Equatable {
    var id: String
    var title: String
    /// nil = not a checkbox item.
    var checked: Bool?
    var enabled: Bool = true
    var key: String = ""
}

enum MenuModel {
    static func lines(states: [ProviderID: ProviderState], installed: Set<ProviderID>, enabled: Set<ProviderID>, now: Date = Date()) -> [MenuLine] {
        var out: [MenuLine] = []
        if installed.isEmpty {
            out.append(.warning(L("这台 Mac 上没找到 Claude Code，也没找到 Codex。装好并登录其中一个，再点「立即刷新」。",
                                  "Neither Claude Code nor Codex was found on this Mac. Install and sign in to one of them, then click Refresh Now.")))
            out.append(.separator)
        }
        for p in ProviderID.allCases {
            if !installed.contains(p) {
                if !installed.isEmpty {
                    out.append(.info(L("\(p.displayName)：这台 Mac 上没找到 \(p.toolName)，没装就不用管", "\(p.displayName): \(p.toolName) not found on this Mac. Fine if you don't use it")))
                    out.append(.separator)
                }
                continue
            }
            if !enabled.contains(p) {
                out.append(.info(L("\(p.displayName)：已关闭，不读取它的登录", "\(p.displayName): turned off, its login is not read")))
                out.append(.separator)
                continue
            }
            let st = states[p]
            var title = p.displayName
            if let s = st?.snapshot {
                let age = Formatters.age(since: s.fetchedAt, now: now)
                title += "   ·   " + L("\(age)更新", "updated \(age)")
                if s.source == .localLog { title += L("（来自本机 Codex 日志）", " (from the local Codex log)") }
            }
            if st?.isFetching == true { title += "   ⟳" }
            out.append(.header(title))
            if let s = st?.snapshot {
                for r in s.rows { out.append(.row(r)) }
                if let n = s.note { out.append(.note(n)) }
            } else if st?.lastError == nil {
                out.append(.info(st?.isFetching == true ? L("正在读取…", "Loading…") : L("暂无数据", "No data yet")))
            }
            if let e = st?.lastError {
                out.append(.warning(e))
                if let until = st?.nextAllowedFetch, until > now, st?.lastErrorKind != "keychainDenied" {
                    out.append(.info(L("下次自动重试：\(Formatters.relative(until: until, now: now))后", "Next automatic try in \(Formatters.relative(until: until, now: now))")))
                }
            }
            out.append(.separator)
        }
        return out
    }

    static func actions(installed: Set<ProviderID>, enabled: Set<ProviderID>, notify: Bool, launchAtLogin: Bool) -> [[MenuAction]] {
        var toggles: [MenuAction] = ProviderID.allCases.map { p in
            MenuAction(id: "show.\(p.rawValue)", title: L("显示 \(p.displayName)", "Show \(p.displayName)"),
                       checked: installed.contains(p) && enabled.contains(p), enabled: installed.contains(p))
        }
        toggles.append(MenuAction(id: "notify", title: L("用量到 80% 和 95% 时通知我", "Notify Me at 80% and 95%"), checked: notify))
        toggles.append(MenuAction(id: "login", title: L("登录时打开", "Open at Login"), checked: launchAtLogin))
        return [
            [MenuAction(id: "refresh", title: L("立即刷新", "Refresh Now"), key: "r")],
            toggles,
            [MenuAction(id: "log", title: L("打开日志", "Open Log")),
             MenuAction(id: "about", title: L("说明和源码（GitHub）", "Help and Source (GitHub)"))],
            [MenuAction(id: "quit", title: L("退出 AI Usage Bar", "Quit AI Usage Bar"), key: "q")],
        ]
    }
}

// MARK: views used inside the menu

/// One limit: label · bar · percent · time until it resets. Drawn by hand, no subviews.
final class DetailRowView: NSView {
    private let row: UsageRow
    private let now: Date

    init(row: UsageRow, width: CGFloat, now: Date = Date()) {
        self.row = row
        self.now = now
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 22))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let labelStyle = NSMutableParagraphStyle(); labelStyle.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: row.label, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor, .paragraphStyle: labelStyle])
            .draw(in: NSRect(x: 14, y: 3, width: 100, height: 16))

        var text: String
        var color = NSColor.secondaryLabelColor
        if row.hasReset(now: now) {
            text = L("已重置，等新数据", "reset, waiting for data")
        } else if let pct = row.percent {
            let barRect = NSRect(x: 118, y: 8, width: 64, height: 6)
            NSColor.labelColor.withAlphaComponent(0.15).setFill()
            NSBezierPath(roundedRect: barRect, xRadius: 3, yRadius: 3).fill()
            let w = max(2, barRect.width * CGFloat(min(100, max(0, pct)) / 100))
            StatusBarView.color(for: pct).setFill()
            NSBezierPath(roundedRect: NSRect(x: barRect.minX, y: barRect.minY, width: w, height: barRect.height), xRadius: 3, yRadius: 3).fill()

            text = "\(Int(pct.rounded()))%"
            if let r = row.resetsAt {
                text += "  ·  " + L("\(Formatters.relative(until: r, now: now))后重置", "resets in \(Formatters.relative(until: r, now: now))")
            } else if let d = row.detail {
                text = "\(d)  ·  \(text)"
            }
            color = pct >= 90 ? .systemRed : .labelColor
        } else {
            text = row.detail ?? "—"
        }
        let rightStyle = NSMutableParagraphStyle(); rightStyle.alignment = .right; rightStyle.lineBreakMode = .byTruncatingHead
        NSAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: color, .paragraphStyle: rightStyle])
            .draw(in: NSRect(x: 186, y: 3, width: bounds.width - 186 - 14, height: 16))
    }
}

/// A line of text that wraps instead of making the menu wider.
final class TextLineView: NSView {
    enum Style { case header, note, warning, info }
    private let text: NSAttributedString
    private static let inset: CGFloat = 14

    init(_ string: String, style: Style, width: CGFloat) {
        let font: NSFont
        let color: NSColor
        switch style {
        case .header: font = .boldSystemFont(ofSize: 12); color = .secondaryLabelColor
        case .note: font = .systemFont(ofSize: 11); color = .secondaryLabelColor
        case .warning: font = .systemFont(ofSize: 11); color = .systemOrange
        case .info: font = .systemFont(ofSize: 11); color = .secondaryLabelColor
        }
        let shown = style == .warning ? "⚠︎ " + string : string
        text = NSAttributedString(string: shown, attributes: [.font: font, .foregroundColor: color])
        let box = text.boundingRect(with: NSSize(width: width - 2 * Self.inset, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: ceil(box.height) + 6))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        text.draw(with: bounds.insetBy(dx: Self.inset, dy: 3), options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}

enum MenuLineView {
    static let width: CGFloat = 360

    /// nil for a separator.
    static func make(_ line: MenuLine, now: Date = Date()) -> NSView? {
        switch line {
        case .header(let s): return TextLineView(s, style: .header, width: width)
        case .row(let r): return DetailRowView(row: r, width: width, now: now)
        case .note(let s): return TextLineView(s, style: .note, width: width)
        case .warning(let s): return TextLineView(s, style: .warning, width: width)
        case .info(let s): return TextLineView(s, style: .info, width: width)
        case .separator: return nil
        }
    }
}

// MARK: the real menu

@MainActor
final class MenuController: NSObject, NSMenuDelegate {
    let menu = NSMenu()
    private(set) var isOpen = false
    /// Called with the id of the menu item that was picked.
    var onAction: ((String) -> Void)?

    override init() {
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    func menuWillOpen(_ menu: NSMenu) {
        isOpen = true
        UsageStore.shared.rescan()
        UsageStore.shared.refreshIfStale(reason: "menu open")
        rebuild()
    }

    func menuDidClose(_ menu: NSMenu) { isOpen = false }

    func rebuild() {
        menu.removeAllItems()
        let store = UsageStore.shared
        let now = Date()
        for line in MenuModel.lines(states: store.states, installed: store.installed, enabled: store.enabled, now: now) {
            guard let view = MenuLineView.make(line, now: now) else { menu.addItem(.separator()); continue }
            let item = NSMenuItem()
            item.view = view
            item.isEnabled = false
            menu.addItem(item)
        }
        let groups = MenuModel.actions(installed: store.installed, enabled: store.enabled, notify: Settings.notify, launchAtLogin: store.launchAtLogin)
        for (i, group) in groups.enumerated() {
            if i > 0 { menu.addItem(.separator()) }
            for a in group {
                let item = NSMenuItem(title: a.title, action: #selector(picked(_:)), keyEquivalent: a.key)
                item.target = self
                item.representedObject = a.id
                item.isEnabled = a.enabled
                if let c = a.checked { item.state = c ? .on : .off }
                menu.addItem(item)
            }
        }
    }

    @objc private func picked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onAction?(id)
    }
}
