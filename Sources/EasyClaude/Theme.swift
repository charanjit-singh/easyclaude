import AppKit
import CoreImage
import ImageIO
import SwiftTerm
import SwiftUI

typealias UIColor = SwiftUI.Color

/// A colour written as "#rrggbb", or "#rrggbbaa" to let what's behind show through.
struct Hex: Decodable, Equatable {
    let ns: NSColor
    var ui: UIColor { UIColor(nsColor: ns) }
    var solid: NSColor { ns.withAlphaComponent(1) }
    var isLight: Bool { 0.299 * ns.redComponent + 0.587 * ns.greenComponent + 0.114 * ns.blueComponent > 0.55 }

    init?(_ text: String) {
        let s = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard s.count == 6 || s.count == 8, s.allSatisfy(\.isHexDigit), let v = UInt32(s.count == 6 ? s + "ff" : s, radix: 16) else { return nil }
        func part(_ shift: UInt32) -> CGFloat { CGFloat(v >> shift & 255) / 255 }
        ns = NSColor(srgbRed: part(24), green: part(16), blue: part(8), alpha: part(0))
    }
    init(from d: Decoder) throws {
        let c = try d.singleValueContainer(), s = try c.decode(String.self)
        guard let h = Hex(s) else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "\"\(s)\" isn't a colour like \"#ff8800\"") }
        self = h
    }
    /// For the terminal, which has its own colour type.
    var term: SwiftTerm.Color {
        SwiftTerm.Color(red8: UInt16(ns.redComponent * 255 + 0.5), green8: UInt16(ns.greenComponent * 255 + 0.5), blue8: UInt16(ns.blueComponent * 255 + 0.5))
    }
}

/// One colour, or a list of them for a top-to-bottom gradient.
struct Fill: Decodable, Equatable {
    let colors: [Hex]
    init(_ c: [Hex]) { colors = c }
    init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        colors = try (try? c.decode(String.self)) != nil ? [c.decode(Hex.self)] : c.decode([Hex].self)
        if colors.isEmpty { throw DecodingError.dataCorruptedError(in: c, debugDescription: "a colour list is empty") }
    }
    var ui: LinearGradient { LinearGradient(colors: colors.map(\.ui), startPoint: .top, endPoint: .bottom) }
    var isLight: Bool { colors[colors.count / 2].isLight }
}

/// How a theme looks. Everything but the name is optional; see docs/THEMES.md.
struct Theme: Decodable, Identifiable {
    enum Style: String, Decodable { case glass, flat, bevel, glossy }
    enum WindowButtons: String, Decodable { case windows95 = "95", windowsXP = "xp" }
    struct Screen: Decodable {
        var background: Hex?
        var text: Hex?
        var cursor: Hex?
        var colors: [Hex]?
        var font: String?
        var scanlines: Bool?
        var blur: Double?
        var contrast: Double?
    }

    var name: String
    var style: Style?
    var font: String?
    var background: Fill?
    var image: String?
    var movie: String?
    var titleBar: Fill?
    var sidebar: Fill?
    var text: Hex?
    var selection: Fill?
    var selectionText: Hex?
    var button: Fill?
    var buttonText: Hex?
    var progress: Hex?
    var corners: Double?
    var windowButtons: WindowButtons?
    var terminal: Screen?

    var id = "glass"
    var url: URL?
    private enum CodingKeys: String, CodingKey {
        case name, style, font, background, image, movie, titleBar, sidebar, text, selection, selectionText, button, buttonText,
             progress, corners, windowButtons, terminal
    }

    static let glass = Theme(name: "Glass")

    var look: Style { style ?? (id == "glass" ? .glass : .flat) }
    var ink: UIColor { text?.ui ?? .white }
    var selectedInk: UIColor { selectionText?.ui ?? ink }
    var buttonInk: UIColor { buttonText?.ui ?? ink }
    var scheme: ColorScheme { sidebar?.isLight == true ? .light : .dark }
    /// Faint text needs to be stronger on a light sidebar to stay readable.
    func faint(_ opacity: Double) -> Double { scheme == .light || look != .glass ? min(opacity * 1.3 + 0.18, 1) : opacity }
    func radius(_ standard: CGFloat) -> CGFloat { look == .bevel ? 0 : corners.map { min($0, standard) } ?? standard }

