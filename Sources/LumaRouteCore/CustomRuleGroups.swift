import Foundation

public struct CustomRuleGroup: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    /// Saved top-level slot index so empty folders preserve their exact position across reloads.
    public var position: Int?

    public init(id: UUID = UUID(), name: String, position: Int? = nil) {
        self.id = id
        self.name = name
        self.position = position
    }

    enum CodingKeys: String, CodingKey { case id, name, position }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        position = try values.decodeIfPresent(Int.self, forKey: .position)
    }

    public func validate() throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 40,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else {
            throw LumaError.message("分组名称不能为空、不能超过 40 个字符，且不能包含换行或控制字符")
        }
    }

    public static func validateAll(_ groups: [CustomRuleGroup]) throws {
        var seen: Set<UUID> = []
        for group in groups {
            try group.validate()
            guard seen.insert(group.id).inserted else {
                throw LumaError.message("分组标识重复，已保留原数据")
            }
        }
    }
}

public enum CustomRuleEntry: Identifiable, Equatable, Sendable {
    case group(CustomRuleGroup, [CustomRule])
    case rule(CustomRule)

    public var id: UUID {
        switch self {
        case .group(let group, _): return group.id
        case .rule(let rule): return rule.id
        }
    }
}

public enum CustomRuleFolderLayout {
    public static func entries(rules: [CustomRule], groups: [CustomRuleGroup]) -> [CustomRuleEntry] {
        var groupsByID: [UUID: CustomRuleGroup] = [:]
        var uniqueGroups: [CustomRuleGroup] = []
        for group in groups where groupsByID[group.id] == nil {
            groupsByID[group.id] = group
            uniqueGroups.append(group)
        }
        var groupedRules: [UUID: [CustomRule]] = [:]
        for rule in rules {
            if let groupID = rule.groupID, groupsByID[groupID] != nil {
                groupedRules[groupID, default: []].append(rule)
            }
        }

        var emittedGroups: Set<UUID> = []
        var result: [CustomRuleEntry] = []
        for rule in rules {
            if let groupID = rule.groupID, let group = groupsByID[groupID] {
                guard emittedGroups.insert(groupID).inserted else { continue }
                result.append(.group(group, groupedRules[groupID] ?? []))
            } else {
                var standalone = rule
                standalone.groupID = nil
                result.append(.rule(standalone))
            }
        }

        let emptyGroups = uniqueGroups.enumerated()
            .filter { !emittedGroups.contains($0.element.id) }
            .sorted { lhs, rhs in
                let lp = lhs.element.position ?? Int.max
                let rp = rhs.element.position ?? Int.max
                if lp != rp { return lp < rp }
                return lhs.offset < rhs.offset
            }
        for (_, group) in emptyGroups {
            let index = min(max(0, group.position ?? result.count), result.count)
            result.insert(.group(group, []), at: index)
        }
        return result
    }

    public static func flatten(_ entries: [CustomRuleEntry]) -> (rules: [CustomRule], groups: [CustomRuleGroup]) {
        var rules: [CustomRule] = []
        var groups: [CustomRuleGroup] = []
        for (index, entry) in entries.enumerated() {
            switch entry {
            case .group(var group, let children):
                group.position = index
                groups.append(group)
                for var child in children {
                    child.groupID = group.id
                    rules.append(child)
                }
            case .rule(var rule):
                rule.groupID = nil
                rules.append(rule)
            }
        }
        return (rules, groups)
    }

    public static func groupName(for rule: CustomRule, in groups: [CustomRuleGroup]) -> String? {
        guard let groupID = rule.groupID else { return nil }
        return groups.first { $0.id == groupID }?.name
    }

    public static func uniformTarget(in rules: [CustomRule]) -> String? {
        guard let first = rules.first?.target else { return nil }
        return rules.allSatisfy { $0.target == first } ? first : nil
    }

    public static func addGroup(_ group: CustomRuleGroup, in entries: inout [CustomRuleEntry]) {
        entries.append(.group(group, []))
    }

