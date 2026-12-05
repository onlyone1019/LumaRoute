import SwiftUI
import LumaRouteCore

struct CustomRuleRowView: View {
    @Binding var rule: CustomRule
    let routingTargets: [(name: String, label: String)]
    let allGroups: [CustomRuleGroup]
    let groupID: UUID?
    let dragEnabled: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onMoveToGroup: (UUID?) -> Void
    let onDelete: () -> Void
    let onDropRule: (UUID) -> Bool

    @State private var isDropTargeted = false

    private var typeWidth: CGFloat { groupID == nil ? 140 : 124 }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                dragHandle
                Toggle(L10n.t("routing_sheet.enable_rule"), isOn: $rule.enabled)
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .frame(width: 24)
            }
            LumaPicker(
                L10n.t("rules.col.type"),
                selection: $rule.type,
                value: CompositionRouting.types.first { $0.value == rule.type }?.label ?? rule.type
            ) {
                Text(L10n.t("rule_type.domain")).tag("DOMAIN")
                Text(L10n.t("rule_type.domain_suffix_short")).tag("DOMAIN-SUFFIX")
                Text(L10n.t("rule_type.domain_keyword")).tag("DOMAIN-KEYWORD")
                Text(L10n.t("rule_type.ip_cidr_short")).tag("IP-CIDR")
                Text(L10n.t("rule_type.ip_cidr6_short")).tag("IP-CIDR6")
                Text(L10n.t("rule_type.geoip")).tag("GEOIP")
                Text(L10n.t("rule_type.geosite")).tag("GEOSITE")
                Text(L10n.t("rule_type.process_name")).tag("PROCESS-NAME")
                Text(L10n.t("rule_type.process_path_short")).tag("PROCESS-PATH")
            }
            .frame(width: typeWidth)
            .opacity(rule.enabled ? 1 : 0.55)

            TextField(RulePayloadHelper.placeholder(for: rule.type), text: $rule.payload)
                .textFieldStyle(LumaTextFieldStyle())
                .accessibilityLabel(L10n.t("rules.col.payload"))
                .opacity(rule.enabled ? 1 : 0.55)

            LumaPicker(
                L10n.t("rules.col.target"),
                selection: $rule.target,
                value: routingTargets.first { $0.name == rule.target }?.label ?? L10n.displayGroupName(rule.target)
            ) {
                ForEach(routingTargets, id: \.name) { Text($0.label).tag($0.name) }
                if !routingTargets.contains(where: { $0.name == rule.target }) {
                    Text(L10n.f("status.invalid_prefix", L10n.displayGroupName(rule.target))).tag(rule.target)
                }
            }
            .frame(width: 200)
            .opacity(rule.enabled ? 1 : 0.55)

            RuleOrderButtons(
                canMoveUp: canMoveUp,
                canMoveDown: canMoveDown,
                moveUp: onMoveUp,
                moveDown: onMoveDown
            )
            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash").frame(width: 28, height: LumaControl.height)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(L10n.t("rule_row.delete"))
            .accessibilityLabel(L10n.t("rule_row.delete"))
        }
        .padding(.leading, groupID == nil ? 14 : 30)
        .padding(.trailing, 14)
        .padding(.vertical, groupID == nil ? 8 : 5)
        .background {
            if groupID == nil {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(LumaPalette.card)
            }
        }
        .overlay(alignment: .top) {
            if isDropTargeted {
                Capsule()
                    .fill(LumaPalette.accent)
                    .frame(height: 2)
                    .padding(.leading, groupID == nil ? 14 : 36)
                    .padding(.trailing, 14)
            }
        }
        .dropDestination(for: RuleDragItem.self) { items, _ in
            isDropTargeted = false
            guard dragEnabled, let dragged = items.first, dragged.id != rule.id else { return false }
            return onDropRule(dragged.id)
        } isTargeted: { targeted in
            isDropTargeted = dragEnabled && targeted
        }
        .contextMenu {
            if groupID != nil {
                Button(L10n.t("rule_row.move_out")) { onMoveToGroup(nil) }
            }
            let targetGroups = allGroups.filter { $0.id != groupID }
            if !targetGroups.isEmpty {
                Menu(L10n.t("rule_row.move_to_group")) {
                    ForEach(targetGroups) { group in
                        Button(group.name) { onMoveToGroup(group.id) }
                    }
                }
            }
            if groupID != nil || !allGroups.isEmpty { Divider() }
            Button(L10n.t("rule_row.delete"), role: .destructive, action: onDelete)
        }
    }

    @ViewBuilder
    private var dragHandle: some View {
        let icon = Image(systemName: "line.3.horizontal")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(dragEnabled ? Color.secondary.opacity(0.6) : Color.secondary.opacity(0.2))
            .frame(width: 14, height: LumaControl.height)
            .contentShape(Rectangle())
            .help(dragEnabled ? L10n.t("rule_row.drag_help") : L10n.t("rule_row.drag_disabled_help"))
        if dragEnabled {
            icon.draggable(RuleDragItem(id: rule.id)) {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal").font(.system(size: 11)).foregroundStyle(.secondary)
                    Text(rule.payload.isEmpty ? (CompositionRouting.types.first { $0.value == rule.type }?.label ?? rule.type) : rule.payload)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(LumaPalette.tile, in: Capsule())
            }
        } else {
            icon
        }
    }
}

