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
