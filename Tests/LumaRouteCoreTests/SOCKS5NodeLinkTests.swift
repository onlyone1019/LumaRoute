import XCTest
@testable import LumaRouteCore

final class SOCKS5NodeLinkTests: XCTestCase {
    func testAuthenticatedNodeCanBeAChainLanding() throws {
        let node = try SOCKS5NodeLink.configuration(
            from:"  SOCKS5H://user%40example:pass%3A%23%25@proxy.example:1337\n",name:" 落地 ")
        let local = try ConfigComposer.parse(node.content)
        let proxy = try XCTUnwrap((local["proxies"] as? [[String:Any]])?.first)
        XCTAssertEqual(node.name,"落地")
        XCTAssertEqual(proxy["name"] as? String,node.name)
        XCTAssertEqual(proxy["username"] as? String,"user@example")
        XCTAssertEqual(proxy["password"] as? String,"pass:#%")

        var chain = ProxyChain()
        chain.name = "测试"; chain.upstreamMode = .manual; chain.upstream = "前置"; chain.landing = node.name
        let front = ["name":"前置","type":"http","server":"127.0.0.1","port":8080] as [String:Any]
        var config = local
        config["proxies"] = [front,proxy]
        let source = String(decoding:try JSONSerialization.data(withJSONObject:config),as:UTF8.self)
        let composed = try ConfigComposer.parse(ProxyChainComposer.compose(source:source,chains:[chain]))
        let landing = try XCTUnwrap((composed["proxies"] as? [[String:Any]])?.first { $0["dialer-proxy"] as? String == "前置" })
        XCTAssertEqual(landing["type"] as? String,"socks5")
        XCTAssertEqual(landing["server"] as? String,"proxy.example")
        XCTAssertEqual(landing["port"] as? Int,1337)
        XCTAssertEqual(landing["password"] as? String,"pass:#%")
    }

    func testUnauthenticatedIPv6NodeGetsDefaultName() throws {
        let node = try SOCKS5NodeLink.configuration(from:"socks5://[2001:db8::1]:1080",name:"")
        let config = try ConfigComposer.parse(node.content)
        let proxy = try XCTUnwrap((config["proxies"] as? [[String:Any]])?.first)
        XCTAssertEqual(node.name,"SOCKS5 [2001:db8::1]:1080")
        XCTAssertEqual(proxy["server"] as? String,"2001:db8::1")
        XCTAssertNil(proxy["username"])
        XCTAssertNil(proxy["password"])
    }

    func testRejectsBrokenLinksWithoutLeakingCredentials() {
        XCTAssertFalse(SOCKS5NodeLink.matches("https://example.org/subscribe"))
        for link in ["socks5h://secret@example.org:1337","socks5://user:secret@example.org",
                     "socks5://user:secret@example.org:65536","socks5://user:secret@:1337",
                     "socks5://user:secret@example.org:1337/path"] {
            XCTAssertTrue(SOCKS5NodeLink.matches(link))
            XCTAssertThrowsError(try SOCKS5NodeLink.configuration(from:link,name:"")) { error in
                XCTAssertFalse(error.localizedDescription.contains("secret"))
            }
        }
    }
}
