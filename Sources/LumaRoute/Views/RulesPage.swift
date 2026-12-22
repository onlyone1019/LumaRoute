import SwiftUI
import LumaRouteCore

struct RulesPage: View {
    @EnvironmentObject var store: AppStore
    @State private var analyzing = false
    @State private var draftEntries: [CustomRuleEntry] = []
    @State private var lastSyncedRules: [CustomRule] = []
    @State private var lastSyncedGroups: [CustomRuleGroup] = []
    @State private var collapsedGroupIDs: Set<UUID> = RuleGroupCollapseStore.load()
    @State private var search = ""
    @State private var tab="custom"
    @State private var addAppTrigger = 0
    @State private var addProviderTrigger = 0
    @State private var initialized = false
    @State private var groupSheetMode: RuleGroupSheetMode?
    @State private var deletingGroup: (group: CustomRuleGroup, ruleCount: Int)?
    @State private var isUngroupDropTargeted = false

    private var baselineFlat: (rules: [CustomRule], groups: [CustomRuleGroup]) {
        CustomRuleFolderLayout.flatten(
            CustomRuleFolderLayout.entries(rules: lastSyncedRules, groups: lastSyncedGroups)
        )
    }

    private var draftFlat: (rules: [CustomRule], groups: [CustomRuleGroup]) {
        CustomRuleFolderLayout.flatten(draftEntries)
    }

    private var hasUnsavedCustomRules: Bool {
        let current = draftFlat
        let synced = baselineFlat
        return current.rules != synced.rules || current.groups != synced.groups
    }

    private var allGroups: [CustomRuleGroup] {
        draftEntries.compactMap { entry in
            if case .group(let group, _) = entry { return group }
            return nil
        }
    }

    private var scopeSubtitle: String {
        if store.activeProfile == nil { return L10n.t("rules.subtitle.no_profile") }
        return store.isComposition
            ? L10n.t("rules.subtitle.composition")
            : L10n.t("rules.subtitle.single")
    }

