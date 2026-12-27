import AppKit
import SwiftUI

/// What the wheel extension prints under "wheel". Missing keys fall back to the defaults here.
struct WheelConfig: Decodable, Equatable {
    var hold: String?
    var side: String?
    var size: Double?
    var answers: Bool?
    var needsYou: [ExtensionOutput.Option]?
    var working: [ExtensionOutput.Option]?
    var done: [ExtensionOutput.Option]?

    func options(_ group: Agent.Group) -> [ExtensionOutput.Option] {
        (group == .needsYou ? needsYou : group == .working ? working : done) ?? []
    }
    /// nil when set to "off": the wheel then opens only from the edge of the window.
    var modifier: NSEvent.ModifierFlags? {
        switch hold ?? "option" {
        case "option": return .option
        case "control": return .control
        default: return nil
        }
    }
}

/// A numbered question Claude is showing, read from the text on screen.
enum Question {
    /// The answers by number, or nil unless this is clearly a pick-one list waiting for a key.
    static func answers(in screen: String) -> [Int: String]? {
        let lines = screen.split(separator: "\n").suffix(45).map(String.init)
        let pattern = try! NSRegularExpression(pattern: #"^[\s│]*(❯)?\s*(\d)\.\s+(\S.*?)[\s│]*$"#)
        func option(_ line: String) -> (picked: Bool, number: Int, label: String)? {
            guard let m = pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let n = Range(m.range(at: 2), in: line), let l = Range(m.range(at: 3), in: line) else { return nil }
            return (m.range(at: 1).location != NSNotFound, Int(line[n])!, String(line[l]))
        }
        guard let first = lines.lastIndex(where: { option($0)?.number == 1 }) else { return nil }
        var found: [Int: String] = [:], picked = false, end = first
        for i in first..<lines.count {
            guard let o = option(lines[i]), o.number == found.count + 1 else { continue }
            found[o.number] = o.label
            picked = picked || o.picked
            end = i
        }
        let after = lines[end...].joined(separator: "\n")
        let ticks = found.values.contains { $0.hasPrefix("[") || $0.hasPrefix("☐") || $0.hasPrefix("☑") }
        guard found.count > 1, picked, !ticks, after.contains("Esc to") || after.contains("Enter to select") else { return nil }
        return found
    }
}

struct WheelItem {
    enum Action {
        case answer(Int, String)
        case option(ExtensionOutput.Option)
    }
    let title: String
    let detail: String
    let action: Action
    var isStop: Bool { if case .option(let o) = action { return o.key == "escape" } else { return false } }
}

struct WheelContent {
    var heading: String
    var status: String
    var color: Color
    var items: [WheelItem]
}

/// Positions follow springs, stepped once per frame. Nothing runs while the wheel is closed and still.
final class WheelModel: ObservableObject {
    @Published var animating = false
    @Published var hot: Int?
    @Published var content = WheelContent(heading: "", status: "", color: .blue, items: [])
    var onRight = true
    var scale: CGFloat = 1
    var isOpen = false { didSet { if isOpen { animating = true } } }
    /// Where the pointer is aiming, as an offset from the wheel's centre.
    var aim = CGVector.zero
    var poll: (() -> Void)?

    private(set) var openness: CGFloat = 0
    private(set) var drop = CGPoint.zero
    private(set) var speed = CGVector.zero
    private var openSpeed: CGFloat = 0
    private var last: Date?

    var radius: CGFloat { 180 * scale }
    var hub: CGFloat { 64 * scale }
    var ring: CGFloat { 122 * scale }

    /// Only this much is drawn, not the whole pane. The extra leaves room for the bounce.
    var area: CGSize { CGSize(width: radius * 2 + 60, height: radius * 2 + 50) }

    func angle(_ i: Int) -> CGFloat { CGFloat(i) / CGFloat(max(content.items.count, 1)) * 2 * .pi }
    func centre(in size: CGSize) -> CGPoint {
        CGPoint(x: onRight ? size.width - radius - 28 : radius + 28, y: size.height / 2)
    }

