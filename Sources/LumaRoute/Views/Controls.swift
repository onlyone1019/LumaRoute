import SwiftUI
import LumaRouteCore

enum LumaControl {
    /// Matches the height of native `.large` capsule controls so mixed rows line up.
    static let height: CGFloat = 28
}

struct LumaTextFieldStyle: TextFieldStyle {
    /// Room kept free at the trailing edge for an accessory laid over the field, such as a browse button.
    let trailingPadding: CGFloat
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled

    init(trailingPadding: CGFloat = 12) { self.trailingPadding = trailingPadding }

    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration.textFieldStyle(.plain).focused($focused)
            .font(.system(size:13))
            .padding(.leading,12).padding(.trailing,trailingPadding)
            .frame(height:LumaControl.height)
            .background(LumaPalette.tile,in:Capsule())
            .overlay {
                if focused { Capsule().stroke(LumaPalette.accent,lineWidth:2) }
            }
            .opacity(enabled ? 1:0.45)
    }
}

/// Keep a bounded, readable label while AppKit presents the actual menu.
struct LumaMenu<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Menu {
            content
        } label: {
            HStack(spacing:8) {
                Text(title).lineLimit(1).truncationMode(.middle).frame(maxWidth:.infinity,alignment:.leading)
                Image(systemName:"chevron.up.chevron.down").font(.system(size:9,weight:.bold)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .font(.system(size:13))
            .foregroundStyle(.primary)
            .padding(.horizontal,12)
            .frame(height:LumaControl.height)
            .background(LumaPalette.tile,in:Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? 1:0.45)
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(title)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal:false,vertical:true)
    }
}

