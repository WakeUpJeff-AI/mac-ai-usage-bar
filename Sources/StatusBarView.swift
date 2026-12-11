import AppKit

/// What one ring in the menu bar shows. The view redraws only when this changes.
struct Gauge: Equatable {
    var tag: String
    /// Text in the middle: the percent, or "…", "!", "–".
    var text: String
    /// Whole percent used, nil when unknown.
    var percent: Int?
    var isError: Bool

    static func make(states: [ProviderID: ProviderState], visible: [ProviderID], now: Date = Date()) -> [Gauge] {
        if visible.isEmpty { return [Gauge(tag: "AI", text: "–", percent: nil, isError: false)] }
        return visible.map { p in
            let st = states[p]
            if let pct = st?.snapshot?.headline.currentPercent(now: now) {
                let whole = Int(pct.rounded())
                return Gauge(tag: p.tag, text: "\(whole)", percent: whole, isError: false)
            }
            if st?.snapshot == nil, st?.isFetching == true { return Gauge(tag: p.tag, text: "…", percent: nil, isError: false) }
            if st?.snapshot == nil, st?.lastError != nil { return Gauge(tag: p.tag, text: "!", percent: nil, isError: true) }
            return Gauge(tag: p.tag, text: "–", percent: nil, isError: false)
        }
    }
}

/// The thing in the menu bar: one open-bottom ring per tool, the used percent in the middle and a
/// two-letter tag in the opening.
final class StatusBarView: NSView {
    private(set) var gauges: [Gauge] = []

    static let gauge: CGFloat = 20      // outer diameter
    static let gap: CGFloat = 5         // space between rings
    static func width(count: Int) -> CGFloat {
        let n = CGFloat(max(1, count))
        return gauge * n + gap * (n - 1) + 4
    }

    private let ringWidth: CGFloat = 2.6
    /// 270° arc that starts at 7 o'clock and runs clockwise to 5 o'clock.
    private let startAngle: CGFloat = 225
    private let sweep: CGFloat = 270
    private let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 6.6, weight: .bold)
    private let tagFont = NSFont.systemFont(ofSize: 4.6, weight: .heavy)

    /// Returns true when something visible changed (and a redraw was requested).
    @discardableResult
    func update(_ new: [Gauge]) -> Bool {
        guard new != gauges else { return false }
        gauges = new
        needsDisplay = true
        return true
    }

    static func color(for pct: Double?) -> NSColor {
        guard let pct else { return .tertiaryLabelColor }
        if pct >= 90 { return .systemRed }
        if pct >= 70 { return .systemOrange }
        return .systemGreen
    }

    override func draw(_ dirtyRect: NSRect) {
        let textColor = NSColor.labelColor
        let d = Self.gauge
        let cy = bounds.midY
        var x: CGFloat = 2
        for g in gauges {
            let center = NSPoint(x: x + d / 2, y: cy)
            let r = (d - ringWidth) / 2

            let track = NSBezierPath()
            track.lineWidth = ringWidth
            track.lineCapStyle = .round
            track.appendArc(withCenter: center, radius: r, startAngle: startAngle, endAngle: startAngle - sweep, clockwise: true)
            textColor.withAlphaComponent(0.2).setStroke()
            track.stroke()

            if let pct = g.percent {
                let frac = CGFloat(min(100, max(0, pct))) / 100
                if frac > 0.005 {
                    let fill = NSBezierPath()
                    fill.lineWidth = ringWidth
                    fill.lineCapStyle = .round
                    fill.appendArc(withCenter: center, radius: r, startAngle: startAngle, endAngle: startAngle - sweep * frac, clockwise: true)
                    Self.color(for: Double(pct)).setStroke()
                    fill.stroke()
                }
            }

            let label = NSAttributedString(string: g.text, attributes: [.font: pctFont, .foregroundColor: g.isError ? NSColor.systemRed : textColor])
            let size = label.size()
            label.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2 + 0.6))

            let tag = NSAttributedString(string: g.tag, attributes: [.font: tagFont, .foregroundColor: textColor.withAlphaComponent(0.75)])
            let ts = tag.size()
            tag.draw(at: NSPoint(x: center.x - ts.width / 2, y: center.y - r - ts.height / 2 - 0.2))

            x += d + Self.gap
        }
    }
}