    func step(_ now: Date) {
        let dt = min(CGFloat(now.timeIntervalSince(last ?? now)), 1.0 / 30)
        last = now
        guard dt > 0 else { return }
        poll?()
        var goal = CGPoint.zero
        if isOpen, let hot {
            // Sit in the chosen place, leaning a little towards the pointer.
            var a = angle(hot)
            let lean = atan2(aim.dx, -aim.dy) - a
            if aim != .zero { a += atan2(sin(lean), cos(lean)) * 0.3 }
            goal = CGPoint(x: sin(a) * ring, y: -cos(a) * ring)
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            openness = isOpen ? 1 : 0
            openSpeed = 0
            drop = goal
            speed = .zero
        } else {
            for _ in 0..<4 {
                let h = dt / 4
                let (k, c): (CGFloat, CGFloat) = isOpen ? (320, 27) : (420, 41)
                openSpeed += ((isOpen ? 1 : 0) - openness) * k * h - openSpeed * c * h
                openness += openSpeed * h
                speed.dx += (goal.x - drop.x) * 520 * h - speed.dx * 32 * h
                speed.dy += (goal.y - drop.y) * 520 * h - speed.dy * 32 * h
                drop.x += speed.dx * h
                drop.y += speed.dy * h
            }
        }
        if !isOpen, openness < 0.004, abs(openSpeed) < 0.05 {
            openness = 0
            openSpeed = 0
            drop = .zero
            speed = .zero
            last = nil
            DispatchQueue.main.async { if !self.isOpen { self.animating = false } }
        }
    }
}

struct WheelDrawing: View {
    @ObservedObject var model: WheelModel

    var body: some View {
        TimelineView(.animation(paused: !model.animating)) { time in
            frame(model.area, time.date).frame(width: model.area.width, height: model.area.height)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: model.onRight ? .trailing : .leading)
    }

    /// Everything at one moment. `advance` is off when rendering a still.
    func frame(_ size: CGSize, _ date: Date, advance: Bool = true) -> some View {
        if advance, model.animating { model.step(date) }
        let e = max(model.openness, 0), home = model.centre(in: size)
        let edge = CGPoint(x: model.onRight ? size.width - 6 : 6, y: size.height / 2)
        let c = CGPoint(x: edge.x + (home.x - edge.x) * e, y: edge.y)
        // No live glass here: it re-blurs whenever the terminal behind it changes, which stutters while Claude works.
        return ZStack {
            Canvas { ctx, _ in draw(&ctx, c, edge, e) }
            hubText.frame(width: model.hub * 1.7).position(c).opacity(Double(ramp(e, 0.75, 1)))
        }
    }

    private var hubText: some View {
        let item = model.hot.flatMap { model.content.items.indices.contains($0) ? model.content.items[$0] : nil }
        return VStack(spacing: 3) {
            Text(item?.title ?? model.content.heading).font(.system(size: 13 * model.scale, weight: .bold)).lineLimit(2)
            Text(item?.detail ?? model.content.status).font(.system(size: 11 * model.scale)).foregroundColor(.white.opacity(0.62)).lineLimit(3)
        }
        .foregroundColor(.white)
        .multilineTextAlignment(.center)
        .minimumScaleFactor(0.8)
    }

    private func ramp(_ x: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    private func circle(_ c: CGPoint, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: max(r, 0) * 2, height: max(r, 0) * 2))
    }

