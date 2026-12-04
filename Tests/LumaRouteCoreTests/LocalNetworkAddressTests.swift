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
}
