import AppKit

/// A small critter that keeps you company on the Touch Bar while the buttons are faded.
/// It runs in, does one quiet thing with a kind word, runs off, and leaves the bar empty for a while.
final class BuddyView: NSView {
    enum Mood { case sit, sigh, wave, nap, tea, read, stretch, dance, butterfly, work, cheer }

    static let lines: [Mood: [String]] = [
        .sit: ["Keep going. I'm right here.", "I'm your best friend, you know.", "Just sitting with you for a bit.",
               "One small step is still a step.", "You're doing better than you think.", "No rush. Good things take time."],
        .sigh: ["Sigh… what a nice day to build things.", "Breathe in… and out. Lovely.", "Phew. We've done a lot today.",
                "Shoulders down. Jaw soft. There."],
        .wave: ["Hi! Keep up the good work.", "Psst. I believe in you.", "You've got this. I've got you.",
                "Just passing by to say you're great.", "Have you had some water?"],
        .nap: ["Resting my pixels…", "Five more minutes…", "Dreaming of green tests…"],
        .tea: ["Tea break. You could have one too.", "Mmm. Warm.", "Slow sips. Good code."],
        .read: ["Just one more chapter.", "This part is good.", "Reading quietly next to you."],
        .stretch: ["Streeetch. Your turn.", "Up we go… and relax."],
        .dance: ["This one's for you.", "Little dance. Don't mind me."],
        .butterfly: ["Oh. Hello, you.", "Look, a friend."],
    ]

    private struct Scene {
        var mood: Mood
        var line: String
        var stop: CGFloat
    }

