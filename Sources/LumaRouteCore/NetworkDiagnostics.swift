import Foundation
import SystemConfiguration
import Darwin

public struct DiagnosticCheck: Identifiable, Sendable {
    public enum State: String, Sendable { case passed, warning, failed }
    public var title: String
    public var state: State
    public var detail: String
    public var id: String { title }
    public init(_ title: String,_ state: State,_ detail: String) { self.title = title; self.state = state; self.detail = detail }
}

public struct DiagnosticSummary: Equatable, Sendable {
    public enum Action: String, Equatable, Sendable {
        case switchNode
        case openNetworkSettings
    }
    public var state: DiagnosticCheck.State
    public var title: String
    public var advice: String
    public var action: Action?
    public init(state: DiagnosticCheck.State, title: String, advice: String, action: Action? = nil) {
        self.state = state
        self.title = title
        self.advice = advice
        self.action = action
    }
}

public enum NetworkDiagnostics {
    private static func check(_ byTitle: [String: DiagnosticCheck], key: String, legacy: String) -> DiagnosticCheck? {
        byTitle[L10n.t(key)] ?? byTitle[legacy]
    }
    public static func summarize(_ checks: [DiagnosticCheck]) -> DiagnosticSummary {
        let byTitle = Dictionary(checks.map { ($0.title, $0) }, uniquingKeysWith: { _, latest in latest })
        let core = check(byTitle, key: "diag.check.core", legacy: "代理内核")
        let listener = check(byTitle, key: "diag.check.listener", legacy: "代理监听配置")
        let sysProxy = check(byTitle, key: "diag.check.system_proxy", legacy: "系统代理")
        let tunCheck = check(byTitle, key: "diag.check.tun", legacy: "TUN 接管")
        let dnsCheck = check(byTitle, key: "diag.check.dns", legacy: "DNS 解析")
        let egress = check(byTitle, key: "diag.check.egress", legacy: "实际出口访问")
        if checks.isEmpty || core == nil || core?.state == .failed || listener?.state == .failed {
            return DiagnosticSummary(
                state: .failed,
                title: L10n.t("diag.summary.core_failed.title"),
                advice: L10n.t("diag.summary.core_failed.advice"),
                action: .openNetworkSettings
            )
        }
        if sysProxy?.state == .failed || tunCheck?.state == .failed {
            return DiagnosticSummary(
                state: .failed,
                title: L10n.t("diag.summary.takeover_failed.title"),
                advice: L10n.t("diag.summary.takeover_failed.advice"),
                action: .openNetworkSettings
            )
        }
        if dnsCheck?.state == .failed {
            return DiagnosticSummary(
                state: .failed,
                title: L10n.t("diag.summary.dns_failed.title"),
                advice: L10n.t("diag.summary.dns_failed.advice"),
                action: .openNetworkSettings
            )
        }
        if egress?.state == .failed {
            return DiagnosticSummary(
                state: .failed,
                title: L10n.t("diag.summary.egress_failed.title"),
                advice: L10n.t("diag.summary.egress_failed.advice"),
                action: .switchNode
            )
        }
        let proxyOn = sysProxy?.state == .passed
        let tunOn = tunCheck?.state == .passed
        if !proxyOn && !tunOn {
            return DiagnosticSummary(
                state: .warning,
                title: L10n.t("diag.summary.no_takeover.title"),
                advice: L10n.t("diag.summary.no_takeover.advice"),
                action: .openNetworkSettings
            )
        }
        if egress?.state == .warning {
            return DiagnosticSummary(
                state: .warning,
                title: L10n.t("diag.summary.egress_warn.title"),
                advice: L10n.t("diag.summary.egress_warn.advice"),
                action: .switchNode
            )
        }
        return DiagnosticSummary(
            state: .passed,
            title: L10n.t("diag.summary.passed.title"),
            advice: L10n.t("diag.summary.passed.advice"),
            action: nil
        )
    }
    public static func target(_ text: String) throws -> URL {
        guard let url = URL(string:text.trimmingCharacters(in:.whitespacesAndNewlines)),["http","https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host,!host.isEmpty,url.user == nil,url.password == nil else { throw LumaError.message(L10n.t("diag.error.invalid_target")) }
        return url
    }
    public static func systemProxy(settings: NetworkSettings,actual: [String:Any]?) -> DiagnosticCheck {
        let title = L10n.t("diag.check.system_proxy")
        guard let actual else { return DiagnosticCheck(title,.warning,L10n.t("diag.system_proxy.unreadable")) }
        let enabled = ["HTTP","HTTPS","SOCKS"].filter { actual[$0+"Enable"] as? Int == 1 }
        let matches = ["HTTP","HTTPS","SOCKS"].allSatisfy {
            actual[$0+"Enable"] as? Int == 1 && actual[$0+"Proxy"] as? String == "127.0.0.1" && actual[$0+"Port"] as? Int == settings.mixedPort
        }
        if settings.systemProxy {
            return DiagnosticCheck(title,matches ? .passed:.failed,matches ? L10n.t("diag.system_proxy.matched") : L10n.t("diag.system_proxy.mismatch"))
        }
        return DiagnosticCheck(title,.warning,enabled.isEmpty ? L10n.t("diag.system_proxy.off") : L10n.t("diag.system_proxy.other_active"))
    }
    public static func dnsResult(_ object: [String:Any]) -> DiagnosticCheck {
        let title = L10n.t("diag.check.dns")
        guard let status = object["Status"] as? Int else { return DiagnosticCheck(title,.failed,L10n.t("diag.dns.invalid")) }
        let answers = object["Answer"] as? [[String:Any]] ?? []
        let addresses = answers.filter { [1,28].contains($0["type"] as? Int ?? 0) }.compactMap { $0["data"] as? String }
        guard status == 0,!addresses.isEmpty else { return DiagnosticCheck(title,.failed,L10n.f("diag.dns.no_records", status)) }
        return DiagnosticCheck(title,.passed,L10n.f("diag.dns.ok", addresses.count))
    }
    public static func run(api: MihomoAPI,settings: NetworkSettings,url: URL) async throws -> [DiagnosticCheck] {
        let task = Task.detached(priority:.utility) { () throws -> [DiagnosticCheck] in
            var checks: [DiagnosticCheck] = []
            var configuration: [String:Any]?
            do { let version = try await api.version(timeout:3); checks.append(DiagnosticCheck(L10n.t("diag.check.core"),.passed,L10n.f("diag.core.ok", version))) }
            catch { checks.append(DiagnosticCheck(L10n.t("diag.check.core"),.failed,L10n.f("diag.core.failed", Redactor.clean(error.localizedDescription)))) }
            try Task.checkCancellation()
            do {
                configuration = try JSONSerialization.jsonObject(with:await api.data(["configs"],timeout:3)) as? [String:Any]
                let matches = configuration?["mixed-port"] as? Int == settings.mixedPort
                checks.append(DiagnosticCheck(L10n.t("diag.check.listener"),matches ? .passed:.failed,matches ? L10n.t("diag.listener.ok") : L10n.t("diag.listener.mismatch")))
            } catch { checks.append(DiagnosticCheck(L10n.t("diag.check.listener"),.failed,L10n.t("diag.listener.unreadable"))) }
            checks.append(systemProxy(settings:settings,actual:SCDynamicStoreCopyProxies(nil) as? [String:Any]))
            let tun = (configuration?["tun"] as? [String:Any])?["enable"] as? Bool == true
            checks.append(DiagnosticCheck(L10n.t("diag.check.tun"),settings.tun ? (tun ? .passed:.failed):.warning,settings.tun ? (tun ? L10n.t("diag.tun.ok") : L10n.t("diag.tun.failed")) : L10n.t("diag.tun.off")))
            try Task.checkCancellation()
            do {
                var v4 = in_addr(),v6 = in6_addr()
                let host = url.host!.trimmingCharacters(in:CharacterSet(charactersIn:"[]"))
                if inet_pton(AF_INET,host,&v4) == 1 || inet_pton(AF_INET6,host,&v6) == 1 {
                    checks.append(DiagnosticCheck(L10n.t("diag.check.dns"),.warning,L10n.t("diag.dns.ip_target")))
                } else {
                    let data = try await api.data(["dns","query"],query:[URLQueryItem(name:"name",value:host),URLQueryItem(name:"type",value:"A")],timeout:6)
                    checks.append(dnsResult(try JSONSerialization.jsonObject(with:data) as? [String:Any] ?? [:]))
                }
            } catch { checks.append(DiagnosticCheck(L10n.t("diag.check.dns"),.failed,Redactor.clean(error.localizedDescription))) }
            try Task.checkCancellation()
            do {
                let result = try await probe(url:url,port:settings.mixedPort)
                checks.append(result)
            } catch { checks.append(DiagnosticCheck(L10n.t("diag.check.egress"),.failed,Redactor.clean(error.localizedDescription))) }
            try Task.checkCancellation()
            return checks
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel:{ task.cancel() }
    }
    private static func probe(url: URL,port: Int) async throws -> DiagnosticCheck {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath:"/usr/bin/curl")
        process.arguments = ["--disable","--config","-","--silent","--noproxy","","--proxy","http://127.0.0.1:\(port)","--proto","=http,https","--connect-timeout","3","--max-time","8","--output","/dev/null","--write-out","%{http_code}"]
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        let escaped = url.absoluteString.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"")
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        try input.fileHandleForWriting.write(contentsOf:Data(("url = \""+escaped+"\"\n").utf8)); try input.fileHandleForWriting.close()
        while process.isRunning { try Task.checkCancellation(); try await Task.sleep(nanoseconds:50_000_000) }
        let status = Int(String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)) ?? 0
        let title = L10n.t("diag.check.egress")
        guard process.terminationStatus == 0 else { return DiagnosticCheck(title,.failed,L10n.f("diag.egress.transport_error", Int(process.terminationStatus))) }
        if status >= 500 || status < 100 { return DiagnosticCheck(title,.failed,L10n.f("diag.egress.http_error", status)) }
        return DiagnosticCheck(title,(200...399).contains(status) ? .passed:.warning,L10n.f("diag.egress.http_status", status))
    }
}
