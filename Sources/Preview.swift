import AppKit

/// `--preview out.png`: draws the menu bar rings and the dropdown into a picture, using the same
/// views as the real menu and the made-up numbers from `Demo`. Used for the README image and for
/// checking the different states by eye. Reads no login, no settings, no network.
@MainActor
enum Preview {
    static func render(to path: String, scenario: String, dark: Bool, scale: CGFloat = 2) -> Bool {
        let now = Date()
        let scene = Demo.scene(scenario, now: now)
        let lines = MenuModel.lines(states: scene.states, installed: scene.installed, enabled: scene.enabled, now: now)
        let groups = MenuModel.actions(installed: scene.installed, enabled: scene.enabled, notify: false, launchAtLogin: false)
        let visible = ProviderID.allCases.filter { scene.installed.contains($0) && scene.enabled.contains($0) }

        // Lay the dropdown out from the top.
        enum Item { case view(NSView), separator, action(MenuAction) }
        var items: [Item] = []
        for l in lines { items.append(MenuLineView.make(l, now: now).map { .view($0) } ?? .separator) }
        for (i, g) in groups.enumerated() {
            if i > 0 { items.append(.separator) }
            items.append(contentsOf: g.map { .action($0) })
        }
        func height(_ i: Item) -> CGFloat {
            switch i {
            case .view(let v): return v.bounds.height
            case .separator: return 11
            case .action: return 22
            }
        }
        let panelPad: CGFloat = 5
        let panelW = MenuLineView.width + 2 * panelPad
        let panelH = items.map(height).reduce(0, +) + 2 * panelPad
        let barH: CGFloat = 28
        let W: CGFloat = 640
        let H = barH + 8 + panelH + 40

        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * scale), pixelsHigh: Int(H * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        else { return false }
        // Size in points first, so the drawing context scales points to pixels.
        rep.size = NSSize(width: W, height: H)
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return false }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        appearance.performAsCurrentDrawingAppearance {
            // Wallpaper and menu bar.
            let wall = dark ? [NSColor(calibratedRed: 0.10, green: 0.13, blue: 0.24, alpha: 1), NSColor(calibratedRed: 0.24, green: 0.14, blue: 0.34, alpha: 1)]
                            : [NSColor(calibratedRed: 0.36, green: 0.62, blue: 0.92, alpha: 1), NSColor(calibratedRed: 0.62, green: 0.50, blue: 0.90, alpha: 1)]
            NSGradient(colors: wall)?.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: -60)
            (dark ? NSColor(calibratedWhite: 0.12, alpha: 0.72) : NSColor(calibratedWhite: 1, alpha: 0.62)).setFill()
            NSRect(x: 0, y: H - barH, width: W, height: barH).fill()

            let clock = NSAttributedString(string: L("周六 10:24", "Sat 10:24"), attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor])
            let clockX = W - 16 - clock.size().width
            clock.draw(at: NSPoint(x: clockX, y: H - barH + (barH - clock.size().height) / 2))

            // The rings, drawn by the real status bar view, on a "menu is open" highlight.
            let bar = StatusBarView(frame: NSRect(x: 0, y: 0, width: StatusBarView.width(count: visible.count), height: 22))
            bar.appearance = appearance
            bar.update(Gauge.make(states: scene.states, visible: visible, now: now))
            let barX = clockX - 22 - bar.bounds.width
            let barY = H - barH + 3
            NSColor.labelColor.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: NSRect(x: barX - 5, y: barY, width: bar.bounds.width + 10, height: 22), xRadius: 5, yRadius: 5).fill()
            draw(bar, at: NSPoint(x: barX, y: barY))

            // The dropdown.
            let panelX = min(W - panelW - 12, barX - 5)
            let panelY = H - barH - 6 - panelH
            let panel = NSBezierPath(roundedRect: NSRect(x: panelX, y: panelY, width: panelW, height: panelH), xRadius: 10, yRadius: 10)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow(); shadow.shadowBlurRadius = 24; shadow.shadowOffset = NSSize(width: 0, height: -8); shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            shadow.set()
            (dark ? NSColor(calibratedWhite: 0.17, alpha: 0.98) : NSColor(calibratedWhite: 0.96, alpha: 0.98)).setFill()
            panel.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSColor.labelColor.withAlphaComponent(0.15).setStroke(); panel.lineWidth = 0.5; panel.stroke()

            var top = panelY + panelH - panelPad
            let menuFont = NSFont.menuFont(ofSize: 13)
            for item in items {
                let h = height(item)
                let y = top - h
                switch item {
                case .view(let v):
                    v.appearance = appearance
                    draw(v, at: NSPoint(x: panelX + panelPad, y: y))
                case .separator:
                    NSColor.labelColor.withAlphaComponent(0.12).setFill()
                    NSRect(x: panelX + panelPad + 10, y: y + 5, width: panelW - 2 * panelPad - 20, height: 1).fill()
                case .action(let a):
                    let color = a.enabled ? NSColor.labelColor : NSColor.tertiaryLabelColor
                    if a.checked == true {
                        NSAttributedString(string: "✓", attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: color])
                            .draw(at: NSPoint(x: panelX + panelPad + 8, y: y + 4))
                    }
                    NSAttributedString(string: a.title, attributes: [.font: menuFont, .foregroundColor: color])
                        .draw(at: NSPoint(x: panelX + panelPad + 24, y: y + 3))
                    if !a.key.isEmpty {
                        let k = NSAttributedString(string: "⌘" + a.key.uppercased(), attributes: [.font: menuFont, .foregroundColor: NSColor.tertiaryLabelColor])
                        k.draw(at: NSPoint(x: panelX + panelW - panelPad - 12 - k.size().width, y: y + 3))
                    }
                }
                top = y
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }

    private static func draw(_ view: NSView, at origin: NSPoint) {
        guard let ctx = NSGraphicsContext.current else { return }
        ctx.saveGraphicsState()
        let t = NSAffineTransform(); t.translateX(by: origin.x, yBy: origin.y); t.concat()
        view.displayIgnoringOpacity(view.bounds, in: ctx)
        ctx.restoreGraphicsState()
    }
}