struct RuleFolderActions {
    let toggleExpand: () -> Void
    let toggleGroupEnabled: (Bool) -> Void
    let setGroupTarget: (String) -> Void
    let moveGroupUp: () -> Void
    let moveGroupDown: () -> Void
    let addRuleInGroup: () -> Void
    let renameGroup: () -> Void
    let dissolveGroup: () -> Void
    let deleteGroup: () -> Void
    let moveChildInGroup: (UUID, Int) -> Void
    let moveRuleToGroup: (UUID, UUID?) -> Void
    let deleteRule: (UUID) -> Void
    let dropRuleIntoGroup: (UUID, Int?) -> Bool
}

private struct NoFlashButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

struct RuleFolderCardView: View {
    let group: CustomRuleGroup
    @Binding var children: [CustomRule]
    let visibleChildIDs: Set<UUID>?
    let isExpanded: Bool
    let canToggleExpand: Bool
    let routingTargets: [(name: String, label: String)]
    let allGroups: [CustomRuleGroup]
    let dragEnabled: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let actions: RuleFolderActions

    @State private var isHeaderDropTargeted = false
    @State private var isEmptyBodyDropTargeted = false

    private var isCardDropTargeted: Bool { isHeaderDropTargeted || (isEmptyBodyDropTargeted && children.isEmpty) }
    private var enabledCount: Int { children.filter(\.enabled).count }

    private var checkboxState: RuleGroupCheckbox.StateKind {
        if children.isEmpty || enabledCount == 0 { return .none }
        return enabledCount == children.count ? .all : .partial
    }

    private var countBadge: String {
        if children.isEmpty { return L10n.t("rule_folder.empty") }
        if enabledCount > 0 && enabledCount < children.count {
            return L10n.f("rule_folder.partial_count", enabledCount, children.count)
        }
        return L10n.plural("count.rules", children.count)
    }

