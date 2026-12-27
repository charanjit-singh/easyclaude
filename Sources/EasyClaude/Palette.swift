import AppKit
import SwiftUI

struct PaletteItem: Identifiable {
    let id: String
    let title: String
    var detail = ""
    var icon: String?
    var group: Agent.Group?
    var shortcut = ""
    /// Left out until something is typed, to keep the opening list short.
    var whenTyped = false
    let run: () -> Void
}

/// Ranks how well `query` matches `text`: whole prefix, then word start, then substring,
/// then letters in order ("dkm" finds "dark-mode"). nil means no match.
func fuzzyScore(_ query: String, _ text: String) -> Int? {
    let q = query.lowercased(), t = text.lowercased()
    if q.isEmpty { return 0 }
    if t.hasPrefix(q) { return 1000 - t.count }
    if let r = t.range(of: q) {
        let startsWord = !(t[t.index(before: r.lowerBound)].isLetter || t[t.index(before: r.lowerBound)].isNumber)
        return (startsWord ? 800 : 600) - t.count
    }
    var score = 300, at = t.startIndex, last: String.Index?
    for ch in q where ch != " " {
        guard let hit = t[at...].firstIndex(of: ch) else { return nil }
        if let last { score -= min(t.distance(from: last, to: hit) - 1, 20) * 4 }
        last = hit
        at = t.index(after: hit)
    }
    return score - t.count
}

final class PaletteModel: ObservableObject {
    @Published var query = "" { didSet { selected = 0 } }
    @Published var selected = 0
    let items: [PaletteItem]
    init(items: [PaletteItem]) { self.items = items }

    var results: [PaletteItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return items.filter { !$0.whenTyped } }
        return items.enumerated()
            .compactMap { i, item -> (PaletteItem, Int, Int)? in
                // A folder match counts, but never beats the same match in a name.
                let best = [fuzzyScore(q, item.title), fuzzyScore(q, item.detail).map { $0 - 250 }].compactMap { $0 }.max()
                return best.map { (item, $0, i) }
            }
            .sorted { ($1.1, $0.2) < ($0.1, $1.2) }
            .map(\.0)
    }

    func move(_ d: Int) {
        let n = results.count
        if n > 0 { selected = (selected + d + n) % n }
    }
}

struct PaletteView: View {
    @ObservedObject var model: PaletteModel
    let choose: (PaletteItem) -> Void
    let dismiss: () -> Void
    @FocusState private var focused: Bool
    @ObservedObject private var themes = Themes.shared
    private var theme: Theme { themes.current }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.25).ignoresSafeArea().contentShape(Rectangle()).onTapGesture(perform: dismiss)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundColor(theme.ink.opacity(theme.faint(0.5)))
                    TextField("Go to an agent or run a command", text: $model.query)
                        .textFieldStyle(.plain)
                        .focused($focused)
                }
                .font(theme.font(18))
                .padding(.horizontal, 18)
                .frame(height: 54)
                let results = model.results
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 1) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { i, item in
                                row(item, selected: i == model.selected)
                                    .id(item.id)
                                    .onTapGesture { choose(item) }
                            }
                            if results.isEmpty {
                                Text("No matches").foregroundColor(theme.ink.opacity(theme.faint(0.4))).padding(.vertical, 16)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                    }
                    .frame(height: min(CGFloat(max(results.count, 1)) * 37 + 10, 350))
                    .onChange(of: model.selected) { i in
                        if results.indices.contains(i) { proxy.scrollTo(results[i].id) }
                    }
                }
            }
            .frame(width: 540)
            // Glass alone lets terminal text show through; the dark fill keeps results readable.
            .background { if theme.look == .glass { RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(white: 0.09).opacity(0.86)) } }
            .themedPopup(22)
            .shadow(color: .black.opacity(0.5), radius: 40, y: 18)
            .padding(.top, 96)
        }
        .foregroundColor(theme.ink)
        .environment(\.colorScheme, theme.scheme)
        .onAppear { focused = true }
    }

    private func row(_ item: PaletteItem, selected: Bool) -> some View {
        let ink = selected ? theme.selectedInk : theme.ink
        return HStack(spacing: 9) {
            Group {
                if let g = item.group { StatusDot(group: g) }
                if let icon = item.icon { Image(systemName: icon).font(.system(size: 12)).foregroundColor(ink.opacity(theme.faint(0.6))) }
            }
            .frame(width: 18, height: 16)
            Text(item.title).foregroundColor(ink).lineLimit(1)
            Text(item.detail).foregroundColor(ink.opacity(theme.faint(0.35))).lineLimit(1)
            Spacer()
            Text(item.shortcut).foregroundColor(ink.opacity(theme.faint(0.35)))
        }
        .font(theme.font(14))
        .padding(.horizontal, 11)
        .frame(height: 36)
        .background {
            if selected {
                if theme.look == .glass { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.13)) }
                else { Color.clear.themedSelection(12) }
            }
        }
        .contentShape(Rectangle())
    }
}
