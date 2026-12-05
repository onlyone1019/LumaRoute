import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import LumaRouteCore

struct LANShareSheet: View {
    @Environment(\.dismiss) private var dismiss
    let localHostname: String?
    let lanIP: String?
    let port: Int
    let username: String
    let password: String
    let needsApply: Bool
    @Binding var useLocalDomain: Bool
    @Binding var format: LANShareLinkFormat
    let onCopy: (String, String) -> Void

    private var activeHost: String? {
        if useLocalDomain { return localHostname ?? lanIP }
        return lanIP ?? localHostname
    }

    private var link: String? {
        guard let host = activeHost else { return nil }
        return LocalNetworkAddress.shareLink(
            format: format,
            host: host,
            port: port,
            username: username,
            password: password,
            remarks: "LumaRoute"
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("扫码导入").font(.title2.bold())
                Text("手机代理客户端扫码即可添加节点")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }

            if let link {
                VStack(spacing: 12) {
                    if format.supportsQRCode, let qrImage = Self.makeQRImage(from: link) {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 200, height: 200)
                            .padding(14)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    } else {
                        Text(verbatim: link)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(LumaPalette.tile, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    if let host = activeHost {
                        Text(verbatim: "\(host):\(port)")
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            } else {
                Text("未检测到可用局域网地址或凭据未填写完整。").font(.system(size: 13)).foregroundStyle(.orange)
            }

            SettingsGroup {
                if localHostname != nil && lanIP != nil {
                    NativeRow(title: "连接地址", compact: true) {
                        LumaPicker(
                            "连接地址",
                            selection: $useLocalDomain,
                            value: useLocalDomain ? "固定域名 (.local)" : "当前 IP"
                        ) {
                            Text("固定域名 (.local)").tag(true)
                            Text("当前 IP").tag(false)
                        }.frame(width: 200)
                    }
                    RowDivider()
                }
                NativeRow(title: "客户端格式", compact: true) {
                    LumaPicker("客户端格式", selection: $format, value: format.shortLabel) {
                        ForEach(LANShareLinkFormat.allCases) { Text($0.shortLabel).tag($0) }
                    }.frame(width: 200)
                }
            }

            if useLocalDomain && localHostname != nil {
                Text(lanIP != nil ? ".local 域名在常用 Wi-Fi 间自动更新 IP；无法解析时切为「当前 IP」" : ".local 域名在常用 Wi-Fi 间自动更新 IP")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if needsApply {
                Label("请先点击底部「应用设置」生效后再扫码", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(.orange)
            }

            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                if let link {
                    Button("复制链接") {
                        onCopy(link, "已复制\(format.shortLabel)节点链接")
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private static let ciContext = CIContext()

    private static func makeQRImage(from text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}
