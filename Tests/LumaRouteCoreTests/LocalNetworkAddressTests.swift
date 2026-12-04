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
}