    public static func renameGroup(id: UUID, name: String, in entries: inout [CustomRuleEntry]) {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              case .group(var group, let children) = entries[index]
        else { return }
        group.name = name
        entries[index] = .group(group, children)
    }

    public static func addRule(_ rule: CustomRule, toGroup groupID: UUID?, in entries: inout [CustomRuleEntry]) {
        var next = rule
        next.groupID = groupID
        if let groupID, let index = entries.firstIndex(where: { $0.id == groupID }),
           case .group(let group, var children) = entries[index] {
            children.append(next)
            entries[index] = .group(group, children)
        } else {
            next.groupID = nil
            entries.append(.rule(next))
        }
    }

    public static func removeRule(id: UUID, in entries: inout [CustomRuleEntry]) {
        entries.removeAll { entry in
            if case .rule(let rule) = entry { return rule.id == id }
            return false
        }
        for index in entries.indices {
            if case .group(let group, var children) = entries[index] {
                children.removeAll { $0.id == id }
                entries[index] = .group(group, children)
            }
        }
    }

    public static func moveTopLevel(id: UUID, direction: Int, in entries: inout [CustomRuleEntry]) {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              entries.indices.contains(index + direction)
        else { return }
        entries.swapAt(index, index + direction)
    }

    public static func moveRuleInGroup(groupID: UUID, ruleID: UUID, direction: Int, in entries: inout [CustomRuleEntry]) {
        guard let groupIndex = entries.firstIndex(where: { $0.id == groupID }),
              case .group(let group, var children) = entries[groupIndex],
              let ruleIndex = children.firstIndex(where: { $0.id == ruleID }),
              children.indices.contains(ruleIndex + direction)
        else { return }
        children.swapAt(ruleIndex, ruleIndex + direction)
        entries[groupIndex] = .group(group, children)
    }

    public static func moveRule(ruleID: UUID, toGroup targetGroupID: UUID?, at targetIndex: Int? = nil, in entries: inout [CustomRuleEntry]) {
        var extracted: CustomRule?
        var originalGroupID: UUID?
        var originalIndex: Int?

        for (entryIdx, entry) in entries.enumerated() {
            switch entry {
            case .rule(let rule) where rule.id == ruleID:
                extracted = rule
                originalIndex = entryIdx
                entries.remove(at: entryIdx)
            case .group(let group, var children):
                if let childIdx = children.firstIndex(where: { $0.id == ruleID }) {
                    extracted = children.remove(at: childIdx)
                    originalGroupID = group.id
                    originalIndex = childIdx
                    entries[entryIdx] = .group(group, children)
                }
            default:
                break
            }
            if extracted != nil { break }
        }

        guard var rule = extracted else { return }

        func resolvedInsertion(targetIndex: Int?, count: Int, sameContainer: Bool, oldIndex: Int?) -> Int {
            guard var insertion = targetIndex else { return count }
            if sameContainer, let oldIndex, oldIndex < targetIndex! {
                insertion -= 1
            }
            return min(max(0, insertion), count)
        }

        if let targetGroupID,
           let groupIndex = entries.firstIndex(where: { $0.id == targetGroupID }),
           case .group(let group, var children) = entries[groupIndex] {
            rule.groupID = targetGroupID
            let insertion = resolvedInsertion(
                targetIndex: targetIndex,
                count: children.count,
                sameContainer: originalGroupID == targetGroupID,
                oldIndex: originalIndex
            )
            children.insert(rule, at: insertion)
            entries[groupIndex] = .group(group, children)
            return
        }

        rule.groupID = nil
        let insertion = resolvedInsertion(
            targetIndex: targetIndex,
            count: entries.count,
            sameContainer: originalGroupID == nil,
            oldIndex: originalIndex
        )
        entries.insert(.rule(rule), at: insertion)
    }

    public static func moveRuleOutAfterGroup(ruleID: UUID, fromGroup groupID: UUID, in entries: inout [CustomRuleEntry]) {
        guard let groupIndex = entries.firstIndex(where: { $0.id == groupID }) else { return }
        moveRule(ruleID: ruleID, toGroup: nil, at: groupIndex + 1, in: &entries)
    }