/// Pull-down action menu: compact content-hugging pill with a single downward chevron (macOS HIG).
struct LumaActionMenu<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Menu {
            content
        } label: {
            HStack(spacing:6) {
                Text(title).lineLimit(1)
                Image(systemName:"chevron.down").font(.system(size:9,weight:.bold)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .font(.system(size:13))
            .foregroundStyle(.primary)
            .padding(.horizontal,12)
            .frame(height:LumaControl.height)
            .background(LumaPalette.tile,in:Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? 1:0.45)
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(title)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// The inline Picker retains native selection checkmarks and keyboard navigation.
struct LumaPicker<Selection: Hashable, Options: View>: View {
    let title: String
    @Binding var selection: Selection
    let value: String
    var showsLabel = false
    @ViewBuilder var content: Options

    init(_ title: String,selection: Binding<Selection>,value: String,showsLabel: Bool = false,@ViewBuilder content: () -> Options) {
        self.title = title; _selection = selection; self.value = value; self.showsLabel = showsLabel; self.content = content()
    }

    var body: some View {
        if showsLabel {
            HStack(spacing:12) {
                Text(title).frame(minWidth:88,alignment:.leading)
                menu
            }
        } else {
            menu
        }
    }

    private var menu: some View {
        LumaMenu(title:value) {
            Picker(title,selection:$selection) { content }.pickerStyle(.inline).labelsHidden()
        }
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .help(value)
    }
}

struct LumaSegmentOption<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    var id: Value { value }

    init(_ label: String, value: Value) {
        self.label = label
        self.value = value
    }
}

extension LumaSegmentOption: Sendable where Value: Sendable {}

/// Neutral tonal segmented control so accent blue remains reserved for primary action buttons.
struct LumaSegmentedControl<Selection: Hashable>: View {
    let title: String
    @Binding var selection: Selection
    let options: [LumaSegmentOption<Selection>]
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @Namespace private var indicatorNamespace
    @FocusState private var focusedOption: Selection?
    @State private var hovered: Selection?

    init(_ title: String, selection: Binding<Selection>, options: [LumaSegmentOption<Selection>]) {
        assert(Set(options.map(\.value)).count == options.count, "LumaSegmentedControl options must have unique values")
        self.title = title
        _selection = selection
        self.options = options
    }

    private var isWindowActive: Bool { activeState != .inactive }

    private var selectedFill: Color {
        if colorScheme == .dark {
            return Color.white.opacity(isWindowActive ? 0.16 : 0.10)
        }
        return Color(nsColor: .controlBackgroundColor).opacity(isWindowActive ? 1 : 0.65)
    }

    private var selectedStroke: Color {
        if colorScheme == .dark {
            return Color.white.opacity(isWindowActive ? 0.10 : 0.06)
        }
        return LumaPalette.hairline.opacity(isWindowActive ? 1 : 0.6)
    }

    private func labelColor(isSelected: Bool, isHovered: Bool) -> Color {
        if !isWindowActive {
            return isSelected ? Color.primary.opacity(0.72) : Color.secondary.opacity(0.75)
        }
        return isSelected || isHovered ? .primary : .secondary
    }

    private func stepSelection(by delta: Int) -> KeyPress.Result {
        guard enabled, let currentIndex = options.firstIndex(where: { $0.value == selection }) else {
            return .ignored
        }
        let nextIndex = max(0, min(options.count - 1, currentIndex + delta))
        guard nextIndex != currentIndex else { return .handled }
        let nextValue = options[nextIndex].value
        selection = nextValue
        focusedOption = nextValue
        return .handled
    }

    var body: some View {
        if !options.isEmpty {
            HStack(spacing: 2) {
                ForEach(options) { option in
                    let isSelected = selection == option.value
                    let isHovered = enabled && hovered == option.value
                    let isFocused = enabled && focusedOption == option.value
                    Button {
                        guard selection != option.value else { return }
                        selection = option.value
                    } label: {
                        Text(option.label)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                            .hidden()
                            .accessibilityHidden(true)
                            .overlay {
                                Text(option.label)
                                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                                    .foregroundStyle(labelColor(isSelected: isSelected, isHovered: isHovered))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: LumaControl.height - 4)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(selectedFill)
                                        .overlay(Capsule().strokeBorder(selectedStroke, lineWidth: 0.5))
                                        .matchedGeometryEffect(id: "selection", in: indicatorNamespace)
                                } else if isHovered {
                                    Capsule().fill(Color.primary.opacity(0.045))
                                }
                            }
                            .overlay {
                                if isFocused {
                                    Capsule().strokeBorder(LumaPalette.accent, lineWidth: 1.5)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .focused($focusedOption, equals: option.value)
                    .onHover { inside in
                        guard enabled else { hovered = nil; return }
                        if inside { hovered = option.value }
                        else if hovered == option.value { hovered = nil }
                    }
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                }
            }
            .padding(2)
            .frame(height: LumaControl.height)
            .background(LumaPalette.tile, in: Capsule())
            .fixedSize()
            .opacity(enabled ? 1 : 0.45)
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: selection)
            .onKeyPress(.leftArrow) { stepSelection(by: -1) }
            .onKeyPress(.rightArrow) { stepSelection(by: 1) }
            .onChange(of: enabled) { _, isEnabled in
                if !isEnabled {
                    hovered = nil
                    focusedOption = nil
                }
            }
            .onDisappear {
                hovered = nil
                focusedOption = nil
            }
            .accessibilityRepresentation {
                Picker(title, selection: $selection) {
                    ForEach(options) { option in
                        Text(option.label).tag(option.value)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
    }
}

struct RuleOrderButtons: View {
    var itemLabel: String = L10n.t("nav.rules")
    var canMoveUp: Bool
    var canMoveDown: Bool
    var moveUp: () -> Void
    var moveDown: () -> Void

    var body: some View {
        HStack(spacing:2) {
            Button(action:moveUp) { Image(systemName:"chevron.up").frame(width:26,height:LumaControl.height) }
                .disabled(!canMoveUp).help(L10n.f("action.move_up", itemLabel)).accessibilityLabel(L10n.f("action.move_up", itemLabel))
            Button(action:moveDown) { Image(systemName:"chevron.down").frame(width:26,height:LumaControl.height) }
                .disabled(!canMoveDown).help(L10n.f("action.move_down", itemLabel)).accessibilityLabel(L10n.f("action.move_down", itemLabel))
        }.buttonStyle(.borderless)
    }
}
