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
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("手机扫码或一键导入").font(.title2.bold())
                Text("在 iPhone 或安卓上使用小火箭（Shadowrocket）、Karing、Stash、Loon、v2rayNG 扫码即可自动填入节点。").font(.callout).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                if localHostname != nil && lanIP != nil {
                    HStack(spacing: 12) {
                        Text("连接地址").font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
                        Picker("连接地址", selection: $useLocalDomain) {
                            Text("固定域名 (.local)").tag(true)
                            Text("当前 IP").tag(false)
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                        Spacer(minLength: 0)
                    }
                }
                HStack(spacing: 12) {
                    Text("客户端格式").font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
                    Picker("客户端格式", selection: $format) {
                        ForEach(LANShareLinkFormat.allCases) { Text($0.shortLabel).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented)
                }
            }

            if let link {
                VStack(spacing: 12) {
                    if format.supportsQRCode, let qrImage = Self.makeQRImage(from: link) {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 210, height: 210)
                            .padding(14)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    if let host = activeHost {
                        Text(verbatim: "\(host):\(port)")
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Text(verbatim: link)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } else {
                Text("当前未检测到可用局域网地址或凭据未填写完整。").font(.callout).foregroundStyle(.orange)
            }

            if useLocalDomain && localHostname != nil {
                Text("使用 .local 固定域名后，切换家庭/常用 Wi-Fi 时通常无需重新修改地址。若小火箭或客户端配置了固定公网 DNS 导致无法解析 .local，请将客户端 DNS 设为系统 DNS，或切换上方「当前 IP」。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if needsApply {
                Label("你刚刚修改了局域网共享设置，请关闭此窗口后点击「应用设置」再扫码连接。", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                if let link {
                    Button("复制\(format.shortLabel)链接") {
                        onCopy(link, "已复制\(format.shortLabel)节点链接")
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private static func makeQRImage(from text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}
