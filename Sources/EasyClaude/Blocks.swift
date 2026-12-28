import AppKit
import SwiftUI

/// Everything an extension can draw. See docs/EXTENSIONS.md.
struct BlockList: View {
    let items: [ExtensionOutput.Item]
    let ext: ExtensionHost.Ext
    let host: ExtensionHost

    var body: some View {
        ForEach(items.indices, id: \.self) { i in
            BlockView(item: items[i], ext: ext, host: host)
        }
    }
}

private struct BlockView: View {
    let item: ExtensionOutput.Item
    let ext: ExtensionHost.Ext
    let host: ExtensionHost
    @ObservedObject private var themes = Themes.shared
    private var theme: Theme { themes.current }
    private var size: CGFloat { 13 }
    private var faint: Color { theme.look == .glass ? .secondary : theme.ink.opacity(theme.faint(0.5)) }
    private var command: ExtensionOutput.Option { item.command }
    private func run(_ value: String? = nil) { host.perform(command, in: ext, value: value) }

    var body: some View {
        switch item.type {
        case "meter": Meter(label: item.label, value: item.value ?? 0, detail: item.detail)
        case "menu": menu
        case "list":
            VStack(spacing: 0) { ForEach((item.options ?? []).indices, id: \.self) { i in choice(item.options![i]) } }
        case "heading":
            Text(item.label).font(theme.font(size - 1, .semibold)).foregroundColor(faint).padding(.top, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
        case "markdown":
            Text((try? AttributedString(markdown: item.text ?? item.label, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(item.text ?? item.label))
                .font(theme.font(size)).lineSpacing(3).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case "buttons":
            HStack(spacing: 8) {
                ForEach((item.options ?? []).indices, id: \.self) { i in
                    let o = item.options![i]
                    CardButton(title: o.title, icon: o.icon, primary: o.active == true, disabled: !o.isRunnable) { host.perform(o, in: ext) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case "input": InputBlock(item: item, size: size) { run($0) }
        case "toggle":
            Toggle(isOn: Binding(get: { item.active == true }, set: { run($0 ? "on" : "off") })) { line() }
                .toggleStyle(.switch).controlSize(.mini).disabled(!command.isRunnable)
        case "code": CodeBlock(text: item.text ?? "", diff: item.language == "diff")
        case "chart": Chart(item: item, size: size)
        case "image":
            if let path = item.path, let image = NSImage(contentsOfFile: (path as NSString).expandingTildeInPath) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: min(image.size.width, 900))
                    .clipShape(RoundedRectangle(cornerRadius: theme.radius(8), style: .continuous))
                    .accessibilityLabel(item.label)
            } else {
                line()
            }
        case "divider": Rectangle().fill(theme.ink.opacity(0.14)).frame(height: 1).padding(.vertical, 3)
        case "group": GroupBlock(item: item, ext: ext, host: host, size: size)
        default:
            // "text", "row" and any kind this version doesn't know. Anything with a command can be clicked.
            if command.isRunnable { RowButton(help: item.note ?? item.label, action: { run() }) { line(chevron: item.page != nil) } } else { line().padding(.vertical, 3) }
        }
    }

    @ViewBuilder private func choice(_ o: ExtensionOutput.Option) -> some View {
        let label = HStack(spacing: 7) {
            Image(systemName: o.active == true ? "checkmark" : o.icon ?? "circle").font(.system(size: 11, weight: .semibold))
                .opacity(o.active == true || o.icon != nil ? 1 : 0).frame(width: 16)
            Text(o.title).lineLimit(1)
            Spacer(minLength: 6)
            if let d = o.detail { Text(d).font(theme.font(11.5)).foregroundColor(faint).lineLimit(1) }
            if o.options != nil || o.page != nil { Image(systemName: "chevron.right").font(.system(size: 9)).foregroundColor(faint) }
        }.font(theme.font(size))
        if o.isDivider {
            Rectangle().fill(theme.ink.opacity(0.14)).frame(height: 1).padding(.vertical, 5)
        } else if let inner = o.options {
            Menu { OptionList(options: inner) { host.perform($0, in: ext) } } label: { label.padding(.vertical, 5).contentShape(Rectangle()) }
                .menuStyle(.button).buttonStyle(.plain).disabled(o.disabled == true)
        } else if o.isRunnable {
            RowButton(help: o.title, action: { host.perform(o, in: ext) }) { label }
        } else {
            label.padding(.vertical, 5).opacity(o.active == true ? 1 : 0.5)
        }
    }

    private var menu: some View {
        VStack(spacing: 5) {
            Menu { OptionList(options: item.options ?? []) { host.perform($0, in: ext) } } label: { line(icon: "chevron.up.chevron.down").contentShape(Rectangle()) }
                .menuStyle(.button)
                .buttonStyle(.plain)
            if let v = item.value { Bar(value: v) }
        }
    }

    private func line(chevron: Bool = false, icon trailing: String? = nil) -> some View {
        HStack(spacing: 7) {
            if let icon = item.icon { Image(systemName: icon).font(.system(size: size - 1)).foregroundColor(item.tint ?? faint).frame(width: 16) }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.label).lineLimit(1)
                if let note = item.note { Text(note).font(theme.font(size - 2)).foregroundColor(faint).lineLimit(1).truncationMode(.head) }
            }
            Spacer(minLength: 6)
            if let d = item.detail { Text(d).monospacedDigit().foregroundColor(item.icon == nil ? item.tint ?? faint : faint).lineLimit(1) }
            if let trailing = trailing ?? (chevron ? "chevron.right" : nil) { Image(systemName: trailing).font(.system(size: 9)).foregroundColor(faint) }
        }
        .font(theme.font(size))
    }
}

private struct RowButton<Content: View>: View {
    let help: String
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hover = false

    var body: some View {
        let theme = Themes.shared.current
        Button(action: action) {
            content().padding(.vertical, 5).padding(.horizontal, 8).contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: theme.radius(8), style: .continuous).fill(theme.ink.opacity(hover ? 0.09 : 0)))
        }
        .buttonStyle(.plain)
        // The highlight reaches past the text, so rows still line up with everything else.
        .padding(.horizontal, -8)
        .onHover { hover = $0 }
        .help(help)
    }
}