    func font(_ size: CGFloat, _ weight: SwiftUI.Font.Weight = .regular) -> SwiftUI.Font {
        guard let font else { return .system(size: size, weight: weight) }
        return .custom(font, fixedSize: size).weight(weight)
    }
    func terminalFont(_ size: Double) -> NSFont {
        terminal?.font.flatMap { NSFont(name: $0, size: size) } ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Text over a picture needs help: faint words are brightened until they stand out this much.
    var contrast: CGFloat { CGFloat(min(max(terminal?.contrast ?? (image == nil ? 1 : 9), 1), 21)) }
    /// How much the picture is softened behind the session, in points.
    var blur: Double { min(max(terminal?.blur ?? 5, 0), 60) }

    var imageURL: URL? { file(image) }
    var movieURL: URL? { image == nil || look == .glass ? nil : file(movie) }
    private func file(_ name: String?) -> URL? {
        guard let name else { return nil }
        if name.hasPrefix("/") || name.hasPrefix("~") { return URL(fileURLWithPath: (name as NSString).expandingTildeInPath) }
        return url?.deletingLastPathComponent().appendingPathComponent(name)
    }
}

/// Finds themes and remembers which one is on. Themes are JSON files: the ones in the app, then the user's own.
final class Themes: ObservableObject {
    static let shared = Themes()
    static let userFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/easyclaude/themes")
    private static var folders: [URL] {
        // Lets the demo show only the themes that come with the app.
        if let only = ProcessInfo.processInfo.environment["EASYCLAUDE_THEMES"] { return [URL(fileURLWithPath: only)] }
        return [Bundle.main.resourceURL?.appendingPathComponent("themes"), userFolder].compactMap { $0 }
    }

    @Published private(set) var current = Theme.glass
    private(set) var all: [Theme] = []
    private(set) var errors: [String] = []

    private init() {
        reload()
        select(UserDefaults.standard.string(forKey: "theme") ?? "glass", save: false)
    }

    func reload() {
        var found: [String: Theme] = [:]
        errors = []
        for folder in Self.folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for f in files where f.pathExtension == "json" {
                do {
                    var t = try JSONDecoder().decode(Theme.self, from: Data(contentsOf: f))
                    if let c = t.terminal?.colors, c.count != 16 { throw Problem("\"colors\" needs 16 colours, not \(c.count)") }
                    t.id = f.deletingPathExtension().lastPathComponent
                    t.url = f
                    found[t.id] = t
                } catch { errors.append("\(f.lastPathComponent): \(Self.explain(error))") }
            }
        }
        found["glass"] = nil // the app's own look always stays available
        all = [.glass] + found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    private static func explain(_ error: Error) -> String {
        switch error as? DecodingError {
        case .dataCorrupted(let c)?: return c.codingPath.isEmpty ? "isn't valid JSON" : c.debugDescription
        case .keyNotFound(let k, _)?: return "\"\(k.stringValue)\" is missing"
        case .typeMismatch(_, let c)?, .valueNotFound(_, let c)?: return "\"\(c.codingPath.last?.stringValue ?? "?")\" has the wrong kind of value"
        default: return error.localizedDescription
        }
    }

    func select(_ id: String, save: Bool = true) {
        current = all.first { $0.id == id } ?? .glass
        if save { UserDefaults.standard.set(id, forKey: "theme") }
    }

    /// Turns a picture into a theme of its own, with a copy of the picture kept beside it.
    func add(picture: URL) throws {
        guard let image = Self.load(picture), let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        else { throw Problem("That file isn't a picture EasyClaude can read.") }
        let fm = FileManager.default, title = picture.deletingPathExtension().lastPathComponent
        try fm.createDirectory(at: Self.userFolder, withIntermediateDirectories: true)
        var id = title, n = 2
        func taken() -> Bool {
            all.contains { $0.id.lowercased() == id.lowercased() } || ["json", "jpg"].contains { fm.fileExists(atPath: Self.userFolder.appendingPathComponent("\(id).\($0)").path) }
        }
        while taken() { id = "\(title) \(n)"; n += 1 }
        let json: [String: Any] = [
            "name": id, "style": "flat", "image": "\(id).jpg", "background": "#101014",
            "titleBar": "#00000099", "sidebar": "#00000099", "text": "#ffffff",
            "selection": "#ffffff33", "button": "#ffffff22",
            "terminal": ["background": "#000000b8", "text": "#f0f0f0"],
        ]
        try data.write(to: Self.userFolder.appendingPathComponent("\(id).jpg"))
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: Self.userFolder.appendingPathComponent("\(id).json"))
        reload()
        select(id)
    }

