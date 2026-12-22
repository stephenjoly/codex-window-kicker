import SwiftUI
import WindowKickerCore

/// The four destinations are always available, including disconnected
/// subscriptions. Selecting a tab never edits a subscription or reads a CLI.
struct SubscriptionTabs: View {
    @Binding var selection: ProviderSource?
    @ViewState private var hovered: Int?
    @FocusState private var focused: Int?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.layoutDirection) private var direction

    private static let sources: [ProviderSource?] = [nil] + ProviderSource.allCases.map(Optional.some)

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Self.sources.indices, id: \.self) { index in
                tab(index)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Subscriptions")
    }

    private func tab(_ index: Int) -> some View {
        let source = Self.sources[index]
        let selected = selection == source
        let name = source == .codex ? "ChatGPT" : source?.title ?? "Overview"
        let ink = selected ? Color.white : Color.primary.opacity(contrast == .increased ? 1 : 0.73)
        let highlight = contrast == .increased ? Color(red: 0, green: 0.28, blue: 0.65)
                                              : Color(red: 0, green: 0.40, blue: 0.88)
        return Button {
            selection = source
        } label: {
            VStack(spacing: 3) {
                Group {
                    if let source {
                        SubscriptionMark(source: source, tint: ink)
                    } else {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                }
                .frame(width: 15, height: 15)
                Text(name).font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                    .lineLimit(1).fixedSize()
            }
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, minHeight: 41)
            .background(selected ? highlight : Color.primary.opacity(hovered == index ? 0.075 : 0),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused, equals: index)
        .onHover { inside in
            if inside { hovered = index }
            else if hovered == index { hovered = nil }
        }
        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
        .onKeyPress(.leftArrow) { move(from: index, by: direction == .leftToRight ? -1 : 1) }
        .onKeyPress(.rightArrow) { move(from: index, by: direction == .leftToRight ? 1 : -1) }
        .accessibilityLabel(source?.title ?? "Overview")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("Show \(name), Command \(index + 1)")
        .help("\(source?.title ?? name) (⌘\(index + 1))")
    }

    private func move(from index: Int, by delta: Int) -> KeyPress.Result {
        let count = Self.sources.count
        let next = (index + count + delta) % count
        selection = Self.sources[next]
        focused = next
        return .handled
    }
}
