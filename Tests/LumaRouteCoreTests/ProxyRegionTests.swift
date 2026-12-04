import XCTest
@testable import LumaRouteCore

final class ProxyRegionTests: XCTestCase {
    func testDetectsCommonRegionsAndIgnoresInfoNodes() {
        let names = [
            "剩余流量：120 GB",
            "🇭🇰 香港 01",
            "HK02 IEPL",
            "日本 东京 01",
            "SG01 新加坡",
            "US Los Angeles",
            "UK London",
            "Custom Relay"
        ]
        let regions = ProxyRegion.available(in: names)
        XCTAssertEqual(regions, [.hongKong, .japan, .singapore, .unitedStates, .unitedKingdom])
        XCTAssertTrue(ProxyRegion.hongKong.matches("HK02 IEPL"))
        XCTAssertTrue(ProxyRegion.unitedStates.matches("US Los Angeles"))
        XCTAssertFalse(ProxyRegion.unitedStates.matches("Custom Relay"))
        XCTAssertFalse(ProxyRegion.canada.matches("Custom Relay"))
    }

    func testLegacyJapanFilterMapsToJapanRegion() {
        XCTAssertEqual(ProxyRegion.matching(filter: GroupStrategy.japanFilter), .japan)
        XCTAssertEqual(ProxyRegion.matching(filter: ProxyRegion.singapore.pattern), .singapore)
        XCTAssertNil(ProxyRegion.matching(filter: "(?i)custom-tag"))
    }
}
