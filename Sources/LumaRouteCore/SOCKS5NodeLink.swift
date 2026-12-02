import Foundation
import Yams

public enum SOCKS5NodeLink {
    public static func matches(_ link: String) -> Bool {
        let scheme = link.trimmingCharacters(in:.whitespacesAndNewlines).split(separator:":",maxSplits:1).first?.lowercased()
        return scheme == "socks5" || scheme == "socks5h"
    }

    public static func configuration(from link: String,name: String) throws -> (name: String,content: String) {
        let input = link.trimmingCharacters(in:.whitespacesAndNewlines)
        guard matches(input), let url = URLComponents(string:input),
              let host = url.host, !host.isEmpty,
              host.rangeOfCharacter(from:.whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let port = url.port, (1...65535).contains(port),
              url.path.isEmpty || url.path == "/", url.query == nil else {
            throw LumaError.message("SOCKS5 链接无效，请检查服务器地址和端口")
        }
        let server = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        let label = name.trimmingCharacters(in:.whitespacesAndNewlines)
        let nodeName = label.isEmpty ? "SOCKS5 \(host):\(port)" : label
        var proxy: [String:Any] = ["name":nodeName,"type":"socks5","server":server,"port":port]
        if url.user != nil || url.password != nil {
            guard let user = url.user, let password = url.password,
                  (1...255).contains(user.utf8.count), (1...255).contains(password.utf8.count) else {
                throw LumaError.message("SOCKS5 链接需要同时包含有效的用户名和密码")
            }
            proxy["username"] = user
            proxy["password"] = password
        }
        let content = try Yams.dump(object:["proxies":[proxy]],allowUnicode:true,sortKeys:true)
        return (nodeName,content)
    }
}
