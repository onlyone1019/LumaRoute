import XCTest
@testable import LumaRouteCore

final class LocalNetworkAddressTests: XCTestCase {
    func testFiltersLoopbackLinkLocalAndVirtualInterfaces() {
        XCTAssertTrue(LocalNetworkAddress.isUsableLANIPv4("192.168.1.24", interface: "en0"))
        XCTAssertTrue(LocalNetworkAddress.isUsableLANIPv4("10.0.0.8", interface: "en5"))
        XCTAssertFalse(LocalNetworkAddress.isUsableLANIPv4("127.0.0.1", interface: "lo0"))
        XCTAssertFalse(LocalNetworkAddress.isUsableLANIPv4("169.254.12.3", interface: "en0"))
        XCTAssertFalse(LocalNetworkAddress.isUsableLANIPv4("198.18.0.1", interface: "utun4"))
        XCTAssertFalse(LocalNetworkAddress.isUsableLANIPv4("192.168.2.1", interface: "bridge100"))
    }

    func testPrioritizesEnInterfacesAndDeduplicates() {
        let entries = [
            LocalNetworkAddress.InterfaceAddress(interface: "pdp_ip0", ip: "10.1.2.3"),
            LocalNetworkAddress.InterfaceAddress(interface: "en1", ip: "192.168.1.50"),
            LocalNetworkAddress.InterfaceAddress(interface: "en0", ip: "192.168.1.24"),
            LocalNetworkAddress.InterfaceAddress(interface: "en2", ip: "192.168.1.24")
        ]
        XCTAssertEqual(LocalNetworkAddress.prioritizedIPs(from: entries), ["192.168.1.24", "192.168.1.50", "10.1.2.3"])
    }

    func testNormalizesLocalHostname() {
        XCTAssertEqual(LocalNetworkAddress.normalizedLocalHostname("My-MacBook"), "My-MacBook.local")
        XCTAssertEqual(LocalNetworkAddress.normalizedLocalHostname("My-MacBook.local."), "My-MacBook.local")
        XCTAssertNil(LocalNetworkAddress.normalizedLocalHostname("   "))
        XCTAssertNil(LocalNetworkAddress.normalizedLocalHostname("bad host"))
    }

    func testBuildsShareLinksForShadowrocketKaringAndSurge() throws {
        let sr = try XCTUnwrap(LocalNetworkAddress.shareLink(
            format: .shadowrocket,
            host: "My-MacBook.local",
            port: 19790,
            username: "lumaroute",
            password: "secretpassword12",
            remarks: "LumaRoute"
        ))
        XCTAssertTrue(sr.hasPrefix("socks://"))
        XCTAssertTrue(sr.hasSuffix("#LumaRoute"))
        let base64Part = String(sr.dropFirst("socks://".count).prefix { $0 != "#" })
        let decoded = try XCTUnwrap(Data(base64Encoded: base64Part).flatMap { String(data: $0, encoding: .utf8) })
        XCTAssertEqual(decoded, "lumaroute:secretpassword12@My-MacBook.local:19790")

        let socks5 = try XCTUnwrap(LocalNetworkAddress.shareLink(
            format: .socks5,
            host: "192.168.1.24",
            port: 19790,
            username: "lumaroute",
            password: "secretpassword12",
            remarks: "LumaRoute"
        ))
        XCTAssertEqual(socks5, "socks5://lumaroute:secretpassword12@192.168.1.24:19790#LumaRoute")
        XCTAssertTrue(SOCKS5NodeLink.matches(socks5))

        let surge = try XCTUnwrap(LocalNetworkAddress.shareLink(
            format: .surge,
            host: "My-MacBook.local",
            port: 19790,
            username: "lumaroute",
            password: "secretpassword12",
            remarks: "LumaRoute"
        ))
        XCTAssertEqual(surge, "LumaRoute = socks5, My-MacBook.local, 19790, lumaroute, secretpassword12")
    }

    func testNormalizesIPAndDetectsLocalAddresses() {
        XCTAssertEqual(LocalNetworkAddress.normalizedIP(" ::FFFF:192.168.1.88 "), "192.168.1.88")
        XCTAssertEqual(LocalNetworkAddress.normalizedIP("::ffff:c0a8:0158"), "192.168.1.88")
        XCTAssertEqual(LocalNetworkAddress.normalizedIP("0:0:0:0:0:0:0:1"), "::1")
        XCTAssertEqual(LocalNetworkAddress.normalizedIP("2001:0db8::1"), "2001:db8::1")
        XCTAssertEqual(LocalNetworkAddress.normalizedIP("fe80::1%en0"), "fe80::1")
        XCTAssertEqual(LocalNetworkAddress.normalizedIP("   "), "")
        let local: Set<String> = ["192.168.1.24", "198.18.0.1", "fe80::2", "2001:db8::1"]
        XCTAssertTrue(LocalNetworkAddress.isLocalIP("", localAddresses: local))
        XCTAssertTrue(LocalNetworkAddress.isLocalIP("0.0.0.0", localAddresses: local))
        XCTAssertTrue(LocalNetworkAddress.isLocalIP("::", localAddresses: local))
        XCTAssertTrue(LocalNetworkAddress.isLocalIP("127.0.0.1", localAddresses: local))
        XCTAssertTrue(LocalNetworkAddress.isLocalIP("127.0.0.2", localAddresses: local))
        XCTAssertTrue(LocalNetworkAddress.isLocalIP("::1", localAddresses: local))
        XCTAssertTrue(LocalNetworkAddress.isLocalIP("0:0:0:0:0:0:0:1", localAddresses: local))
        XCTAssertTrue(LocalNetworkAddress.isLocalIP("::ffff:127.0.0.1", localAddresses: local))
        XCTAssertTrue(LocalNetworkAddress.isLocalIP("192.168.1.24", localAddresses: local))
        XCTAssertTrue(LocalNetworkAddress.isLocalIP("198.18.0.1", localAddresses: local))
        XCTAssertTrue(LocalNetworkAddress.isLocalIP("fe80::2%en0", localAddresses: local))
        XCTAssertTrue(LocalNetworkAddress.isLocalIP("2001:0db8::1", localAddresses: local))
        XCTAssertFalse(LocalNetworkAddress.isLocalIP("192.168.1.88", localAddresses: local))
        XCTAssertFalse(LocalNetworkAddress.isLocalIP("::ffff:192.168.1.88", localAddresses: local))
        XCTAssertFalse(LocalNetworkAddress.isLocalIP("::ffff:c0a8:0158", localAddresses: local))
        XCTAssertFalse(LocalNetworkAddress.isLocalIP("fe80::99%en0", localAddresses: local))
    }

    func testShareLinkRejectsUnsafeCredentialCharacters() {
        XCTAssertNil(LocalNetworkAddress.shareLink(format: .shadowrocket, host: "192.168.1.24", port: 19790, username: "user", password: "bad:pass"))
        XCTAssertNil(LocalNetworkAddress.shareLink(format: .shadowrocket, host: "192.168.1.24", port: 19790, username: "user", password: "bad@pass"))
        XCTAssertNil(LocalNetworkAddress.shareLink(format: .surge, host: "192.168.1.24", port: 19790, username: "user", password: "bad,pass"))
        XCTAssertNil(LocalNetworkAddress.shareLink(format: .socks5, host: "192.168.1.24", port: 19790, username: "user", password: "bad\npass"))
        XCTAssertNotNil(LocalNetworkAddress.shareLink(format: .socks5, host: "192.168.1.24", port: 19790, username: "user", password: "ok:pass@1"))
    }
}