    private func draw(_ ctx: inout GraphicsContext, _ c: CGPoint, _ edge: CGPoint, _ e: CGFloat) {
        // At rest it is a slim handle on the edge, which swells into the wheel.
        let w = 5 + (model.radius * 2 - 5) * e, h = 46 + (model.radius * 2 - 46) * e
        let rect = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        let body = Path(roundedRect: rect, cornerRadius: min(w, h) / 2)
        guard e > 0.01 else { return ctx.fill(body, with: .color(.white.opacity(0.28))) }

        // Blurring shapes together and keeping only what is dense enough makes them merge like liquid.
        let pull = 1 - ramp(e, 0.35, 0.95)
        let fill = Color(red: 0.075, green: 0.075, blue: 0.095).opacity(0.95)
        if pull > 0 {
            ctx.drawLayer { l in
                l.addFilter(.alphaThreshold(min: 0.5, color: fill))
                l.addFilter(.blur(radius: 1 + 13 * pull))
                l.drawLayer { m in
                    m.fill(body, with: .color(.white))
                    m.fill(circle(edge, 30 * pull), with: .color(.white))
                    m.fill(circle(CGPoint(x: (edge.x + c.x) / 2, y: c.y), 22 * pull), with: .color(.white))
                }
            }
        } else {
            ctx.fill(body, with: .color(fill))
        }
        let settled = ramp(e, 0.7, 1)
        ctx.stroke(body, with: .color(.white.opacity(0.16 * settled)), lineWidth: 1)

        // The coloured drop is squeezed out of the hub and stretches as it moves.
        let s = model.scale * min(e, 1), item = model.hot.map { model.content.items[$0] }
        let color = item?.isStop == true ? Color(red: 0.86, green: 0.25, blue: 0.23) : model.content.color
        let p = CGPoint(x: c.x + model.drop.x * min(e, 1), y: c.y + model.drop.y * min(e, 1))
        func behind(_ t: CGFloat) -> CGPoint { CGPoint(x: p.x - model.speed.dx * t, y: p.y - model.speed.dy * t) }
        let out = min(hypot(model.drop.x, model.drop.y) / model.ring, 1)
        ctx.drawLayer { l in
            l.clip(to: body)
            l.addFilter(.alphaThreshold(min: 0.5, color: color))
            l.addFilter(.blur(radius: 11 * s + 0.5))
            l.drawLayer { m in
                m.fill(circle(c, model.hub * min(e, 1) + 3 * s), with: .color(.white))
                m.fill(circle(p, (30 + 21 * out) * s), with: .color(.white))
                m.fill(circle(behind(0.022), (24 + 14 * out) * s), with: .color(.white))
                m.fill(circle(behind(0.04), 24 * s), with: .color(.white))
            }
        }
        ctx.drawLayer { l in
            l.addFilter(.blur(radius: 9 * s + 0.5))
            l.fill(circle(CGPoint(x: p.x - 12 * s, y: p.y - 22 * s), 13 * s), with: .color(.white.opacity(0.28 * out)))
        }
        ctx.fill(circle(c, model.hub * min(e, 1)), with: .color(Color(red: 0.06, green: 0.06, blue: 0.075)))

        guard settled > 0 else { return }
        for (i, item) in model.content.items.enumerated() {
            let a = model.angle(i)
            let at = CGPoint(x: c.x + sin(a) * model.ring * e, y: c.y - cos(a) * model.ring * e)
            let near = 1 - ramp(hypot(at.x - p.x, at.y - p.y), 10, 60)
            var t = ctx
            t.opacity = Double(settled * (0.78 + 0.22 * near))
            t.translateBy(x: at.x, y: at.y)
            t.scaleBy(x: 1 + 0.1 * near, y: 1 + 0.1 * near)
            let label = item.title.count > 15 ? item.title.prefix(14) + "…" : item.title[...]
            t.draw(Text(label).font(.system(size: 12.5 * model.scale, weight: .semibold)).foregroundColor(.white), at: CGPoint(x: 0, y: -6))
            t.draw(Text("\(i + 1)").font(.system(size: 10.5 * model.scale)).foregroundColor(.white.opacity(0.5)), at: CGPoint(x: 0, y: 10))
        }
    }
}

/// Sits over the terminal. Clicks pass through it except on the handle, or anywhere while the wheel is open.
final class WheelView: NSView {
    let model = WheelModel()
    /// Asked when the wheel opens. nil means there is nothing to offer here.
    var prepare: (() -> WheelContent?)?
    var choose: ((WheelItem) -> Void)?
    var config: WheelConfig? {
        didSet {
            guard config != oldValue else { return }
            model.onRight = config?.side != "left"
            model.scale = min(max(config?.size ?? 1, 0.7), 1.3)
            model.objectWillChange.send()
        }
    }

