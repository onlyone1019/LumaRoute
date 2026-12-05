import Foundation
import XCTest
@testable import LumaRouteCore

final class CustomRuleGroupsTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDownWithError() throws {
        for url in roots { try? FileManager.default.removeItem(at: url) }
        roots.removeAll()
    }

    private func tempRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lumaroute-rule-groups-\(UUID().uuidString)")
        roots.append(url)
        return url
    }

    func testGroupValidation() throws {
        try CustomRuleGroup(name: "AI 工具").validate()
        XCTAssertThrowsError(try CustomRuleGroup(name: "   ").validate())
        XCTAssertThrowsError(try CustomRuleGroup(name: String(repeating: "a", count: 41)).validate())
        XCTAssertThrowsError(try CustomRuleGroup(name: "AI\n工具").validate())
        XCTAssertThrowsError(try CustomRuleGroup(name: "\nAI\n").validate())
    }

    func testEntriesAndFlattenRoundTripPreservesOrderAndEmptyGroups() {
        let emptyTop = CustomRuleGroup(name: "空分组-顶部")
        let aiGroup = CustomRuleGroup(name: "AI 工具")
        let emptyMid = CustomRuleGroup(name: "空分组-中间")
        let teamsGroup = CustomRuleGroup(name: "Microsoft Teams")

        let r1 = CustomRule(type: "PROCESS-NAME", payload: "Codex", target: "链式 · 美国VPS", groupID: aiGroup.id)
        let r2 = CustomRule(type: "DOMAIN-KEYWORD", payload: "claude", target: "链式 · 美国VPS", groupID: aiGroup.id)
        let r3 = CustomRule(type: "DOMAIN-SUFFIX", payload: "internal.corp", target: "DIRECT")
        let r4 = CustomRule(type: "PROCESS-NAME", payload: "MSTeams", target: "DIRECT", groupID: teamsGroup.id)

        let original: [CustomRuleEntry] = [
            .group(emptyTop, []),
            .group(aiGroup, [r1, r2]),
            .group(emptyMid, []),
            .rule(r3),
            .group(teamsGroup, [r4])
        ]

        let flat = CustomRuleFolderLayout.flatten(original)
        XCTAssertEqual(flat.rules.map(\.payload), ["Codex", "claude", "internal.corp", "MSTeams"])
        XCTAssertEqual(flat.rules.map(\.groupID), [aiGroup.id, aiGroup.id, nil, teamsGroup.id])
        XCTAssertEqual(flat.groups.map(\.position), [0, 1, 2, 4])

        let rebuilt = CustomRuleFolderLayout.entries(rules: flat.rules, groups: flat.groups)
        XCTAssertEqual(rebuilt.count, 5)
        XCTAssertEqual(rebuilt.map(\.id), original.map(\.id))
        if case .group(let g, let children) = rebuilt[1] {
            XCTAssertEqual(g.name, "AI 工具")
            XCTAssertEqual(children.map(\.payload), ["Codex", "claude"])
        } else {
            XCTFail("Expected AI 工具 group at index 1")
        }
    }

    func testCoalescesScatteredGroupAndStripsUnknownGroupID() {
        let group = CustomRuleGroup(name: "系统服务")
        let unknownID = UUID()
        let r1 = CustomRule(type: "PROCESS-NAME", payload: "a", target: "DIRECT", groupID: group.id)
        let r2 = CustomRule(type: "DOMAIN", payload: "orphan.com", target: "DIRECT", groupID: unknownID)
        let r3 = CustomRule(type: "PROCESS-NAME", payload: "b", target: "DIRECT", groupID: group.id)

        let entries = CustomRuleFolderLayout.entries(rules: [r1, r2, r3], groups: [group])
        XCTAssertEqual(entries.count, 2)
        if case .group(_, let children) = entries[0] {
            XCTAssertEqual(children.map(\.payload), ["a", "b"])
        } else {
            XCTFail("Expected coalesced group at index 0")
        }
        if case .rule(let orphan) = entries[1] {
            XCTAssertNil(orphan.groupID)
            XCTAssertEqual(orphan.payload, "orphan.com")
        } else {
            XCTFail("Expected ungrouped rule at index 1")
        }
    }

    func testMoveRuleIntoOutAndBetweenGroups() {
        let g1 = CustomRuleGroup(name: "分组一")
        let g2 = CustomRuleGroup(name: "分组二")
        let r1 = CustomRule(type: "PROCESS-NAME", payload: "Codex", target: "PROXY", groupID: g1.id)
        let r2 = CustomRule(type: "PROCESS-NAME", payload: "Claude", target: "PROXY", groupID: g1.id)
        let r3 = CustomRule(type: "DOMAIN", payload: "solo.example", target: "DIRECT")

        var entries: [CustomRuleEntry] = [
            .group(g1, [r1, r2]),
            .group(g2, []),
            .rule(r3)
        ]

        // Move standalone into group 2
        CustomRuleFolderLayout.moveRule(ruleID: r3.id, toGroup: g2.id, in: &entries)
        XCTAssertEqual(entries.count, 2)
        if case .group(_, let g2Rules) = entries[1] {
            XCTAssertEqual(g2Rules.map(\.id), [r3.id])
            XCTAssertEqual(g2Rules.first?.groupID, g2.id)
        } else {
            XCTFail("Expected rule moved into group 2")
        }

        // Move r1 from group 1 into group 2 at index 0
        CustomRuleFolderLayout.moveRule(ruleID: r1.id, toGroup: g2.id, at: 0, in: &entries)
        if case .group(_, let g2Rules) = entries[1] {
            XCTAssertEqual(g2Rules.map(\.id), [r1.id, r3.id])
        } else {
            XCTFail("Expected r1 at index 0 of group 2")
        }

        // Move r1 out to top-level after group 2
        CustomRuleFolderLayout.moveRuleOutAfterGroup(ruleID: r1.id, fromGroup: g2.id, in: &entries)
        XCTAssertEqual(entries.count, 3)
        if case .rule(let standalone) = entries[2] {
            XCTAssertEqual(standalone.id, r1.id)
            XCTAssertNil(standalone.groupID)
        } else {
            XCTFail("Expected r1 as standalone at index 2")
        }

        // Dissolve group 2 keeps r3 in place
        CustomRuleFolderLayout.dissolveGroup(id: g2.id, in: &entries)
        XCTAssertEqual(entries.count, 3)
        if case .rule(let released) = entries[1] {
            XCTAssertEqual(released.id, r3.id)
            XCTAssertNil(released.groupID)
        } else {
            XCTFail("Expected dissolved rule in place")
        }
    }

    func testGroupBulkToggleAndTargetOverride() {
        let g = CustomRuleGroup(name: "AI 工具")
        let r1 = CustomRule(type: "PROCESS-NAME", payload: "Codex", target: "DIRECT", enabled: true, groupID: g.id)
        let r2 = CustomRule(type: "DOMAIN-KEYWORD", payload: "claude", target: "PROXY", enabled: false, groupID: g.id)
        var entries: [CustomRuleEntry] = [.group(g, [r1, r2])]

        CustomRuleFolderLayout.toggleGroup(id: g.id, enabled: true, in: &entries)
        CustomRuleFolderLayout.setGroupTarget(id: g.id, target: "链式 · 美国VPS", in: &entries)

        let flat = CustomRuleFolderLayout.flatten(entries)
        XCTAssertEqual(flat.rules.map(\.enabled), [true, true])
        XCTAssertEqual(flat.rules.map(\.target), ["链式 · 美国VPS", "链式 · 美国VPS"])
    }

    func testRoutingToolsSavingKeepsGroupedRulesContiguous() throws {
        let g = CustomRuleGroup(name: "AI 工具")
        let top = CustomRule(type: "DOMAIN", payload: "top.example", target: "DIRECT")
        let existing = CustomRule(type: "PROCESS-NAME", payload: "Codex", target: "PROXY", groupID: g.id)
        let added = CustomRule(type: "PROCESS-NAME", payload: "Claude Helper", target: "PROXY", groupID: g.id)

        let saved = try RoutingTools.saving(added, in: [top, existing])
        XCTAssertEqual(saved.map(\.payload), ["top.example", "Claude Helper", "Codex"])

        let ungrouped = CustomRule(type: "DOMAIN", payload: "first.example", target: "DIRECT")
        let savedUngrouped = try RoutingTools.saving(ungrouped, in: saved)
        XCTAssertEqual(savedUngrouped.first?.payload, "first.example")
    }

    func testMergeExternalPreservesDraftAndInsertsIntoMatchingGroup() {
        let g = CustomRuleGroup(name: "AI 工具")
        let r1 = CustomRule(type: "PROCESS-NAME", payload: "Codex", target: "PROXY", groupID: g.id)
        var draftRule = r1
        draftRule.target = "链式 · 美国VPS"
        let draft: [CustomRuleEntry] = [.group(g, [draftRule])]

        let external = CustomRule(type: "PROCESS-NAME", payload: "Claude Helper", target: "PROXY", groupID: g.id)
        let merged = CustomRuleFolderLayout.mergeExternal(
            latestRules: [external, r1],
            latestGroups: [g],
            previousRules: [r1],
            previousGroups: [g],
            draftEntries: draft
        )
        if case .group(_, let children) = merged.first {
            XCTAssertEqual(children.map(\.payload), ["Claude Helper", "Codex"])
            XCTAssertEqual(children[1].target, "链式 · 美国VPS")
        } else {
            XCTFail("Expected merged group with external rule inserted at top")
        }
    }

    func testSQLiteSaveLoadSettingsAndBackupPreserveRuleGroups() async throws {
        let root = try tempRoot()
        let store = try LocalStore(root: root)

        let globalGroup = CustomRuleGroup(name: "全局 AI", position: 0)
        let globalRule = CustomRule(type: "DOMAIN-KEYWORD", payload: "claude", target: "PROXY", groupID: globalGroup.id)
        let compGroup = CustomRuleGroup(name: "组合办公", position: 0)
        let compRule = CustomRule(type: "PROCESS-NAME", payload: "MSTeams", target: "DIRECT", groupID: compGroup.id)

        var p1 = Profile(name: "A", isRemote: false)
        var p2 = Profile(name: "B", isRemote: false)
        var compProfile = Profile(name: "组合", isRemote: false)
        var composition = SubscriptionComposition()
        composition.profileIDs = [p1.id, p2.id]
        composition.customRules = [compRule]
        composition.customRuleGroups = [compGroup]
        compProfile.composition = composition
        p1.nodeCount = 1; p2.nodeCount = 1

        var db = AppDatabase()
        db.profiles = [p1, p2, compProfile]
        db.activeProfileID = compProfile.id
        db.customRules = [globalRule]
        db.customRuleGroups = [globalGroup]

        let minimalYAML = "proxies: []\nrules: ['MATCH,DIRECT']\n"
        try store.commit(db, profiles: [p1.id: minimalYAML, p2.id: minimalYAML, compProfile.id: minimalYAML])

        var settings = db.settings
        settings.appearance = "dark"
        try await store.saveSettingsAsync(settings)

        let reloaded = try LocalStore(root: root).load()
        XCTAssertEqual(reloaded.customRuleGroups, [globalGroup])
        XCTAssertEqual(reloaded.customRules.first?.groupID, globalGroup.id)
        XCTAssertEqual(reloaded.profiles[2].composition?.customRuleGroups, [compGroup])
        XCTAssertEqual(reloaded.profiles[2].composition?.customRules.first?.groupID, compGroup.id)

        let backupURL = try store.backup(reloaded)
        let (restored, _) = try store.readBackup(backupURL)
        XCTAssertEqual(restored.customRuleGroups, [globalGroup])
        XCTAssertEqual(restored.profiles[2].composition?.customRuleGroups, [compGroup])
    }

    func testMoveRuleAppendToSameGroupAndTopLevelHasNoOffByOne() {
        let g = CustomRuleGroup(name: "AI 工具")
        let r1 = CustomRule(type: "PROCESS-NAME", payload: "r1", target: "PROXY", groupID: g.id)
        let r2 = CustomRule(type: "PROCESS-NAME", payload: "r2", target: "PROXY", groupID: g.id)
        let r3 = CustomRule(type: "PROCESS-NAME", payload: "r3", target: "PROXY", groupID: g.id)
        var entries: [CustomRuleEntry] = [.group(g, [r1, r2, r3])]

        CustomRuleFolderLayout.moveRule(ruleID: r1.id, toGroup: g.id, at: nil, in: &entries)
        if case .group(_, let children) = entries[0] {
            XCTAssertEqual(children.map(\.payload), ["r2", "r3", "r1"])
        } else {
            XCTFail("Expected group at index 0")
        }

        // 2-item group: dragging first item to folder header moves it to end
        var twoEntries: [CustomRuleEntry] = [.group(g, [r1, r2])]
        CustomRuleFolderLayout.moveRule(ruleID: r1.id, toGroup: g.id, at: nil, in: &twoEntries)
        if case .group(_, let children) = twoEntries[0] {
            XCTAssertEqual(children.map(\.payload), ["r2", "r1"])
        } else {
            XCTFail("Expected 2-item group at index 0")
        }

        // Top-level append to end has no off-by-one
        let s1 = CustomRule(type: "DOMAIN", payload: "s1.com", target: "DIRECT")
        let s2 = CustomRule(type: "DOMAIN", payload: "s2.com", target: "DIRECT")
        let s3 = CustomRule(type: "DOMAIN", payload: "s3.com", target: "DIRECT")
        var topEntries: [CustomRuleEntry] = [.rule(s1), .rule(s2), .rule(s3)]
        CustomRuleFolderLayout.moveRule(ruleID: s1.id, toGroup: nil, at: nil, in: &topEntries)
        XCTAssertEqual(topEntries.map(\.id), [s2.id, s3.id, s1.id])
    }

    func testSavingSingleRuleGroupAndEmptyGroupPreservesPriority() throws {
        let g = CustomRuleGroup(name: "后排分组", position: 1)
        let r0 = CustomRule(type: "DOMAIN", payload: "first.example", target: "DIRECT")
        let r1 = CustomRule(type: "PROCESS-NAME", payload: "MSTeams", target: "DIRECT", groupID: g.id)
        let r2 = CustomRule(type: "DOMAIN", payload: "last.example", target: "PROXY")

        // Editing the sole rule in a group preserves group position
        var editedR1 = r1
        editedR1.target = "PROXY"
        let savedSingle = try RoutingTools.saving(editedR1, in: [r0, r1, r2], groups: [g])
        XCTAssertEqual(savedSingle.rules.map(\.payload), ["first.example", "MSTeams", "last.example"])
        XCTAssertEqual(savedSingle.rules[1].target, "PROXY")
        XCTAssertEqual(savedSingle.rules[1].groupID, g.id)

        // Legacy 2-arg saving also keeps sole rule in place
        let savedLegacy = try RoutingTools.saving(editedR1, in: [r0, r1, r2])
        XCTAssertEqual(savedLegacy.map(\.payload), ["first.example", "MSTeams", "last.example"])

        // Adding a rule into an empty group at position 1 preserves position 1
        let newInEmpty = CustomRule(type: "PROCESS-NAME", payload: "Codex", target: "PROXY", groupID: g.id)
        let savedIntoEmpty = try RoutingTools.saving(newInEmpty, in: [r0, r2], groups: [g])
        XCTAssertEqual(savedIntoEmpty.rules.map(\.payload), ["first.example", "Codex", "last.example"])
    }

    func testMergeExternalSyncsExternalGroupReassignmentAndRename() {
        let g1 = CustomRuleGroup(name: "原分组")
        let g2 = CustomRuleGroup(name: "办公")
        let r0 = CustomRule(type: "DOMAIN", payload: "keep-draft.example", target: "DIRECT")
        let r1 = CustomRule(type: "PROCESS-NAME", payload: "MSTeams", target: "DIRECT", groupID: g1.id)

        var draftR0 = r0
        draftR0.target = "PROXY"
        let draftEntries: [CustomRuleEntry] = [.rule(draftR0), .group(g1, [r1]), .group(g2, [])]

        var movedR1 = r1
        movedR1.groupID = g2.id
        var renamedG2 = g2
        renamedG2.name = "办公软件"

        let merged = CustomRuleFolderLayout.mergeExternal(
            latestRules: [r0, movedR1],
            latestGroups: [g1, renamedG2],
            previousRules: [r0, r1],
            previousGroups: [g1, g2],
            draftEntries: draftEntries
        )
        XCTAssertEqual(merged.count, 3)
        if case .rule(let preserved) = merged[0] {
            XCTAssertEqual(preserved.target, "PROXY")
        } else {
            XCTFail("Expected user-edited draft rule preserved at index 0")
        }
        if case .group(_, let g1Children) = merged[1] {
            XCTAssertTrue(g1Children.isEmpty)
        } else {
            XCTFail("Expected g1 empty after external reassignment")
        }
        if case .group(let updatedG2, let g2Children) = merged[2] {
            XCTAssertEqual(updatedG2.name, "办公软件")
            XCTAssertEqual(g2Children.map(\.id), [r1.id])
            XCTAssertEqual(g2Children.first?.groupID, g2.id)
        } else {
            XCTFail("Expected r1 relocated into renamed g2")
        }
    }

    func testDuplicateGroupIDsDoNotCrashAndFailValidationAndBackupRead() throws {
        let duplicateID = UUID()
        let g1 = CustomRuleGroup(id: duplicateID, name: "A")
        let g2 = CustomRuleGroup(id: duplicateID, name: "B")
        let r = CustomRule(type: "DOMAIN", payload: "a.example", target: "DIRECT", groupID: duplicateID)

        let entries = CustomRuleFolderLayout.entries(rules: [r], groups: [g1, g2])
        XCTAssertEqual(entries.count, 1)
        XCTAssertThrowsError(try CustomRuleGroup.validateAll([g1, g2]))

        let root = try tempRoot()
        let store = try LocalStore(root: root)
        var db = AppDatabase()
        db.customRuleGroups = [g1, g2]
        try store.save(db)
        XCTAssertThrowsError(try store.readBackup(root))
    }

    func testSavingWithEmptyGroupsClearsDanglingGroupIDAndRemovingRuleShiftsEmptyGroupPosition() throws {
        let dangling = CustomRule(type: "DOMAIN", payload: "orphan.example", target: "DIRECT", groupID: UUID())
        let saved = try RoutingTools.saving(dangling, in: [], groups: [])
        XCTAssertNil(saved.rules.first?.groupID)

        let g1 = CustomRuleGroup(name: "已占用")
        let emptyGroup = CustomRuleGroup(name: "空分组")
        let appRule = CustomRule(type: "PROCESS-NAME", payload: "AppTop", target: "DIRECT")
        let r1 = CustomRule(type: "PROCESS-NAME", payload: "Codex", target: "PROXY", groupID: g1.id)
        let r2 = CustomRule(type: "DOMAIN", payload: "tail.example", target: "DIRECT")

        var entries: [CustomRuleEntry] = [
            .rule(appRule),
            .group(g1, [r1]),
            .group(emptyGroup, []),
            .rule(r2)
        ]
        CustomRuleFolderLayout.removeRule(id: appRule.id, in: &entries)
        let flat = CustomRuleFolderLayout.flatten(entries)
        let rebuilt = CustomRuleFolderLayout.entries(rules: flat.rules, groups: flat.groups)
        XCTAssertEqual(rebuilt.map(\.id), [g1.id, emptyGroup.id, r2.id])
    }
}
