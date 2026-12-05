import SwiftUI
import LumaRouteCore

struct NodePickerOption: Identifiable, Hashable {
    let id: String
    let name: String
    let subtitle: String?
    let delay: Int?
    let failed: Bool
    let isGroup: Bool

    init(name: String, subtitle: String? = nil, delay: Int? = nil, failed: Bool = false, isGroup: Bool = false) {
        self.id = name
        self.name = name
        self.subtitle = subtitle
        self.delay = delay
        self.failed = failed
        self.isGroup = isGroup
    }
}

struct NodePickerButton: View {
    let title: String
    let value: String
    let selectedName: String
    let options: [NodePickerOption]
    var showsLabel = true
    let onSelect: (String) -> Void

    @State private var presented = false
    @State private var search = ""
    @Environment(\.isEnabled) private var enabled

    private var filtered: [NodePickerOption] {
        let keyword = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return options }
        return options.filter {
            $0.name.localizedCaseInsensitiveContains(keyword) ||
            L10n.displayGroupName($0.name).localizedCaseInsensitiveContains(keyword) ||
            ($0.subtitle?.localizedCaseInsensitiveContains(keyword) == true)
        }
    }

    var body: some View {
        Group {
            if showsLabel {
                HStack(spacing: 12) {
                    Text(title).frame(minWidth: 88, alignment: .leading)
                    trigger
                }
            } else {
                trigger
            }
        }
    }

    private var trigger: some View {
        Button {
            search = ""
            presented.toggle()
        } label: {
            HStack(spacing: 8) {
                Text(value).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
            .font(.system(size: 13))
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .frame(height: LumaControl.height)
            .background(LumaPalette.tile, in: Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .help(value)
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(spacing: 10) {
                SearchField(placeholder: L10n.t("node_picker.search"), text: $search)
                if filtered.isEmpty {
                    Text(options.isEmpty ? L10n.t("node_picker.empty") : L10n.t("node_picker.no_match"))
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 96)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(filtered) { option in
                                NodePickerRow(option: option, selected: option.name == selectedName) {
                                    onSelect(option.name)
                                    presented = false
                                }
                            }
                        }
                    }.frame(maxHeight: 280)
                }
            }
            .padding(12)
            .frame(width: 360)
        }
    }
}

private struct NodePickerRow: View {
    let option: NodePickerOption
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LumaPalette.accent)
                    .opacity(selected ? 1 : 0)
                    .frame(width: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.displayGroupName(option.name)).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                    if let subtitle = option.subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if option.isGroup {
                    Text(L10n.t("proxies.tab.groups")).font(.system(size: 11)).foregroundStyle(.secondary)
                } else if option.delay != nil || option.failed {
                    LatencyChip(delay: option.delay, failed: option.failed)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? LumaPalette.accent.opacity(0.14) : hovering ? LumaPalette.tile : Color.clear, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
