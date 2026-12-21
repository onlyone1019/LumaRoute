import SwiftUI
import LumaRouteCore

struct NetworkDiagnosticsSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var checks: [DiagnosticCheck] = []
    @State private var task: Task<Void,Never>?
    @State private var generation = UUID()
    @State private var running = false
    @State private var failure: String?
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(L10n.t("action.network_diagnostics")).font(.title2.bold())
            Text(L10n.t("diag.sheet.subtitle")).font(.system(size:13)).foregroundStyle(.secondary)
            TextField(L10n.t("diag.sheet.test_url"),text:$address).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel(L10n.t("diag.sheet.test_url")).disabled(running)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    if !checks.isEmpty && !running {
                        let summary = NetworkDiagnostics.summarize(checks)
                        summaryBanner(summary)
                    }
                    ForEach(checks) { check in
                        Panel(padding:12) {
                            HStack(alignment:.top,spacing:10) {
                                Image(systemName:check.state == .passed ? "checkmark.circle.fill":check.state == .failed ? "xmark.circle.fill":"exclamationmark.triangle.fill").foregroundStyle(check.state == .passed ? .green:check.state == .failed ? .red:.orange)
                                VStack(alignment:.leading,spacing:5) { Text(check.title).font(.system(size:14,weight:.semibold)); Text(check.detail).font(.system(size:13)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
                            }
                        }
                    }
                    if running { ProgressView(L10n.t("diag.sheet.running")).padding(.vertical,14) }
                }
            }.frame(minHeight:230,maxHeight:420)
            if let failure { Text(failure).foregroundStyle(.red) }
            HStack {
                if !checks.isEmpty { Text(L10n.f("diag.sheet.counts", checks.filter { $0.state == .failed }.count, checks.filter { $0.state == .warning }.count)).font(.system(size:12)).foregroundStyle(.secondary) }
                Spacer()
                Button(L10n.t("check.title")) { cancel(); dismiss(); store.openServiceChecks() }
                Button(L10n.t("action.close")) { cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                if running { Button(L10n.t("diag.sheet.cancel_check")) { cancel() } }
                else { Button(checks.isEmpty ? L10n.t("diag.sheet.start") : L10n.t("diag.sheet.rerun"),action:start).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
            }
        }.padding(24).frame(width:670)
         .onAppear {
             address = store.database.settings.testURL
             if checks.isEmpty && !running { start() }
         }
         .onDisappear { cancel() }
         .onChange(of:store.database.activeProfileID) { _,_ in reset() }
         .onChange(of:store.database.settings) { _,_ in reset() }
    }
    private func summaryBanner(_ summary: DiagnosticSummary) -> some View {
        let tint: Color = summary.state == .passed ? .green : summary.state == .failed ? .red : .orange
        return Panel(padding:14, emphasized: summary.state == .passed) {
            HStack(alignment:.top,spacing:12) {
                IconBadge(icon:summary.state == .passed ? "checkmark.shield.fill" : summary.state == .failed ? "xmark.octagon.fill" : "exclamationmark.triangle.fill", size:36, tint:tint)
                VStack(alignment:.leading,spacing:4) {
                    Text(summary.title).font(.system(size:15,weight:.semibold))
                    Text(summary.advice).font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                Spacer(minLength:8)
                if let action = summary.action {
                    Button(action == .switchNode ? L10n.t("diag.action.switch_node") : L10n.t("diag.action.network_settings")) {
                        cancel(); dismiss()
                        if action == .switchNode { store.page = .proxies }
                        else { store.settingsTab = "网络"; store.page = .settings }
                    }
                }
            }
        }
    }
    private func cancel() { task?.cancel(); task = nil; generation = UUID(); running = false }
    private func reset() { cancel(); checks = []; failure = L10n.t("diag.sheet.config_changed") }
    private func start() {
        do {
            let url = try NetworkDiagnostics.target(address),api = store.api,settings = store.database.settings
            cancel(); checks = []; failure = nil; running = true
            let token = generation
            task = Task {
                defer { if token == generation { running = false; task = nil } }
                do { let result = try await NetworkDiagnostics.run(api:api,settings:settings,url:url); if token == generation,!Task.isCancelled { checks = result } }
                catch is CancellationError {} catch { if token == generation { failure = Redactor.clean(error.localizedDescription) } }
            }
        } catch { failure = Redactor.clean(error.localizedDescription) }
    }
}
