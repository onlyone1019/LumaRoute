import SwiftUI
import LumaRouteCore

enum RuleGroupSheetMode: Identifiable {
    case create
    case rename(CustomRuleGroup)

    var id: String {
        switch self {
        case .create: return "create"
        case .rename(let group): return group.id.uuidString
        }
    }
}

struct RuleGroupSheet: View {
    let mode: RuleGroupSheetMode
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var error: String?

    init(mode: RuleGroupSheetMode, onSave: @escaping (String) -> Void) {
        self.mode = mode
        self.onSave = onSave
        switch mode {
        case .create: _name = State(initialValue: "")
        case .rename(let group): _name = State(initialValue: group.name)
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isCreating: Bool {
        if case .create = mode { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(isCreating ? L10n.t("rule_group.create_title") : L10n.t("rule_group.rename_title")).font(.title2.bold())
                Text(L10n.t("rule_group.subtitle"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            SettingsGroup {
                NativeRow(title: L10n.t("rule_group.name"), compact: true) {
                    TextField(L10n.t("rule_group.name_placeholder"), text: $name)
                        .textFieldStyle(LumaTextFieldStyle())
                        .frame(width: 260)
                        .accessibilityLabel(L10n.t("rule_group.name"))
                }
            }
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button(L10n.t("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isCreating ? L10n.t("action.create") : L10n.t("action.save")) {
                    do {
                        try CustomRuleGroup(name: trimmedName).validate()
                        onSave(trimmedName)
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}
