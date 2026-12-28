import AppKit
import SwiftUI

/// A themed card floating over the window. Clicking outside closes it.
struct OverlayCard<Content: View>: View {
    var width: CGFloat
    var top: CGFloat = 96
    let dismiss: () -> Void
    @ViewBuilder let content: () -> Content
    @ObservedObject private var themes = Themes.shared

    var body: some View {
        let theme = themes.current
        ZStack(alignment: .top) {
            Color.black.opacity(0.25).ignoresSafeArea().contentShape(Rectangle()).onTapGesture(perform: dismiss)
            content()
                .frame(maxWidth: width)
                .background { if theme.look == .glass { RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(white: 0.09).opacity(0.9)) } }
                .themedPopup(22)
                .shadow(color: .black.opacity(0.5), radius: 40, y: 18)
                .padding(.top, top).padding([.horizontal, .bottom], 24)
        }
        .foregroundColor(theme.ink)
        .environment(\.colorScheme, theme.scheme)
    }
}

/// A button for cards, in the theme's style.
struct CardButton: View {
    let title: String
    var icon: String?
    var primary = false
    var disabled = false
    let action: () -> Void
    @ObservedObject private var themes = Themes.shared

    var body: some View {
        let theme = themes.current
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.system(size: 11)) }
                Text(title).lineLimit(1)
            }
            .font(theme.font(12.5, primary ? .semibold : .medium))
            .foregroundColor(primary ? theme.selectedInk : theme.buttonInk)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(CardButtonFill(primary: primary, glass: theme.look == .glass))
        .opacity(disabled ? 0.4 : 1)
        .disabled(disabled)
    }
}

private struct CardButtonFill: ViewModifier {
    let primary: Bool
    let glass: Bool
    func body(content: Content) -> some View {
        if glass {
            content.background(Capsule().fill(primary ? Color.accentColor : Color.white.opacity(0.12)))
        } else if primary {
            content.themedSelection(14)
        } else {
            content.themedButton(14)
        }
    }
}
