import XCTest
@testable import xabber

final class XabberAccountPlatformURLTests: XCTestCase {
    private func platformQueryValue(_ url: URL?) -> String? {
        guard let url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        return components.queryItems?.first(where: { $0.name == "platform" })?.value
    }

    func testPlainURLGainsPlatformQueryItem() {
        let url = URL(string: "https://testrun.xabber.com:8084")!
        XCTAssertEqual(platformQueryValue(url.appendingXabberAccountPlatform()), "ios")
    }

    func testFragmentURLKeepsQueryBeforeFragment() {
        let url = URL(string: "https://testrun.xabber.com:8084#/storage/")!
        let result = url.appendingXabberAccountPlatform()
        XCTAssertEqual(platformQueryValue(result), "ios")
        XCTAssertEqual(result.fragment, "/storage/")
        XCTAssertEqual(result.absoluteString, "https://testrun.xabber.com:8084?platform=ios#/storage/")
    }

    func testExistingQueryItemsArePreserved() {
        let url = URL(string: "https://testrun.xabber.com:8084/storage/?theme=dark")!
        let result = url.appendingXabberAccountPlatform()
        let components = URLComponents(url: result, resolvingAgainstBaseURL: false)
        XCTAssertEqual(components?.queryItems?.first(where: { $0.name == "theme" })?.value, "dark")
        XCTAssertEqual(platformQueryValue(result), "ios")
    }

    func testExistingPlatformParameterIsNotDuplicated() {
        let url = URL(string: "https://testrun.xabber.com:8084/?platform=ios")!
        let result = url.appendingXabberAccountPlatform()
        let components = URLComponents(url: result, resolvingAgainstBaseURL: false)
        XCTAssertEqual(components?.queryItems?.filter { $0.name == "platform" }.count, 1)
    }

    func testInitialURLIncludesPlatformForBothDestinations() {
        let controller = XabberAccountWebViewController()
        controller.destination = .home
        XCTAssertEqual(platformQueryValue(controller.initialURL), "ios")
        controller.destination = .storage
        XCTAssertEqual(platformQueryValue(controller.initialURL), "ios")
    }
}