    static let stay = 9.0
    private static let speed: CGFloat = 80, gap = 20.0, width: CGFloat = 34
    private static let skin = NSColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 1)

    /// How many agents are working right now.
    var working: () -> Int = { 0 }
    /// The last agent seen finishing. Cheered for once, unless it's old news by then.
    var finished: (name: String, at: Date)?
    /// Checked before each scene, so nothing plays when it shouldn't.
    var mayPlay: () -> Bool = { true }
    private var scene: Scene?
    private var began = Date()
    private var timer: Timer?
    private var lastLine = ""

    override var isFlipped: Bool { true }
    /// It covers the whole bar, so touches must pass through to the buttons underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func start() {
        stop()
        schedule(after: 1.5)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        scene = nil
        needsDisplay = true
    }

    private func schedule(after delay: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in self?.play() }
    }

    private func play() {
        guard mayPlay() else { return schedule(after: Self.gap) }
        let (mood, line) = pick()
        lastLine = line
        scene = Scene(mood: mood, line: line, stop: .random(in: 0.08...0.4) * bounds.width)
        began = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in self?.step() }
    }

    private func pick() -> (Mood, String) {
        if let f = finished {
            finished = nil
            if Date().timeIntervalSince(f.at) < 300 { return (.cheer, "\(f.name) is done. Nice work!") }
        }
        let n = working()
        if n > 0, Int.random(in: 0..<4) == 0 {
            return (.work, n == 1 ? "1 agent is on it. You can relax." : "\(n) agents are on it. You can relax.")
        }
        let mood = Self.lines.keys.randomElement()!
        return (mood, Self.lines[mood]!.filter { $0 != lastLine }.randomElement()!)
    }

    private func step() {
        guard let scene else { return }
        needsDisplay = true
        let leaving = Date().timeIntervalSince(began) - Double((scene.stop + Self.width) / Self.speed) - Self.stay
        if leaving * Self.speed > bounds.width - scene.stop {
            self.scene = nil
            schedule(after: Self.gap)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let scene else { return }
        render(scene.mood, scene.line, stop: scene.stop, at: Date().timeIntervalSince(began))
    }

    /// Draws one moment. Everything follows from the time, so there is no other animation state.
    func render(_ mood: Mood, _ line: String, stop: CGFloat, stay: Double = BuddyView.stay, at t: TimeInterval) {
        let arrive = Double((stop + Self.width) / Self.speed)
        let here = t - arrive
        if here < 0 || here > stay {
            let x = here < 0 ? CGFloat(t) * Self.speed - Self.width : stop + CGFloat(here - stay) * Self.speed
            critter(x, running: Int(t * 7) % 2)
            return
        }
        critter(stop, mood: mood, time: here)
        let alpha = max(0, min(here / 0.8, (stay - here) / 0.8, 1)) * 0.75
        (line as NSString).draw(at: NSPoint(x: stop + Self.width + 30, y: 6), withAttributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor(white: 1, alpha: alpha),
        ])
    }

    /// `running` is the leg frame, or nil when standing still. The grid is 12 wide and 9 high.
    private func critter(_ x: CGFloat, running: Int? = nil, mood: Mood = .sit, time: TimeInterval = 0) {
        let u = Self.width / 12, t = CGFloat(time), still = running == nil
        func on(_ m: Mood) -> Bool { still && mood == m }
        func every(_ rate: CGFloat, _ n: Int) -> Int { Int(t * rate) % n }
        let sway: CGFloat = on(.dance) ? (every(2.5, 2) == 1 ? 0.7 : -0.7) : 0
        func box(_ gx: CGFloat, _ gy: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: NSColor = BuddyView.skin) {
            color.setFill()
            NSRect(x: x + (gx + sway) * u, y: 2 + gy * u, width: w * u, height: h * u).fill()
        }
        func text(_ s: String, _ gx: CGFloat, _ y: CGFloat, _ color: NSColor) {
            (s as NSString).draw(at: NSPoint(x: x + gx * u, y: y), withAttributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: color])
        }

        // Body. Slow breathing; a sigh is the same thing, only deeper.
        let upright = on(.wave) || on(.dance) || on(.cheer) || on(.stretch)
        let resting = still && !upright
        let breath = resting ? (sin(t * (mood == .sigh ? 1.6 : 2.2)) + 1) / 2 * (mood == .sigh ? 1.4 : 0.4) : 0
        let hop = on(.cheer) ? abs(sin(t * 5)) * 1.1 : 0
        let reach = on(.stretch) ? max(0, sin(t * 1.2)) : 0
        let top = resting ? 2 + breath : upright ? 1.6 - hop - reach * 1.4 : running == 1 ? 0.5 : 1
        let floor = resting ? 8 : 7 - hop
        box(1, top, 10, floor - top)

        // Arms
        let sip = on(.tea) && (2.4...3.5).contains(t.truncatingRemainder(dividingBy: 4))
        var left = top + 2.2, right = top + 2.2
        switch still ? mood : .sit {
        case .wave: right -= every(4, 2) == 0 ? 2.6 : 1.4
        case .cheer: left -= 2.4; right -= 2.4
        case .stretch: left -= reach * 2.6; right -= reach * 2.6
        case .dance: if every(2.5, 2) == 1 { left -= 2 } else { right -= 2 }
        case .work: right += CGFloat(every(8, 2)) * 0.7
        case .tea: if sip { right -= 0.6 }
        default: break
        }
        box(0, left, 1, 1.6)
        box(11, right, 1, 1.6)

        // Legs: tucked in front when resting, stepping in pairs when running
        if resting {
            for gx: CGFloat in [2, 8] { box(gx, 8, 2, 1) }
        } else {
            for (i, gx) in [2, 4, 7, 9].enumerated() { box(CGFloat(gx), floor, 1, still || i % 2 == running ? 2 : 1) }
        }

        // Eyes: closed when content or asleep, following whatever it's busy with, and a blink now and then
        let flight = sin(t * 0.9)
        let look: CGFloat = !still || on(.work) ? 1 : on(.butterfly) ? flight * 0.8 + 0.4 : on(.read) ? sin(t * 1.5) * 0.4 : 0
        let content = on(.nap) || on(.cheer) || on(.dance) || sip || (on(.stretch) && reach > 0.4) || (on(.sigh) && breath > 0.5)
        let closed = content || (still && t.truncatingRemainder(dividingBy: 3) > 2.85)
        for gx: CGFloat in [3, 8] { box(gx + look, top + (closed ? 2.4 : 1.6), 1, closed ? 0.5 : 1.6, .black) }

        guard still else { return }
        let p = (t / 3).truncatingRemainder(dividingBy: 1)
        let faint = NSColor(white: 1, alpha: 0.5 * (1 - p))
        let metal = NSColor(white: 0.62, alpha: 1), paper = NSColor(red: 0.95, green: 0.93, blue: 0.88, alpha: 1)
        switch mood {
        case .sit, .wave, .stretch: break
        case .sigh:
            box(12 + p * 3, 5 - p * 1.5, 0.9, 0.9, faint)
            box(13 + p * 4, 4 - p * 2, 0.6, 0.6, faint)
        case .nap: text("z", 11.5 + p * 3, 6 - p * 7, faint)
        case .dance: text("♪", 12.5 + p * 2, 6 - p * 6, faint)
        case .tea:
            let y: CGFloat = sip ? 3.6 : 6.4
            box(12, y, 2.4, 2.2, paper)
            box(14.4, y + 0.5, 0.6, 1, paper)
            if !sip {
                box(12.6 + sin(t * 2) * 0.3, y - 1 - p * 2, 0.5, 0.9, faint)
                box(13.5 - sin(t * 2) * 0.3, y - 1.4 - p * 2, 0.5, 0.9, faint)
            }
        case .read:
            box(2.6, 6.9, 6.8, 2.4, NSColor(red: 0.31, green: 0.5, blue: 0.84, alpha: 1))
            box(3, 6.6, 2.9, 2.3, paper)
            box(6.1, 6.6, 2.9, 2.3, paper)
            let turning = t.truncatingRemainder(dividingBy: 3.5)
            if turning < 0.5 { box(3 + (1 - turning * 2) * 3, 6.1, 2.9, 2.3, .white) }
        case .butterfly:
            let bx = 14 + flight * 1.6, by = 3 + sin(t * 2.3) * 1.2, w: CGFloat = every(7, 2) == 1 ? 1.3 : 0.6
            let wing = NSColor(red: 0.56, green: 0.72, blue: 1, alpha: 1)
            box(bx - w, by, w, 1.5, wing)
            box(bx + 0.4, by, w, 1.5, wing)
            box(bx, by - 0.1, 0.4, 1.8, .white)
        case .work:
            box(12, 8.4, 4.4, 0.6, metal)
            box(15.6, 5, 0.7, 3.6, metal)
            box(15.2, 5.4 + CGFloat(every(3, 3)) * 0.8, 0.4, 0.6, .systemTeal)
        case .cheer:
            let confetti: [(CGFloat, NSColor)] = [(-2, .systemYellow), (13, .systemBlue), (-1, .systemGreen), (14.4, .systemPink)]
            for (i, bit) in confetti.enumerated() {
                let q = (t * 0.7 + CGFloat(i) * 0.25).truncatingRemainder(dividingBy: 1)
                box(bit.0, q * 8, 0.7, 0.7, bit.1.withAlphaComponent(1 - q))
            }
        }
    }
}