    private var previewSummary: String {
        let payloads = children.map { $0.payload.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !payloads.isEmpty else { return "" }
        let shown = payloads.prefix(3).joined(separator: ", ")
        return payloads.count > 3 ? shown + "…" : shown
    }

    private var uniformTarget: String? { CustomRuleFolderLayout.uniformTarget(in: children) }

    private var groupTargetLabel: String {
        if children.isEmpty { return L10n.t("rule_folder.no_rules") }
        if let uniformTarget {
            return routingTargets.first { $0.name == uniformTarget }?.label ?? L10n.f("status.invalid_prefix", uniformTarget)
        }
        return L10n.t("rule_folder.mixed_targets")
    }

    var body: some View {
        VStack(spacing: 0) {
            headerRow
            if isExpanded {
                RowDivider()
                expandedBody
            }
        }
        .background(LumaPalette.card, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay {
            if isCardDropTargeted {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(LumaPalette.accent, lineWidth: 1.5)
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Spacer().frame(width: 14)
                RuleGroupCheckbox(state: checkboxState, disabled: children.isEmpty) {
                    actions.toggleGroupEnabled(checkboxState != .all)
                }
            }

            Button {
                if canToggleExpand { actions.toggleExpand() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(canToggleExpand ? .secondary : .tertiary)
                        .frame(width: 14)
                    Image(systemName: "folder.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(LumaPalette.accent)
                    Text(group.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(countBadge)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(LumaPalette.tile, in: Capsule())
                        .fixedSize()
                    if !isExpanded, !previewSummary.isEmpty {
                        Text(previewSummary)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                }
                .frame(minHeight: LumaControl.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(NoFlashButtonStyle())

            LumaPicker(
                L10n.t("rule_folder.target_picker"),
                selection: Binding<String?>(
                    get: { uniformTarget },
                    set: { next in
                        guard let next else { return }
                        actions.setGroupTarget(next)
                    }
                ),
                value: groupTargetLabel
            ) {
                if uniformTarget == nil {
                    Text(children.isEmpty ? L10n.t("rule_folder.no_rules") : L10n.t("rule_folder.mixed_targets")).tag(Optional<String>.none)
                }
                ForEach(routingTargets, id: \.name) { Text($0.label).tag(Optional<String>.some($0.name)) }
                if let uniformTarget, !routingTargets.contains(where: { $0.name == uniformTarget }) {
                    Text(L10n.f("status.invalid_prefix", uniformTarget)).tag(Optional<String>.some(uniformTarget))
                }
            }
            .frame(width: 200)
            .disabled(children.isEmpty)

            RuleOrderButtons(
                itemLabel: L10n.t("routing_sheet.group"),
                canMoveUp: canMoveUp,
                canMoveDown: canMoveDown,
                moveUp: actions.moveGroupUp,
                moveDown: actions.moveGroupDown
            )

            Menu {
                Button(L10n.t("rule_folder.add_rule_in"), action: actions.addRuleInGroup)
                Button(L10n.t("rule_folder.rename"), action: actions.renameGroup)
                if !children.isEmpty {
                    Button(L10n.t("rule_folder.dissolve"), action: actions.dissolveGroup)
                }
                Divider()
                Button(L10n.t("rules.delete_group.action"), role: .destructive, action: actions.deleteGroup)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 28, height: LumaControl.height)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L10n.t("rule_folder.more"))
            .accessibilityLabel(L10n.t("rule_folder.more"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(isExpanded ? Color.primary.opacity(0.02) : Color.clear)
        .dropDestination(for: RuleDragItem.self) { items, _ in
            isHeaderDropTargeted = false
            guard dragEnabled, let dragged = items.first else { return false }
            return actions.dropRuleIntoGroup(dragged.id, nil)
        } isTargeted: { targeted in
            isHeaderDropTargeted = dragEnabled && targeted
        }
    }

    private var expandedBody: some View {
        VStack(alignment: .leading, spacing: 2) {
            if children.isEmpty {
                Text(isEmptyBodyDropTargeted ? L10n.f("rule_folder.drop_into", group.name) : L10n.t("rule_folder.empty_body_hint"))
                    .font(.system(size: 12))
                    .foregroundStyle(isEmptyBodyDropTargeted ? LumaPalette.accent : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 36)
                    .padding(.trailing, 14)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                    .dropDestination(for: RuleDragItem.self) { items, _ in
                        isEmptyBodyDropTargeted = false
                        guard dragEnabled, let dragged = items.first else { return false }
                        return actions.dropRuleIntoGroup(dragged.id, nil)
                    } isTargeted: { targeted in
                        isEmptyBodyDropTargeted = dragEnabled && targeted
                    }
            } else {
                ForEach(children) { child in
                    if visibleChildIDs == nil || visibleChildIDs?.contains(child.id) == true {
                        let childIndex = children.firstIndex(where: { $0.id == child.id }) ?? 0
                        CustomRuleRowView(
                            rule: childBinding(ruleID: child.id),
                            routingTargets: routingTargets,
                            allGroups: allGroups,
                            groupID: group.id,
                            dragEnabled: dragEnabled,
                            canMoveUp: dragEnabled && childIndex > 0,
                            canMoveDown: dragEnabled && childIndex < children.count - 1,
                            onMoveUp: { actions.moveChildInGroup(child.id, -1) },
                            onMoveDown: { actions.moveChildInGroup(child.id, 1) },
                            onMoveToGroup: { targetGroupID in actions.moveRuleToGroup(child.id, targetGroupID) },
                            onDelete: { actions.deleteRule(child.id) },
                            onDropRule: { draggedID in
                                let currentIdx = children.firstIndex(where: { $0.id == child.id }) ?? childIndex
                                return actions.dropRuleIntoGroup(draggedID, currentIdx)
                            }
                        )
                    }
                }
            }
            Button(action: actions.addRuleInGroup) {
                HStack(spacing: 5) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    Text(L10n.f("rule_folder.add_rule_named", group.name))
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LumaPalette.accent)
                .padding(.vertical, 6)
                .padding(.leading, 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(LumaPalette.hairline)
                .frame(width: 1.5)
                .padding(.leading, 22)
                .padding(.vertical, 8)
                .allowsHitTesting(false)
        }
    }

    private func childBinding(ruleID: UUID) -> Binding<CustomRule> {
        Binding(
            get: { children.first(where: { $0.id == ruleID }) ?? CustomRule() },
            set: { updated in
                guard let idx = children.firstIndex(where: { $0.id == ruleID }) else { return }
                children[idx] = updated
            }
        )
    }
}