private struct InputBlock: View {
    let item: ExtensionOutput.Item
    let size: CGFloat
    let submit: (String) -> Void
    @State private var text = ""
    @ObservedObject private var themes = Themes.shared

    var body: some View {
        let theme = themes.current
        TextField(item.label, text: $text, axis: .vertical)
            .textFieldStyle(.plain).font(theme.font(size)).lineLimit(1...5)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: theme.radius(10), style: .continuous).fill(theme.ink.opacity(0.09)))
            .onSubmit {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                text = ""
                submit(t)
            }
    }
}

private struct CodeBlock: View {
    let text: String
    let diff: Bool
    @ObservedObject private var themes = Themes.shared

    var body: some View {
        let theme = themes.current, all = text.components(separatedBy: "\n"), lines = Array(all.prefix(3000))
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(lines.indices, id: \.self) { i in
                let l = lines[i]
                Text(l.isEmpty ? " " : l)
                    .font(Font(theme.terminalFont(11.5)))
                    .foregroundColor(.white.opacity(diff && l.hasPrefix("@@") ? 0.45 : 0.92))
                    .padding(.horizontal, 10).padding(.vertical, 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(!diff ? .clear : l.hasPrefix("+") ? Color.green.opacity(0.17) : l.hasPrefix("-") ? Color.red.opacity(0.2) : .clear)
            }
            if all.count > lines.count { Text("\(all.count - lines.count) more lines").font(theme.font(11)).foregroundColor(.white.opacity(0.5)).padding(10) }
        }
        .textSelection(.enabled)
        .padding(.vertical, 6)
        .background(theme.terminal?.background.map { Color(nsColor: $0.solid) } ?? Color.black.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: theme.radius(8), style: .continuous))
    }
}

private struct Chart: View {
    let item: ExtensionOutput.Item
    let size: CGFloat
    @ObservedObject private var themes = Themes.shared

    var body: some View {
        let theme = themes.current, values = item.values ?? [], top = max(values.max() ?? 0, 0.0001), color = item.tint ?? theme.progress?.ui ?? theme.ink
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(item.label)
                Spacer()
                if let d = item.detail { Text(d).opacity(theme.faint(0.5)) }
            }
            .font(theme.font(size))
            Canvas { ctx, s in
                let step = s.width / CGFloat(max(values.count, 1)), width = max(step - 2, 1)
                for (i, v) in values.enumerated() {
                    let h = max(CGFloat(max(v, 0) / top) * s.height, 1)
                    ctx.fill(Path(roundedRect: CGRect(x: CGFloat(i) * step, y: s.height - h, width: width, height: h), cornerRadius: min(theme.radius(2), width / 2)), with: .color(color.opacity(0.85)))
                }
            }
            .frame(height: 44)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct GroupBlock: View {
    let item: ExtensionOutput.Item
    let ext: ExtensionHost.Ext
    let host: ExtensionHost
    let size: CGFloat
    @State private var open: Bool?
    @ObservedObject private var themes = Themes.shared

    var body: some View {
        let theme = themes.current, isOpen = open ?? (item.collapsed != true)
        VStack(alignment: .leading, spacing: 4) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open = !isOpen } } label: {
                HStack(spacing: 6) {
                    Text(item.label)
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(isOpen ? 90 : 0))
                    Spacer()
                    if let d = item.detail { Text(d) }
                }
                .font(theme.font(size - 1, .semibold)).foregroundColor(theme.ink.opacity(theme.faint(0.55))).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen { BlockList(items: item.items ?? [], ext: ext, host: host) }
        }
    }
}