    public static func dissolveGroup(id: UUID, in entries: inout [CustomRuleEntry]) {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              case .group(_, let children) = entries[index]
        else { return }
        let ungrouped = children.map { rule -> CustomRuleEntry in
            var copy = rule
            copy.groupID = nil
            return .rule(copy)
        }
        entries.replaceSubrange(index...index, with: ungrouped)
    }

    public static func deleteGroup(id: UUID, in entries: inout [CustomRuleEntry]) {
        entries.removeAll { $0.id == id }
    }

    public static func toggleGroup(id: UUID, enabled: Bool, in entries: inout [CustomRuleEntry]) {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              case .group(let group, var children) = entries[index]
        else { return }
        for i in children.indices { children[i].enabled = enabled }
        entries[index] = .group(group, children)
    }

    public static func setGroupTarget(id: UUID, target: String, in entries: inout [CustomRuleEntry]) {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              case .group(let group, var children) = entries[index]
        else { return }
        for i in children.indices { children[i].target = target }
        entries[index] = .group(group, children)
    }

    public static func mergeExternal(
        latestRules: [CustomRule],
        latestGroups: [CustomRuleGroup],
        previousRules: [CustomRule],
        previousGroups: [CustomRuleGroup],
        draftEntries: [CustomRuleEntry]
    ) -> [CustomRuleEntry] {
        let previousByID = Dictionary(previousRules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let latestByID = Dictionary(latestRules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let previousGroupsByID = Dictionary(previousGroups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let latestGroupsByID = Dictionary(latestGroups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let draftFlat = flatten(draftEntries)
        let draftRuleIDs = Set(draftFlat.rules.map(\.id))
        var relocatedExternally: [CustomRule] = []

        func resolveRule(_ item: CustomRule, currentGroupID: UUID?) -> CustomRule? {
            guard let old = previousByID[item.id] else { return item }
            guard item == old else { return item }
            guard let updated = latestByID[item.id] else { return nil }
            if updated.groupID != currentGroupID {
                relocatedExternally.append(updated)
                return nil
            }
            return updated
        }

        var merged: [CustomRuleEntry] = []
        for entry in draftEntries {
            switch entry {
            case .rule(let item):
                if var resolved = resolveRule(item, currentGroupID: nil) {
                    resolved.groupID = nil
                    merged.append(.rule(resolved))
                }
            case .group(var group, let children):
                let nextChildren = children.compactMap { resolveRule($0, currentGroupID: group.id) }
                let hasDraftChildChanges = children.contains { child in
                    guard let old = previousByID[child.id] else { return true }
                    return child != old
                }
                if let oldGroup = previousGroupsByID[group.id] {
                    if let latestGroup = latestGroupsByID[group.id] {
                        if group.name == oldGroup.name { group.name = latestGroup.name }
                        merged.append(.group(group, nextChildren))
                    } else if group.name != oldGroup.name || hasDraftChildChanges {
                        merged.append(.group(group, nextChildren))
                    }
                } else {
                    merged.append(.group(group, nextChildren))
                }
            }
        }

        let draftGroupIDs = Set(draftFlat.groups.map(\.id))
        for group in latestGroups where previousGroupsByID[group.id] == nil && !draftGroupIDs.contains(group.id) {
            merged.append(.group(group, []))
        }

        let addedExternally = latestRules.filter { previousByID[$0.id] == nil && !draftRuleIDs.contains($0.id) }
        for rule in (addedExternally + relocatedExternally).reversed() {
            if let groupID = rule.groupID,
               let idx = merged.firstIndex(where: { $0.id == groupID }),
               case .group(let group, var children) = merged[idx] {
                children.insert(rule, at: 0)
                merged[idx] = .group(group, children)
            } else {
                var standalone = rule
                standalone.groupID = nil
                merged.insert(.rule(standalone), at: 0)
            }
        }
        return merged
    }
}
