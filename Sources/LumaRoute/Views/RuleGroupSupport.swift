import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers
import LumaRouteCore

extension UTType {
    static let lumaCustomRule = UTType(exportedAs: "app.lumaroute.custom-rule-id", conformingTo: .data)
}

struct RuleDragItem: Codable, Transferable, Sendable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .lumaCustomRule)
    }
}

enum RuleGroupCollapseStore {
    private static let key = "lumaroute.collapsedRuleGroups"

    static func load() -> Set<UUID> {
        let raw = UserDefaults.standard.stringArray(forKey: key) ?? []
        return Set(raw.compactMap(UUID.init(uuidString:)))
    }

    static func save(_ ids: Set<UUID>) {
        UserDefaults.standard.set(ids.map(\.uuidString).sorted(), forKey: key)
    }
}

enum RulePayloadHelper {
    static func placeholder(for type: String) -> String {
        switch type {
        case "DOMAIN": return "例如 example.com"
        case "DOMAIN-SUFFIX": return "例如 google.com（含子域名）"
        case "DOMAIN-KEYWORD": return "例如 openai"
        case "IP-CIDR": return "例如 192.168.1.0/24"
        case "IP-CIDR6": return "例如 2001:db8::/32"
        case "GEOIP": return "例如 CN 或 LAN"
        case "GEOSITE": return "例如 cn 或 google"
        case "PROCESS-NAME": return "例如 curl 或 Telegram"
        case "PROCESS-PATH": return "例如 /Applications/App.app/Contents/MacOS/App"
        default: return "匹配内容"
        }
    }

    static func matches(_ rule: CustomRule, search: String, routingTargets: [(name: String, label: String)], groupName: String? = nil) -> Bool {
        let keyword = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return true }
        let targetLabel = routingTargets.first(where: { $0.name == rule.target })?.label ?? rule.target
        let typeLabel = CompositionRouting.types.first(where: { $0.value == rule.type })?.label ?? rule.type
        return rule.payload.localizedCaseInsensitiveContains(keyword)
            || rule.target.localizedCaseInsensitiveContains(keyword)
            || targetLabel.localizedCaseInsensitiveContains(keyword)
            || rule.type.localizedCaseInsensitiveContains(keyword)
            || typeLabel.localizedCaseInsensitiveContains(keyword)
            || (groupName?.localizedCaseInsensitiveContains(keyword) == true)
    }
}

struct RuleGroupCheckbox: View {
    enum StateKind { case none, partial, all }

    let state: StateKind
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(state == .none ? Color.clear : LumaPalette.accent)
                    .overlay {
                        if state == .none {
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .stroke(Color.primary.opacity(0.24), lineWidth: 1.2)
                        }
                    }
                    .frame(width: 16, height: 16)
                if state == .all {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                } else if state == .partial {
                    Image(systemName: "minus")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 24, height: LumaControl.height)
            .contentShape(Rectangle())
            .opacity(disabled ? 0.35 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(state == .all ? "停用分组内全部规则" : "启用分组内全部规则")
    }
}
