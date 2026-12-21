import AppKit
import SwiftUI
import LumaRouteCore

/// Local artwork only. The same image is used by the SwiftUI views and AppKit headers.
struct CheckServiceIcon: View {
    @Environment(\.colorScheme) private var scheme
    let service: ServiceCheck
    let size: CGFloat

    var body: some View {
        Image(nsImage:Self.image(for:service,size:size,dark:scheme == .dark))
            .renderingMode(.original).resizable().scaledToFit()
            .frame(width:size,height:size).accessibilityHidden(true)
    }

    private struct Key: Hashable {
        let name: String
        let ink: String
        let size: CGFloat
    }
    private static var images: [Key:NSImage] = [:]

    static func image(for service:ServiceCheck,size:CGFloat,dark:Bool) -> NSImage {
        let name = switch service {
        case .mainland,.regional: "bilibili"
        case .chatgpt: "openai"
        default: service.rawValue
        }
        let ink = switch service {
        case .chatgpt: dark ? "#46D4AF" : "#10977A"
        case .openai,.anthropic,.studio,.tiktok: dark ? "#FFFFFF" : "#101010"
        case .disney: dark ? "#74E3EA" : "#044D66"
        default: ""
        }
        let key = Key(name:name,ink:ink,size:size)
        if let cached = images[key] { return cached }
        let image: NSImage
        if let url = L10n.resourceBundle.url(forResource:"check-"+name,withExtension:"svg"),
           let svg = try? String(contentsOf:url,encoding:.utf8),
           let vector = NSImage(data:Data(svg.replacingOccurrences(of:"currentColor",with:ink).utf8)) {
            image = vector
        } else {
            let config = NSImage.SymbolConfiguration(pointSize:size*0.82,weight:.semibold)
                .applying(.init(paletteColors:[.systemTeal]))
            image = NSImage(systemSymbolName:"play.rectangle",accessibilityDescription:nil)?
                .withSymbolConfiguration(config) ?? NSImage(size:NSSize(width:size,height:size))
        }
        image.size = NSSize(width:size,height:size)
        images[key] = image
        return image
    }
}