/// One row at the foot of the sidebar, however many extensions there are. Each opens in the panel.
struct ExtensionStrip: View {
    @ObservedObject var host: ExtensionHost

    var body: some View {
        // Icons lose their text before anything is cut off.
        ViewThatFits(in: .horizontal) {
            row(text: true, spread: host.visible.count > 2)
            row(text: false, spread: host.visible.count > 2)
            ScrollView(.horizontal, showsIndicators: false) { row(text: false) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
    }

    /// Three or more fill the width. One or two would look lost that way.
    private func row(text: Bool, spread: Bool = false) -> some View {
        HStack(spacing: 0) {
            ForEach(host.visible) { e in
                if e.id != host.visible.first?.id { if spread { Spacer(minLength: 2) } else { Color.clear.frame(width: 2, height: 1) } }
                Chip(host: host, ext: e, text: text)
            }
        }
    }
}

private struct Chip: View {
    @ObservedObject var host: ExtensionHost
    let ext: ExtensionHost.Ext
    let text: Bool
    @State private var hover = false
    @ObservedObject private var themes = Themes.shared

    var body: some View {
        let theme = themes.current, out = host.output[ext.id], failed = host.errors[ext.id] != nil, on = host.open == ext.id
        let value = failed ? nil : out?.value, warm = value.flatMap { Meter.warning($0, theme) }
        Button { host.toggle(panel: ext.id) } label: {
            HStack(spacing: 5) {
                if let value {
                    ZStack {
                        Circle().stroke(theme.ink.opacity(0.18), lineWidth: 2.5)
                        Circle().trim(from: 0, to: min(max(value, 0), 100) / 100)
                            .stroke(warm ?? theme.progress?.ui ?? theme.ink, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
                    }
                    .frame(width: 13, height: 13)
                } else {
                    Image(systemName: failed ? "exclamationmark.triangle" : out?.icon ?? "puzzlepiece.extension").font(.system(size: 12))
                }
                if text, !failed, let s = out?.status { Text(s).font(theme.font(11.5)).monospacedDigit().lineLimit(1).fixedSize() }
            }
            .foregroundColor(failed ? .orange : theme.ink.opacity(on || hover ? 1 : max(theme.faint(0.6), 0.6)))
            .padding(.horizontal, 7).frame(minWidth: 28, minHeight: 26)
            .background(RoundedRectangle(cornerRadius: theme.radius(8), style: .continuous).fill(theme.ink.opacity(on ? 0.14 : hover ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(host.errors[ext.id] ?? [host.title(ext), out?.status].compactMap { $0 }.joined(separator: ": "))
        .accessibilityLabel([host.title(ext), out?.status].compactMap { $0 }.joined(separator: ", "))
    }
}

/// The right side of the window, drawn by one extension at a time.
struct SidePanel: View {
    @ObservedObject var host: ExtensionHost
    @ObservedObject private var themes = Themes.shared
    private var theme: Theme { themes.current }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let e = host.openExt {
                if let error = host.panelError ?? host.errors[e.id] {
                    Text(error).font(theme.font(12.5)).foregroundColor(.orange).textSelection(.enabled).padding(.horizontal, 16).padding(.bottom, 10)
                }
                ScrollView(showsIndicators: false) {
                    // Lazy, because a page can hold a long list.
                    LazyVStack(alignment: .leading, spacing: 5) { BlockList(items: host.content?.items ?? [], ext: e, host: host) }
                        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 16)
                }
                .id(e.id + "/" + (host.pages.last?.id ?? ""))
                if let footer = host.content?.footer, !footer.isEmpty {
                    VStack(alignment: .leading, spacing: 8) { BlockList(items: footer, ext: e, host: host) }.padding(12)
                }
            } else {
                Text("Nothing to show here.").font(theme.font(12.5)).opacity(theme.faint(0.5)).padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { if let fill = theme.sidebar { Rectangle().fill(fill.ui) } }
        .foregroundColor(theme.look == .glass ? nil : theme.ink)
        .environment(\.colorScheme, theme.scheme)
    }

    private var header: some View {
        HStack(spacing: 6) {
            if let page = host.pages.last {
                icon("chevron.left", "Back", action: host.back)
                Text(page.title).lineLimit(1).truncationMode(.middle).help(page.title)
            } else {
                Text(host.openExt.map(host.title) ?? "").lineLimit(1)
            }
            Spacer(minLength: 4)
            icon("xmark", "Close (⌘I)", action: host.closePanel)
        }
        .font(theme.font(13, .semibold))
        .padding(.leading, host.pages.isEmpty ? 16 : 8).padding(.trailing, 10)
        .frame(height: 38)
    }

    private func icon(_ name: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).opacity(theme.faint(0.6)).help(help).accessibilityLabel(help)
    }
}
