import UIKit
import WebKit
import XCTest
@testable import xabber

@MainActor
final class XabberAccountBackNavigationTests: XCTestCase {
    func testBackFromStorageLandingReturnsToCloudStorage() {
        let (account, webView, navigation, storage) = makeStorageStack()

        account.backButtonTapped()
        navigation.completeRequestedPops()

        XCTAssertEqual(navigation.requestedPops, 1)
        XCTAssertTrue(navigation.topViewController === storage)
        XCTAssertEqual(webView.backCount, 0)
    }

    func testBackWithWebHistoryKeepsTheCabinetOpen() {
        let (account, webView, navigation, _) = makeStorageStack()
        webView.currentURL = URL(string: "https://account.example.test/#/storage/orders/")
        webView.hasBackHistory = true

        account.backButtonTapped()

        XCTAssertEqual(webView.backCount, 1)
        XCTAssertEqual(navigation.requestedPops, 0)
        XCTAssertTrue(navigation.topViewController === account)
    }

    func testBackFromPaymentConfirmationReturnsToCloudStorageEvenWithWebHistory() {
        let (account, webView, navigation, storage) = makeStorageStack()
        webView.currentURL = URL(string: "https://account.example.test/#/storage/confirm/")
        webView.hasBackHistory = true

        account.backButtonTapped()
        navigation.completeRequestedPops()

        XCTAssertEqual(navigation.requestedPops, 1)
        XCTAssertTrue(navigation.topViewController === storage)
        XCTAssertEqual(webView.backCount, 0)
    }

    func testBackFromCoveredCabinetKeepsTheVisibleController() {
        let (account, webView, navigation, _) = makeStorageStack()
        let nextScreen = UIViewController()
        navigation.pushViewController(nextScreen, animated: false)

        account.backButtonTapped()

        XCTAssertEqual(navigation.requestedPops, 0)
        XCTAssertEqual(webView.backCount, 0)
        XCTAssertTrue(navigation.topViewController === nextScreen)
    }

    private func makeStorageStack()
        -> (XabberAccountWebViewController, BackHistoryWebView, DeferredPopNavigationController, UIViewController) {
        let settings = UIViewController()
        let storage = UIViewController()
        let account = CabinetWithoutAuthorization()
        account.destination = .storage
        let webView = BackHistoryWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.currentURL = URL(string: "https://account.example.test/#/storage/")
        account.webView = webView

        let navigation = DeferredPopNavigationController(rootViewController: settings)
        navigation.setViewControllers([settings, storage, account], animated: false)
        return (account, webView, navigation, storage)
    }
}

private final class CabinetWithoutAuthorization: XabberAccountWebViewController {
    override func viewDidLoad() {}
}

private final class BackHistoryWebView: WKWebView {
    var currentURL: URL?
    var hasBackHistory = false
    private(set) var backCount = 0

    override var url: URL? { currentURL }
    override var canGoBack: Bool { hasBackHistory }

    override func goBack() -> WKNavigation? {
        backCount += 1
        return nil
    }
}

private final class DeferredPopNavigationController: UINavigationController {
    private(set) var requestedPops = 0

    override func popViewController(animated: Bool) -> UIViewController? {
        requestedPops += 1
        return topViewController
    }

    // Keep the cabinet attached while testing the actions from one tap.
    func completeRequestedPops() {
        for _ in 0..<requestedPops {
            _ = super.popViewController(animated: false)
        }
    }
}