    /// Big photos are scaled down, so a theme never holds a 50 megapixel picture in memory.
    static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2880,
        ] as CFDictionary)
    }
}

extension CGImage {
    /// A blurred copy at a quarter of the size, which is plenty once the detail is gone.
    func softened(_ points: Double) -> CGImage? {
        guard points > 0 else { return self }
        let small = CIImage(cgImage: self).transformed(by: .init(scaleX: 0.25, y: 0.25))
        // Pictures are shown at roughly 1.5 pixels per point.
        let soft = small.clampedToExtent().applyingGaussianBlur(sigma: points * 1.5 / 4).cropped(to: small.extent)
        return CIContext().createCGImage(soft, from: small.extent)
    }
}

// MARK: Surfaces

extension Fill {
    func paint(in path: NSBezierPath, flipped: Bool) {
        if colors.count == 1 {
            colors[0].ns.setFill()
            path.fill()
        } else {
            NSGradient(colors: colors.map(\.ns))?.draw(in: path, angle: flipped ? 90 : -90)
        }
    }
}

/// The same edge as `Bevel`, for AppKit views.
func paintBevel(_ rect: NSRect, sunken: Bool, flipped: Bool) {
    for (inset, topLeft, bottomRight) in [(0.0, sunken ? 0.5 : 1, sunken ? 1.0 : 0), (1.0, sunken ? 0 : 0.87, sunken ? 0.87 : 0.5)] {
        let e = rect.insetBy(dx: inset, dy: inset), top = flipped ? e.minY : e.maxY - 1, bottom = flipped ? e.maxY - 1 : e.minY
        NSColor(white: topLeft, alpha: 1).setFill()
        NSRect(x: e.minX, y: e.minY, width: 1, height: e.height).fill()
        NSRect(x: e.minX, y: top, width: e.width, height: 1).fill()
        NSColor(white: bottomRight, alpha: 1).setFill()
        NSRect(x: e.maxX - 1, y: e.minY, width: 1, height: e.height).fill()
        NSRect(x: e.minX, y: bottom, width: e.width, height: 1).fill()
    }
}

/// The two-tone edge of old Windows controls. Pressed or sunken swaps the light and dark sides.
struct Bevel: View {
    var sunken = false
    var body: some View {
        Canvas { ctx, size in
            func edge(_ inset: CGFloat, _ topLeft: Double, _ bottomRight: Double) {
                let r = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
                var a = Path(), b = Path()
                a.move(to: CGPoint(x: r.minX, y: r.maxY)); a.addLine(to: CGPoint(x: r.minX, y: r.minY)); a.addLine(to: CGPoint(x: r.maxX, y: r.minY))
                b.move(to: CGPoint(x: r.maxX, y: r.minY)); b.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); b.addLine(to: CGPoint(x: r.minX, y: r.maxY))
                ctx.stroke(a, with: .color(UIColor(white: topLeft)), lineWidth: 1)
                ctx.stroke(b, with: .color(UIColor(white: bottomRight)), lineWidth: 1)
            }
            edge(0.5, sunken ? 0.5 : 1, sunken ? 1 : 0)
            edge(1.5, sunken ? 0 : 0.87, sunken ? 0.87 : 0.5)
        }
        .allowsHitTesting(false)
    }
}

private struct Surface: ViewModifier {
    enum Role { case button, selection, popup }
    let role: Role
    let corner: CGFloat
    @ObservedObject private var themes = Themes.shared

