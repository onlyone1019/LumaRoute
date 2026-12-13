import SwiftUI
import LumaRouteCore

struct BackupPasswordSheet: View {
    let restoring: Bool
    let submit: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var encrypted = true
    @State private var password = ""
    @State private var confirmation = ""
    @State private var visible = false

    private var mismatch: Bool { !restoring && password != confirmation }
    private var valid: Bool {
        !encrypted || (!password.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !mismatch)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(L10n.t(restoring ? "backup.unlock" : "backup.create")).font(.title2.bold())
            SettingsGroup {
                if !restoring {
                    NativeRow(title:L10n.t("backup.format")) {
                        LumaPicker(L10n.t("backup.format"),selection:$encrypted,
                                   value:L10n.t(encrypted ? "backup.encrypted" : "backup.plain")) {
                            Text(L10n.t("backup.encrypted")).tag(true)
                            Text(L10n.t("backup.plain")).tag(false)
                        }.frame(width:238)
                    }
                    if encrypted { RowDivider() }
                }
                if encrypted {
                    NativeRow(title:L10n.t("backup.password")) {
                        passwordField($password,title:"backup.password")
                        Button { visible.toggle() } label: {
                            Image(systemName:visible ? "eye.slash" : "eye")
                        }.buttonStyle(.borderless).frame(width:24)
                            .help(L10n.t(visible ? "settings.lan.hide_password" : "settings.lan.show_password"))
                    }
                    if !restoring {
                        RowDivider()
                        NativeRow(title:L10n.t("backup.confirm")) {
                            passwordField($confirmation,title:"backup.confirm").padding(.trailing,32)
                        }
                    }
                }
            }
            Text(L10n.t(!encrypted ? "backup.warning" : restoring ? "backup.prompt" : "backup.reminder"))
                .font(.system(size:13)).foregroundStyle(encrypted ? Color.secondary : .orange)
                .fixedSize(horizontal:false,vertical:true)
            if encrypted && mismatch && !confirmation.isEmpty {
                Text(L10n.t("backup.mismatch")).font(.system(size:12)).foregroundStyle(.orange)
            }
            HStack {
                Button(L10n.t("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.t(restoring ? "backup.restore" : "backup.destination")) {
                    let value = encrypted ? password : nil
                    dismiss()
                    submit(value)
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(24).frame(width:490)
        .onChange(of:encrypted) { _,_ in password = ""; confirmation = ""; visible = false }
        .onDisappear { password = ""; confirmation = ""; visible = false }
    }

    private func passwordField(_ binding: Binding<String>,title: String) -> some View {
        Group {
            if visible { TextField(L10n.t(title),text:binding) }
            else { SecureField(L10n.t(title),text:binding) }
        }.textFieldStyle(LumaTextFieldStyle()).frame(width:206)
    }
}
