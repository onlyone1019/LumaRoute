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
                Text(isCreating ? "新建规则分组" : "重命名分组").font(.title2.bold())
                Text("分组用于整理相关规则并支持整组开关、调序与批量修改策略，匹配时按列表顺序展平生效。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            SettingsGroup {
                NativeRow(title: "分组名称", compact: true) {
                    TextField("例如 AI 工具、系统服务、办公软件", text: $name)
                        .textFieldStyle(LumaTextFieldStyle())
                        .frame(width: 260)
                        .accessibilityLabel("分组名称")
                }
            }
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isCreating ? "创建" : "保存") {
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