    var body: some View {
        VStack(spacing: 16) {
            PageHeader(title: L10n.t("nav.rules"), subtitle: scopeSubtitle) {
                Button(L10n.t("nm.analyze")) { analyzing = true }
                    .sheet(isPresented:$analyzing) { AnalysisSheet(model:store.management,draft:draftFlat.rules) }
                if tab == "custom" {
                    Button {
                        groupSheetMode = .create
                    } label: {
                        Label(L10n.t("rules.new_group"), systemImage: "folder.badge.plus")
                    }
                    Button(L10n.t("rules.add_rule")) {
                        search = ""
                        draftEntries.append(.rule(CustomRule()))
                        tab = "custom"
                    }.buttonStyle(.borderedProminent)
                } else if tab == "apps" {
                    Button(L10n.t("rules.add_app")) { addAppTrigger += 1 }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.busy || store.activeProfile == nil)
                } else if tab == "providers" {
                    Button(L10n.t("rules.update_all_sets")) {
                        store.perform(L10n.t("busy.updating_rule_sets")) { try await store.updateAllRuleSubscriptions() }
                    }.disabled(store.busy || store.currentRuleSubscriptions.isEmpty)
                    Button(L10n.t("rules.add_rule_sub")) { addProviderTrigger += 1 }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.busy || store.database.activeProfileID == nil || store.currentRuleSubscriptions.count >= RuleCatalogEntry.all.count)
                }
            }
            HStack(spacing: 12) {
                SearchField(placeholder: L10n.t("rules.search_placeholder"), text: $search)
                LumaSegmentedControl(L10n.t("rules.category"), selection: $tab, options: [
                    .init(L10n.t("rules.tab.custom"), value: "custom"),
                    .init(L10n.t("rules.tab.apps"), value: "apps"),
                    .init(L10n.t("rules.tab.providers"), value: "providers"),
                    .init(L10n.t("rules.tab.live"), value: "live")
                ])
            }
            if tab != "custom" && hasUnsavedCustomRules {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    Text(L10n.t("rules.unsaved_banner")).font(.system(size: 12))
                    Spacer()
                    Button(L10n.t("rules.back_to_apply")) { tab = "custom" }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            if tab == "custom" { custom }
            else if tab == "apps" { ApplicationRoutingView(search: search, addTrigger: addAppTrigger) }
            else if tab == "providers" { RuleSubscriptionsView(search: search, addTrigger: addProviderTrigger) }
            else { live }
        }
        .onAppear {
            if !initialized {
                syncFromStore()
                initialized = true
            }
        }
        .onChange(of: store.database.activeProfileID) { _, _ in
            syncFromStore()
        }
        .onChange(of: store.currentCustomRules) { _, rules in
            handleExternalUpdate(latestRules: rules, latestGroups: store.currentCustomRuleGroups)
        }
        .onChange(of: store.currentCustomRuleGroups) { _, groups in
            handleExternalUpdate(latestRules: store.currentCustomRules, latestGroups: groups)
        }
        .sheet(item: $groupSheetMode) { mode in
            RuleGroupSheet(mode: mode) { name in
                switch mode {
                case .create:
                    search = ""
                    CustomRuleFolderLayout.addGroup(CustomRuleGroup(name: name), in: &draftEntries)
                case .rename(let group):
                    CustomRuleFolderLayout.renameGroup(id: group.id, name: name, in: &draftEntries)
                }
            }
        }
        .alert(
            deletingGroup.map { L10n.f("rules.delete_group.title", $0.group.name) } ?? "",
            isPresented: Binding(get: { deletingGroup != nil }, set: { if !$0 { deletingGroup = nil } })
        ) {
            Button(L10n.t("action.cancel"), role: .cancel) { deletingGroup = nil }
            Button(L10n.t("rules.delete_group.action"), role: .destructive) {
                guard let pending = deletingGroup else { return }
                deletingGroup = nil
                CustomRuleFolderLayout.deleteGroup(id: pending.group.id, in: &draftEntries)
                clearCollapsedState(for: pending.group.id)
            }
        } message: {
            if let pending = deletingGroup {
                Text(L10n.f("rules.delete_group.message", L10n.plural("count.rules", pending.ruleCount)))
            }
        }
    }

    private func syncFromStore() {
        let rules = store.currentCustomRules
        let groups = store.currentCustomRuleGroups
        draftEntries = CustomRuleFolderLayout.entries(rules: rules, groups: groups)
        lastSyncedRules = rules
        lastSyncedGroups = groups
    }

    private func handleExternalUpdate(latestRules: [CustomRule], latestGroups: [CustomRuleGroup]) {
        guard initialized else { return }
        if !hasUnsavedCustomRules {
            draftEntries = CustomRuleFolderLayout.entries(rules: latestRules, groups: latestGroups)
        } else {
            draftEntries = CustomRuleFolderLayout.mergeExternal(
                latestRules: latestRules,
                latestGroups: latestGroups,
                previousRules: lastSyncedRules,
                previousGroups: lastSyncedGroups,
                draftEntries: draftEntries
            )
        }
        lastSyncedRules = latestRules
        lastSyncedGroups = latestGroups
    }

    private func entryMatchesSearch(_ entry: CustomRuleEntry, search: String) -> Bool {
        switch entry {
        case .group(let group, let children):
            if group.name.localizedCaseInsensitiveContains(search) { return true }
            return children.contains { RulePayloadHelper.matches($0, search: search, routingTargets: store.routingTargets) }
        case .rule(let rule):
            return RulePayloadHelper.matches(rule, search: search, routingTargets: store.routingTargets)
        }
    }

    private var custom: some View {
        let trimmedSearch = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSearching = !trimmedSearch.isEmpty
        let hasVisibleEntries = !isSearching
            ? !draftEntries.isEmpty
            : draftEntries.contains { entryMatchesSearch($0, search: trimmedSearch) }
        return VStack(spacing: 14) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Spacer().frame(width: 14)
                    Text(L10n.t("rules.col.enabled")).frame(width: 24)
                }
                Text(L10n.t("rules.col.type_group")).frame(width: 140, alignment: .leading)
                Text(L10n.t("rules.col.payload")).frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.t("rules.col.target")).frame(width: 200, alignment: .leading)
                Spacer().frame(width: 90)
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)

            ScrollView {
                VStack(spacing: 7) {
                    ForEach(draftEntries) { entry in
                        entryRow(for: entry, search: trimmedSearch, isSearching: isSearching)
                    }
                    if !isSearching && !allGroups.isEmpty {
                        ungroupDropZone
                    }
                }
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity)
            }
            .overlay {
                if draftEntries.isEmpty {
                    EmptyMessage(
                        icon: "list.bullet.rectangle",
                        title: L10n.t("rules.empty.title"),
                        detail: L10n.t("rules.empty.detail")
                    )
                } else if isSearching && !hasVisibleEntries {
                    EmptyMessage(
                        icon: "magnifyingglass",
                        title: L10n.t("rules.empty.no_match"),
                        detail: L10n.t("rules.empty.no_match_detail")
                    )
                }
            }
            orderPanel
            HStack(spacing: 8) {
                Text(hasUnsavedCustomRules ? L10n.t("rules.unsaved_changes") : L10n.t("rules.changes_applied"))
                    .font(.system(size: 12))
                    .foregroundStyle(hasUnsavedCustomRules ? .orange : .secondary)
                Spacer()
                Button(L10n.t("action.revert")) { syncFromStore() }
                    .disabled(store.busy || !hasUnsavedCustomRules)
                Button(L10n.t("rules.apply_changes")) {
                    let flat = draftFlat
                    store.perform(L10n.t("busy.applying_rules")) {
                        try await store.applyRules(flat.rules, groups: flat.groups)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.busy || !hasUnsavedCustomRules)
            }
        }
    }

    @ViewBuilder
    private func entryRow(for entry: CustomRuleEntry, search: String, isSearching: Bool) -> some View {
        let index = draftEntries.firstIndex(where: { $0.id == entry.id }) ?? 0
        switch entry {
        case .group(let group, let children):
            let nameMatches = isSearching && group.name.localizedCaseInsensitiveContains(search)
            let matchedChildIDs: Set<UUID>? = {
                guard isSearching, !nameMatches else { return nil }
                return Set(children.filter { RulePayloadHelper.matches($0, search: search, routingTargets: store.routingTargets) }.map(\.id))
            }()
            if !isSearching || nameMatches || !(matchedChildIDs?.isEmpty ?? true) {
                RuleFolderCardView(
                    group: group,
                    children: groupChildrenBinding(groupID: group.id),
                    visibleChildIDs: matchedChildIDs,
                    isExpanded: isSearching || !collapsedGroupIDs.contains(group.id),
                    canToggleExpand: !isSearching,
                    routingTargets: store.routingTargets,
                    allGroups: allGroups,
                    dragEnabled: !isSearching,
                    canMoveUp: !isSearching && index > 0,
                    canMoveDown: !isSearching && index < draftEntries.count - 1,
                    actions: RuleFolderActions(
                        toggleExpand: {
                            guard !isSearching else { return }
                            toggleCollapse(group.id)
                        },
                        toggleGroupEnabled: { enabled in
                            CustomRuleFolderLayout.toggleGroup(id: group.id, enabled: enabled, in: &draftEntries)
                        },
                        setGroupTarget: { target in
                            CustomRuleFolderLayout.setGroupTarget(id: group.id, target: target, in: &draftEntries)
                        },
                        moveGroupUp: {
                            CustomRuleFolderLayout.moveTopLevel(id: group.id, direction: -1, in: &draftEntries)
                        },
                        moveGroupDown: {
                            CustomRuleFolderLayout.moveTopLevel(id: group.id, direction: 1, in: &draftEntries)
                        },
                        addRuleInGroup: {
                            let inheritedTarget = CustomRuleFolderLayout.uniformTarget(in: children) ?? "DIRECT"
                            if isSearching { self.search = "" }
                            CustomRuleFolderLayout.addRule(CustomRule(target: inheritedTarget, groupID: group.id), toGroup: group.id, in: &draftEntries)
                            clearCollapsedState(for: group.id)
                        },
                        renameGroup: { groupSheetMode = .rename(group) },
                        dissolveGroup: {
                            CustomRuleFolderLayout.dissolveGroup(id: group.id, in: &draftEntries)
                            clearCollapsedState(for: group.id)
                        },
                        deleteGroup: {
                            if children.isEmpty {
                                CustomRuleFolderLayout.deleteGroup(id: group.id, in: &draftEntries)
                                clearCollapsedState(for: group.id)
                            } else {
                                deletingGroup = (group, children.count)
                            }
                        },
                        moveChildInGroup: { ruleID, direction in
                            CustomRuleFolderLayout.moveRuleInGroup(groupID: group.id, ruleID: ruleID, direction: direction, in: &draftEntries)
                        },
                        moveRuleToGroup: { ruleID, targetGroupID in
                            if let targetGroupID {
                                CustomRuleFolderLayout.moveRule(ruleID: ruleID, toGroup: targetGroupID, in: &draftEntries)
                            } else {
                                CustomRuleFolderLayout.moveRuleOutAfterGroup(ruleID: ruleID, fromGroup: group.id, in: &draftEntries)
                            }
                        },
                        deleteRule: { ruleID in
                            CustomRuleFolderLayout.removeRule(id: ruleID, in: &draftEntries)
                        },
                        dropRuleIntoGroup: { draggedID, childIndex in
                            CustomRuleFolderLayout.moveRule(ruleID: draggedID, toGroup: group.id, at: childIndex, in: &draftEntries)
                            return true
                        }
                    )
                )
            }
        case .rule(let rule):
            if !isSearching || RulePayloadHelper.matches(rule, search: search, routingTargets: store.routingTargets) {
                CustomRuleRowView(
                    rule: standaloneRuleBinding(ruleID: rule.id),
                    routingTargets: store.routingTargets,
                    allGroups: allGroups,
                    groupID: nil,
                    dragEnabled: !isSearching,
                    canMoveUp: !isSearching && index > 0,
                    canMoveDown: !isSearching && index < draftEntries.count - 1,
                    onMoveUp: { CustomRuleFolderLayout.moveTopLevel(id: rule.id, direction: -1, in: &draftEntries) },
                    onMoveDown: { CustomRuleFolderLayout.moveTopLevel(id: rule.id, direction: 1, in: &draftEntries) },
                    onMoveToGroup: { targetGroupID in
                        CustomRuleFolderLayout.moveRule(ruleID: rule.id, toGroup: targetGroupID, in: &draftEntries)
                    },
                    onDelete: { CustomRuleFolderLayout.removeRule(id: rule.id, in: &draftEntries) },
                    onDropRule: { draggedID in
                        guard let currentIdx = draftEntries.firstIndex(where: { $0.id == rule.id }) else { return false }
                        CustomRuleFolderLayout.moveRule(ruleID: draggedID, toGroup: nil, at: currentIdx, in: &draftEntries)
                        return true
                    }
                )
            }
        }
    }

    private var ungroupDropZone: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 11))
            Text(isUngroupDropTargeted ? L10n.t("rules.ungroup_drop_active") : L10n.t("rules.ungroup_drop_idle"))
                .font(.system(size: 12))
        }
        .foregroundStyle(isUngroupDropTargeted ? LumaPalette.accent : Color.secondary.opacity(0.75))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(
            isUngroupDropTargeted ? LumaPalette.accent.opacity(0.10) : Color.primary.opacity(0.025),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isUngroupDropTargeted ? LumaPalette.accent : LumaPalette.hairline,
                    style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                )
        }
        .dropDestination(for: RuleDragItem.self) { items, _ in
            isUngroupDropTargeted = false
            guard let dragged = items.first else { return false }
            CustomRuleFolderLayout.moveRule(ruleID: dragged.id, toGroup: nil, at: draftEntries.count, in: &draftEntries)
            return true
        } isTargeted: { targeted in
            isUngroupDropTargeted = targeted
        }
    }

    private func clearCollapsedState(for id: UUID) {
        guard collapsedGroupIDs.remove(id) != nil else { return }
        RuleGroupCollapseStore.save(collapsedGroupIDs)
    }

    private func toggleCollapse(_ id: UUID) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if collapsedGroupIDs.contains(id) { collapsedGroupIDs.remove(id) }
            else { collapsedGroupIDs.insert(id) }
        }
        RuleGroupCollapseStore.save(collapsedGroupIDs)
    }

    private func groupChildrenBinding(groupID: UUID) -> Binding<[CustomRule]> {
        Binding(
            get: {
                guard let entry = draftEntries.first(where: { $0.id == groupID }),
                      case .group(_, let children) = entry else { return [] }
                return children
            },
            set: { updated in
                guard let index = draftEntries.firstIndex(where: { $0.id == groupID }),
                      case .group(let group, _) = draftEntries[index] else { return }
                draftEntries[index] = .group(group, updated)
            }
        )
    }

    private func standaloneRuleBinding(ruleID: UUID) -> Binding<CustomRule> {
        Binding(
            get: {
                guard let entry = draftEntries.first(where: { $0.id == ruleID }),
                      case .rule(let rule) = entry else { return CustomRule() }
                return rule
            },
            set: { updated in
                guard let index = draftEntries.firstIndex(where: { $0.id == ruleID }) else { return }
                draftEntries[index] = .rule(updated)
            }
        )
    }

    private var orderPanel: some View {
        let steps = store.isComposition
            ? [L10n.t("rules.tab.custom"), L10n.t("rules.tab.providers"), L10n.t("rules.order.builtin_direct"), L10n.t("rules.order.main_proxy")]
            : [L10n.t("rules.tab.custom"), L10n.t("rules.order.override_subs"), L10n.t("rules.order.profile_rules"), L10n.t("rules.order.supplement_subs"), L10n.t("rules.order.profile_fallback")]
        return Panel {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.t("rules.order.title")).font(.system(size: 14, weight: .semibold))
                FlowLayout(spacing: 6) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        HStack(spacing: 6) {
                            if index > 0 {
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary)
                            }
                            Text(step).font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 5).background(LumaPalette.tile, in: Capsule())
                        }
                    }
                }
                Text(store.isComposition
                     ? L10n.t("rules.order.composition_detail")
                     : L10n.t("rules.order.single_detail"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }

    private var live: some View {
        LiveRulesTableView(rows: store.liveRules.filter { search.isEmpty || $0.payload.localizedCaseInsensitiveContains(search) || $0.proxy.localizedCaseInsensitiveContains(search) || L10n.displayGroupName($0.proxy).localizedCaseInsensitiveContains(search) })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LumaPalette.card, in: RoundedRectangle(cornerRadius: LumaPalette.cardRadius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: LumaPalette.cardRadius, style: .continuous))
    }
}
