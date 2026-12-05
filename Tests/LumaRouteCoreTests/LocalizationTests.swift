import Foundation
import XCTest
@testable import LumaRouteCore

final class LocalizationTests: XCTestCase {
    func testEnglishAndChineseLookup() {
        L10n.withLanguage("en") {
            XCTAssertEqual(L10n.t("settings.language.title"), "Language")
            XCTAssertEqual(L10n.t("settings.language.system"), "Follow System")
        }
        L10n.withLanguage("zh-Hans") {
            XCTAssertEqual(L10n.t("settings.language.title"), "界面语言")
            XCTAssertEqual(L10n.t("settings.language.system"), "跟随系统")
        }
        L10n.withLanguage("zh-Hant") {
            XCTAssertEqual(L10n.t("settings.language.title"), "介面語言")
            XCTAssertEqual(L10n.t("settings.language.system"), "跟隨系統")
        }
    }

    func testPluralization() {
        L10n.withLanguage("en") {
            XCTAssertEqual(L10n.plural("count.nodes", 1), "1 node")
            XCTAssertEqual(L10n.plural("count.nodes", 5), "5 nodes")
            XCTAssertEqual(L10n.plural("count.rules", 1), "1 rule")
            XCTAssertEqual(L10n.plural("count.rules", 0), "0 rules")
        }
        L10n.withLanguage("zh-Hans") {
            XCTAssertEqual(L10n.plural("count.nodes", 1), "1 个节点")
            XCTAssertEqual(L10n.plural("count.nodes", 5), "5 个节点")
        }
        L10n.withLanguage("zh-Hant") {
            XCTAssertEqual(L10n.plural("count.nodes", 1), "1 個節點")
            XCTAssertEqual(L10n.plural("count.nodes", 5), "5 個節點")
            XCTAssertEqual(L10n.plural("count.rules", 2), "2 條規則")
            XCTAssertEqual(L10n.plural("count.connections", 3), "3 個連線")
        }
    }

    func testAppLanguagePreferenceRoundTrip() {
        let suiteName = "app.lumaroute.tests.lang.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(AppLanguage.currentPreference(defaults: defaults), .system)
        AppLanguage.setPreference(.en, defaults: defaults)
        XCTAssertEqual(AppLanguage.currentPreference(defaults: defaults), .en)
        AppLanguage.setPreference(.zhHans, defaults: defaults)
        XCTAssertEqual(AppLanguage.currentPreference(defaults: defaults), .zhHans)
        AppLanguage.setPreference(.zhHant, defaults: defaults)
        XCTAssertEqual(AppLanguage.currentPreference(defaults: defaults), .zhHant)
        AppLanguage.setPreference(.system, defaults: defaults)
        XCTAssertEqual(AppLanguage.currentPreference(defaults: defaults), .system)
    }

    func testDisplayGroupNameLocalization() {
        L10n.withLanguage("en") {
            XCTAssertEqual(L10n.displayGroupName("主代理"), "Main Proxy")
            XCTAssertEqual(L10n.displayGroupName("自动故障转移"), "Auto Fallback")
            XCTAssertEqual(L10n.displayGroupName("自动最低延迟"), "Lowest Latency")
            XCTAssertEqual(L10n.displayGroupName("链式 · 美国VPS"), "Chain · 美国VPS")
            XCTAssertEqual(L10n.displayGroupName("CustomGroup"), "CustomGroup")
        }
        L10n.withLanguage("zh-Hans") {
            XCTAssertEqual(L10n.displayGroupName("主代理"), "主代理")
            XCTAssertEqual(L10n.displayGroupName("自动故障转移"), "自动故障转移")
            XCTAssertEqual(L10n.displayGroupName("链式 · 美国VPS"), "链式 · 美国VPS")
        }
        L10n.withLanguage("zh-Hant") {
            XCTAssertEqual(L10n.displayGroupName("主代理"), "主代理")
            XCTAssertEqual(L10n.displayGroupName("自动故障转移"), "自動故障轉移")
            XCTAssertEqual(L10n.displayGroupName("自动最低延迟"), "自動最低延遲")
            XCTAssertEqual(L10n.displayGroupName("默认代理"), "預設代理")
            XCTAssertEqual(L10n.displayGroupName("链式 · 美国VPS"), "鏈式 · 美国VPS")
        }
    }

    func testRegionalTraditionalChineseFallback() {
        for regional in ["zh-Hant-TW", "zh-Hant-HK"] {
            L10n.withLanguage(regional) {
                XCTAssertEqual(L10n.activeLanguageCode, "zh-Hant")
                XCTAssertEqual(L10n.t("settings.language.title"), "介面語言")
                XCTAssertEqual(L10n.plural("count.nodes", 3), "3 個節點")
            }
        }
    }
}
