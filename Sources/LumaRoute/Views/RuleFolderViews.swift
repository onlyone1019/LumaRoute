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
                Toggle("启用规则", isOn: $rule.enabled)
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .frame(width: 24)
            }
            LumaPicker(
                "规则类型",
                selection: $rule.type,
                value: CompositionRouting.types.first { $0.value == rule.type }?.label ?? rule.type
            ) {
                Text("域名").tag("DOMAIN")
                Text("域名后缀").tag("DOMAIN-SUFFIX")
                Text("域名关键词").tag("DOMAIN-KEYWORD")
                Text("IP 网段").tag("IP-CIDR")
                Text("IPv6 网段").tag("IP-CIDR6")
                Text("国家/地区 IP (GEOIP)").tag("GEOIP")
                Text("域名集合 (GEOSITE)").tag("GEOSITE")
                Text("进程名称").tag("PROCESS-NAME")
                Text("进程路径").tag("PROCESS-PATH")
            }
            .frame(width: typeWidth)
            .opacity(rule.enabled ? 1 : 0.55)

            TextField(RulePayloadHelper.placeholder(for: rule.type), text: $rule.payload)
                .textFieldStyle(LumaTextFieldStyle())
                .accessibilityLabel("规则匹配内容")
                .opacity(rule.enabled ? 1 : 0.55)

            LumaPicker(
                "目标策略",
                selection: $rule.target,
                value: routingTargets.first { $0.name == rule.target }?.label ?? rule.target
            ) {
                ForEach(routingTargets, id: \.name) { Text($0.label).tag($0.name) }
                if !routingTargets.contains(where: { $0.name == rule.target }) {
                    Text("已失效：" + rule.target).tag(rule.target)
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
            .help("删除规则")
            .accessibilityLabel("删除规则")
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
                Button("移出分组") { onMoveToGroup(nil) }
            }
            let targetGroups = allGroups.filter { $0.id != groupID }
            if !targetGroups.isEmpty {
                Menu("移动到分组") {
                    ForEach(targetGroups) { group in
                        Button(group.name) { onMoveToGroup(group.id) }
                    }
                }
            }
            if groupID != nil || !allGroups.isEmpty { Divider() }
            Button("删除规则", role: .destructive, action: onDelete)
        }
    }

    @ViewBuilder
    private var dragHandle: some View {
        let icon = Image(systemName: "line.3.horizontal")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(dragEnabled ? Color.secondary.opacity(0.6) : Color.secondary.opacity(0.2))
            .frame(width: 14, height: LumaControl.height)
            .contentShape(Rectangle())
            .help(dragEnabled ? "拖拽以移入、移出分组或调整顺序" : "搜索时暂不支持拖拽排序")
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
        if children.isEmpty { return "空分组" }
        if enabledCount > 0 && enabledCount < children.count {
            return "\(enabledCount) / \(children.count) 启用"
        }
        return "\(children.count) 条"
    }

    private var previewSummary: String {
        let payloads = children.map { $0.payload.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !payloads.isEmpty else { return "" }
        let shown = payloads.prefix(3).joined(separator: "、")
        return payloads.count > 3 ? shown + "…" : shown
    }

    private var uniformTarget: String? { CustomRuleFolderLayout.uniformTarget(in: children) }

    private var groupTargetLabel: String {
        if children.isEmpty { return "暂无规则" }
        if let uniformTarget {
            return routingTargets.first { $0.name == uniformTarget }?.label ?? ("已失效：" + uniformTarget)
        }
        return "多项策略"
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
                "分组目标策略",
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
                    Text(children.isEmpty ? "暂无规则" : "多项策略").tag(Optional<String>.none)
                }
                ForEach(routingTargets, id: \.name) { Text($0.label).tag(Optional<String>.some($0.name)) }
                if let uniformTarget, !routingTargets.contains(where: { $0.name == uniformTarget }) {
                    Text("已失效：" + uniformTarget).tag(Optional<String>.some(uniformTarget))
                }
            }
            .frame(width: 200)
            .disabled(children.isEmpty)

            RuleOrderButtons(
                itemLabel: "分组",
                canMoveUp: canMoveUp,
                canMoveDown: canMoveDown,
                moveUp: actions.moveGroupUp,
                moveDown: actions.moveGroupDown
            )

            Menu {
                Button("在分组内添加规则", action: actions.addRuleInGroup)
                Button("重命名分组…", action: actions.renameGroup)
                if !children.isEmpty {
                    Button("解散分组（保留规则）", action: actions.dissolveGroup)
                }
                Divider()
                Button("删除分组", role: .destructive, action: actions.deleteGroup)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 28, height: LumaControl.height)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("分组更多操作")
            .accessibilityLabel("分组更多操作")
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
                Text(isEmptyBodyDropTargeted ? "松开以将规则移入「\(group.name)」" : "暂无规则 — 可将其他规则拖拽到此分组，或点击下方添加")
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
                    Text("在「\(group.name)」中添加规则")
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
