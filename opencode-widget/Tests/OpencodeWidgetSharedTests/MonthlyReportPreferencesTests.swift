import XCTest
@testable import OpencodeWidgetShared

final class MonthlyReportPreferencesTests: XCTestCase {
    func testAcceptsCommonRecipientFormats() {
        for address in [
            "name@example.com",
            "first.last+tag@sub.example.co.uk",
            "a@b.co",
            "  spaced@example.com  "
        ] {
            XCTAssertTrue(MonthlyReportRecipient.isValid(address), address)
        }
    }

    func testRejectsMalformedRecipients() {
        for address in [
            "",
            "   ",
            "plainaddress",
            "two@@example.com",
            "@example.com",
            "name@",
            "name@example",
            "name@.example.com",
            "name@example.com.",
            "na me@example.com",
            "name@exam ple.com"
        ] {
            XCTAssertFalse(MonthlyReportRecipient.isValid(address), address)
        }
    }

    func testEffectiveRecipientRequiresEnabledAndValidAddress() {
        XCTAssertEqual(
            MonthlyReportSettings(isEnabled: true, recipient: " name@example.com ").effectiveRecipient,
            "name@example.com"
        )
        XCTAssertNil(MonthlyReportSettings(isEnabled: false, recipient: "name@example.com").effectiveRecipient)
        XCTAssertNil(MonthlyReportSettings(isEnabled: true, recipient: "").effectiveRecipient)
        XCTAssertNil(MonthlyReportSettings(isEnabled: true, recipient: "not-an-email").effectiveRecipient)
    }

    func testStoreDefaultsToEnabledWithNoRecipient() {
        let suiteName = "MonthlyReportPreferencesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = MonthlyReportStore(defaults: defaults).load()

        XCTAssertTrue(settings.isEnabled)
        XCTAssertEqual(settings.recipient, "")
        XCTAssertNil(settings.effectiveRecipient)
    }

    func testStoreRoundTrip() {
        let suiteName = "MonthlyReportPreferencesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = MonthlyReportStore(defaults: defaults)
        store.save(MonthlyReportSettings(isEnabled: false, recipient: "owner@example.com"))

        let loaded = store.load()
        XCTAssertFalse(loaded.isEnabled)
        XCTAssertEqual(loaded.recipient, "owner@example.com")
        XCTAssertNil(loaded.effectiveRecipient)
    }
}