    private enum Mode { case closed, holding, sticky }
    private var mode = Mode.closed
    private var origin = CGPoint.zero
    private var began = Date()
    private var pending: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let host = NSHostingView(rootView: WheelDrawing(model: model))
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        model.poll = { [weak self] in self?.track() }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Quick wheel")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }
    override func accessibilityPerformPress() -> Bool {
        if mode == .sticky { close(); return true }
        return begin(.sticky)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let p = superview.map({ convert(point, from: $0) }), bounds.contains(p) else { return nil }
        if mode != .closed { return self }
        let x = model.onRight ? bounds.width - p.x : p.x
        return x < 14 && abs(p.y - bounds.height / 2) < 32 ? self : nil
    }

    // MARK: Opening and closing

    @discardableResult
    private func begin(_ new: Mode) -> Bool {
        guard mode == .closed, !isHidden, let content = prepare?(), !content.items.isEmpty else { return false }
        model.content = content
        model.hot = nil
        model.aim = .zero
        mode = new
        origin = NSEvent.mouseLocation
        began = Date()
        model.isOpen = true
        return true
    }

    func close() {
        pending?.invalidate()
        mode = .closed
        model.isOpen = false
    }

    private func finish() {
        track()
        let item = target.flatMap { model.content.items.indices.contains($0) ? model.content.items[$0] : nil }
        close()
        if let item { choose?(item) }
    }

    // MARK: Aiming

    private var target: Int?

    /// While holding, only the direction moved matters. When the wheel stays open, the pointer's place on it does.
    private func track() {
        guard mode != .closed, let window else { return }
        let mouse = NSEvent.mouseLocation
        var v = CGVector(dx: mouse.x - origin.x, dy: origin.y - mouse.y)
        var least: CGFloat = 26, most = CGFloat.infinity
        if mode == .sticky {
            let p = convert(window.convertPoint(fromScreen: mouse), from: nil), c = model.centre(in: bounds.size)
            v = CGVector(dx: p.x - c.x, dy: p.y - c.y)
            least = model.hub
            most = model.radius + 16
        }
        let far = hypot(v.dx, v.dy), n = model.content.items.count
        let turn = atan2(v.dx, -v.dy) / (2 * .pi)
        let i = far < least || far > most ? nil : (Int((turn * CGFloat(n)).rounded()) + n) % n
        target = i
        model.aim = i == nil ? .zero : v
        if model.hot != i { DispatchQueue.main.async { if self.mode != .closed { self.model.hot = i } } }
    }

    override func mouseDown(with e: NSEvent) {
        if mode == .sticky { finish() } else { begin(.holding) }
    }
    override func mouseUp(with e: NSEvent) {
        guard mode == .holding else { return }
        track()
        // A quick click leaves it open, to pick with a second click.
        if target == nil, Date().timeIntervalSince(began) < 0.3 { mode = .sticky } else { finish() }
    }

    // MARK: Keyboard

    /// Opens after the key is held a moment on its own, so Option shortcuts and accents still work.
    func modifiersChanged(_ e: NSEvent) {
        guard let key = config?.modifier else { return }
        let held = e.modifierFlags.intersection([.command, .option, .control, .shift]) == key
        pending?.invalidate()
        if held, mode == .closed, !isHidden {
            pending = Timer.scheduledTimer(withTimeInterval: 0.16, repeats: false) { [weak self] _ in
                if NSEvent.pressedMouseButtons == 0 { self?.begin(.holding) }
            }
        } else if !held, mode == .holding, NSEvent.pressedMouseButtons == 0 {
            finish()
        }
    }

    /// Returns true when the wheel used the key.
    func handleKey(_ e: NSEvent) -> Bool {
        pending?.invalidate()
        guard mode != .closed else { return false }
        if e.keyCode == 53 { close(); return true }
        // By position on the number row, since Option changes the character.
        if let i = [18, 19, 20, 21, 23, 22, 26, 28].firstIndex(of: Int(e.keyCode)), model.content.items.indices.contains(i) {
            let item = model.content.items[i]
            close()
            choose?(item)
            return true
        }
        close()
        return false
    }
}