    func body(content: Content) -> some View {
        let t = themes.current, shape = RoundedRectangle(cornerRadius: t.radius(corner), style: .continuous)
        if t.look == .glass {
            content.glass(cornerRadius: corner, interactive: role == .button)
        } else {
            content
                .background { shape.fill(fill(t)) }
                .background { if role == .popup { shape.fill(UIColor(white: t.scheme == .light ? 0.9 : 0.08)) } }
                .overlay {
                    switch t.look {
                    case .bevel where role != .selection: Bevel()
                    case .glossy where role == .button:
                        shape.fill(LinearGradient(stops: [.init(color: .white.opacity(0.5), location: 0), .init(color: .white.opacity(0.08), location: 0.48),
                                                          .init(color: .clear, location: 0.5), .init(color: .white.opacity(0.12), location: 1)],
                                                  startPoint: .top, endPoint: .bottom)).allowsHitTesting(false)
                        shape.strokeBorder(UIColor.black.opacity(0.35), lineWidth: 1).allowsHitTesting(false)
                    case .bevel: EmptyView()
                    default:
                        if role != .selection { shape.strokeBorder(t.ink.opacity(0.22), lineWidth: 1).allowsHitTesting(false) }
                    }
                }
        }
    }

    private func fill(_ t: Theme) -> LinearGradient {
        let faint = Fill([Hex(t.scheme == .light ? "#00000018" : "#ffffff22")!])
        switch role {
        case .button: return (t.button ?? faint).ui
        case .selection: return (t.selection ?? faint).ui
        case .popup: return (t.sidebar ?? Fill([Hex("#141418")!])).ui
        }
    }
}

extension View {
    func themedButton(_ corner: CGFloat) -> some View { modifier(Surface(role: .button, corner: corner)) }
    func themedSelection(_ corner: CGFloat) -> some View { modifier(Surface(role: .selection, corner: corner)) }
    func themedPopup(_ corner: CGFloat) -> some View { modifier(Surface(role: .popup, corner: corner)) }
}

/// Minimise, maximise and close, drawn the way old Windows did and wired to the real window.
struct RetroWindowButtons: View {
    weak var window: NSWindow?
    @ObservedObject private var themes = Themes.shared

    var body: some View {
        if let style = themes.current.windowButtons {
            let xp = style == .windowsXP
            HStack(spacing: xp ? 2 : 0) {
                button("Minimise", xp) { window?.miniaturize(nil) }
                button("Maximise", xp) { window?.zoom(nil) }
                button("Close", xp) { window?.close() } // performClose needs the real button, which is hidden
                    .padding(.leading, xp ? 0 : 2)
            }
            .padding(.trailing, 8)
        }
    }

    private func button(_ name: String, _ xp: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Canvas { ctx, s in
                let ink = GraphicsContext.Shading.color(xp ? .white : .black), c = CGPoint(x: s.width / 2, y: s.height / 2)
                switch name {
                case "Minimise": ctx.fill(Path(CGRect(x: c.x - 4, y: c.y + 2, width: 6, height: 2)), with: ink)
                case "Maximise":
                    ctx.stroke(Path(CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: ink, lineWidth: 1)
                    ctx.fill(Path(CGRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 2)), with: ink)
                default:
                    var x = Path()
                    x.move(to: CGPoint(x: c.x - 3.5, y: c.y - 3.5)); x.addLine(to: CGPoint(x: c.x + 3.5, y: c.y + 3.5))
                    x.move(to: CGPoint(x: c.x + 3.5, y: c.y - 3.5)); x.addLine(to: CGPoint(x: c.x - 3.5, y: c.y + 3.5))
                    ctx.stroke(x, with: ink, lineWidth: 1.8)
                }
            }
            .frame(width: xp ? 21 : 18, height: xp ? 21 : 16)
            .background {
                if xp {
                    RoundedRectangle(cornerRadius: 4).fill(LinearGradient(
                        colors: name == "Close" ? [Hex("#f0a088")!.ui, Hex("#d8441c")!.ui, Hex("#b02a08")!.ui] : [Hex("#8ab4ff")!.ui, Hex("#2f6be6")!.ui, Hex("#1c4fc4")!.ui],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
                    RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.85), lineWidth: 1)
                } else {
                    Hex("#c0c0c0")!.ui
                    Bevel()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .help(name)
    }
}
