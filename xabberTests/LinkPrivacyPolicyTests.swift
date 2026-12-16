import XCTest
@testable import xabber

final class LinkPrivacyPolicyTests: XCTestCase {

    // MARK: - Tracking parameter removal

    func testTrackingParametersAreRemovedAndFunctionalOnesKept() {
        let url = URL(string: "https://example.com/page?utm_source=tg&fbclid=abc&id=42&gclid=x&utm_medium=cpc#frag")!
        let cleaned = LinkTrackingSanitizer.stripTracking(from: url)
        XCTAssertEqual(cleaned.absoluteString, "https://example.com/page?id=42#frag")
    }

    func testURLWithoutTrackingIsReturnedUnchanged() {
        let url = URL(string: "https://example.com/page?id=42&q=swift")!
        XCTAssertEqual(LinkTrackingSanitizer.stripTracking(from: url), url)
    }

    func testQueryIsDroppedWhenAllParametersAreTracking() {
        let url = URL(string: "https://example.com/?utm_source=x&yclid=1")!
        XCTAssertEqual(LinkTrackingSanitizer.stripTracking(from: url).absoluteString, "https://example.com/")
    }

    func testTrackingNamesAreMatchedCaseInsensitively() {
        let url = URL(string: "https://example.com/?UTM_SOURCE=x&FbClId=y&MsClkId=z&igshid=w&keep=1")!
        XCTAssertEqual(LinkTrackingSanitizer.stripTracking(from: url).absoluteString, "https://example.com/?keep=1")
    }

    func testNonWebLinksAreReturnedUnchanged() {
        let url = URL(string: "xmpp:room@conference.example.com?join&utm_source=x")!
        XCTAssertEqual(LinkTrackingSanitizer.stripTracking(from: url), url)
    }

    func testTextWithLinksIsSanitizedInPlace() {
        let text = "Look https://a.com/?utm_source=x&b=1 and https://b.com/?fbclid=z then mail me"
        let cleaned = LinkTrackingSanitizer.stripTracking(inText: text)
        XCTAssertEqual(cleaned, "Look https://a.com/?b=1 and https://b.com/ then mail me")
    }

    func testPlainTextWithoutLinksIsUnchanged() {
        let text = "Just words, no links"
        XCTAssertEqual(LinkTrackingSanitizer.stripTracking(inText: text), text)
    }

    // MARK: - Misleading link text

    func testAddressTextPointingToAnotherDomainIsFlagged() {
        let warning = LinkDisplayPolicy.mismatchWarning(
            displayText: "paypal.com", destination: URL(string: "https://evil.example.com/")!
        )
        XCTAssertNotNil(warning)
        XCTAssertTrue(warning?.contains("paypal.com") == true)
        XCTAssertTrue(warning?.contains("evil.example.com") == true)
    }

    func testMatchingDomainIsNotFlagged() {
        XCTAssertNil(LinkDisplayPolicy.mismatchWarning(
            displayText: "paypal.com", destination: URL(string: "https://paypal.com/account")!
        ))
        XCTAssertNil(LinkDisplayPolicy.mismatchWarning(
            displayText: "https://www.paypal.com/account", destination: URL(string: "https://paypal.com/other")!
        ))
    }

    func testSubdomainSpoofingIsFlagged() {
        XCTAssertNotNil(LinkDisplayPolicy.mismatchWarning(
            displayText: "paypal.com", destination: URL(string: "https://paypal.com.evil.com/")!
        ))
    }

    func testNonAddressTextIsNotFlagged() {
        XCTAssertNil(LinkDisplayPolicy.mismatchWarning(
            displayText: "Click here to log in", destination: URL(string: "https://evil.com/")!
        ))
        XCTAssertNil(LinkDisplayPolicy.mismatchWarning(
            displayText: "", destination: URL(string: "https://evil.com/")!
        ))
    }

    // MARK: - Settings

    func testLinkPrivacySettingsDefaultToEnabledAndPersist() {
        let defaults = UserDefaults(suiteName: CredentialsManager.uniqueAccessGroup())
        let keys = [SettingManager.linkTrackingRemovalKey, SettingManager.linkMismatchWarningKey]
        let previous = keys.map { defaults?.object(forKey: $0) }
        defer {
            for (index, key) in keys.enumerated() {
                if let value = previous[index] { defaults?.set(value, forKey: key) } else { defaults?.removeObject(forKey: key) }
            }
        }
        keys.forEach { defaults?.removeObject(forKey: $0) }
        XCTAssertTrue(SettingManager.shared.isLinkTrackingRemovalEnabled)
        XCTAssertTrue(SettingManager.shared.isLinkMismatchWarningEnabled)
        SettingManager.shared.setLinkTrackingRemovalEnabled(false)
        SettingManager.shared.setLinkMismatchWarningEnabled(false)
        XCTAssertFalse(SettingManager.shared.isLinkTrackingRemovalEnabled)
        XCTAssertFalse(SettingManager.shared.isLinkMismatchWarningEnabled)
    }
}
