import UIKit
import WebKit
import XCTest
@testable import xabber

@MainActor
final class XabberAccountNavigationBarTests: XCTestCase {
    func testCabinetShowsLoadingWithAnEmptyTitleBeforeThePageLoads() throws {
        let cabinet = CabinetWithoutAuthorization()
        cabinet.loadViewIfNeeded()

        XCTAssertNil(cabinet.webView)
        XCTAssertNil(cabinet.navigationItem.title)
        XCTAssertTrue(try loadingIndicator(in: cabinet).isAnimating)
        XCTAssertEqual(cabinet.navigationItem.largeTitleDisplayMode, .never)
    }

    func testCabinetWaitsForThePageTitleThroughDocumentStartup() throws {
        let destinations: [(XabberAccountWebViewController.Destination, String)] = [
            (.home, "Account overview"), (.storage, "Cloud Storage"),
        ]
        for (destination, expected) in destinations {
            let cabinet = CabinetWithoutAuthorization()
            cabinet.destination = destination
            cabinet.loadViewIfNeeded()
            let webView = TitleChangingWebView(frame: .zero, configuration: WKWebViewConfiguration())
            cabinet.webView = webView
            let indicator = try loadingIndicator(in: cabinet)
            for title in [nil, "Xabber Services UI", "Xabber account", "Xabber Account", " \n"] as [String?] {
                webView.setDocumentTitle(title)
                XCTAssertNil(cabinet.navigationItem.title)
                XCTAssertTrue(indicator.isAnimating)
            }
            webView.setDocumentTitle(expected)
            XCTAssertEqual(cabinet.navigationItem.title, expected)
            XCTAssertFalse(indicator.isAnimating)
        }
    }

    func testCabinetRevealsALegacyPageThatFinishesWithAPlaceholderTitle() throws {
        let cabinet = CabinetWithoutAuthorization()
        cabinet.loadViewIfNeeded()
        let webView = TitleChangingWebView(frame: .zero, configuration: WKWebViewConfiguration())
        cabinet.webView = webView
        webView.isHidden = true
        webView.setDocumentTitle("Xabber Services UI")

        cabinet.webView(webView, didFinish: nil)

        XCTAssertFalse(webView.isHidden)
        XCTAssertFalse(try loadingIndicator(in: cabinet).isAnimating)
        XCTAssertNil(cabinet.navigationItem.title)
    }

    func testCabinetHasTransparentBarAppearancesAtEveryScrollPosition() throws {
        let cabinet = CabinetWithoutAuthorization()
        cabinet.loadViewIfNeeded()

        let item = cabinet.navigationItem
        let appearances = [item.standardAppearance, item.scrollEdgeAppearance,
                           item.compactAppearance, item.compactScrollEdgeAppearance]
        for appearance in appearances {
            let appearance = try XCTUnwrap(appearance)
            XCTAssertNil(appearance.backgroundEffect)
            XCTAssertNil(appearance.backgroundImage)
            XCTAssertEqual(appearance.backgroundColor?.cgColor.alpha ?? 0, 0)
            XCTAssertEqual(appearance.shadowColor?.cgColor.alpha ?? 0, 0)
        }
    }

    func testCabinetUpdatesItsTitleWhenTheDocumentTitleChangesAtTheSameURL() {
        let cabinet = CabinetWithoutAuthorization()
        cabinet.loadViewIfNeeded()
        let webView = TitleChangingWebView(frame: .zero, configuration: WKWebViewConfiguration())
        cabinet.webView = webView

        webView.setDocumentTitle("Cloud Storage")
        XCTAssertEqual(cabinet.navigationItem.title, "Cloud Storage")

        webView.setDocumentTitle("Billing")
        XCTAssertEqual(cabinet.navigationItem.title, "Billing")

        webView.setDocumentTitle("Account overview")
        XCTAssertEqual(cabinet.navigationItem.title, "Account overview")
    }

    func testCabinetKeepsLastTitleIfThePageTemporarilyHasNoTitle() {
        let cabinet = CabinetWithoutAuthorization()
        cabinet.loadViewIfNeeded()
        let webView = TitleChangingWebView(frame: .zero, configuration: WKWebViewConfiguration())
        cabinet.webView = webView
        webView.setDocumentTitle("Billing")

        webView.setDocumentTitle(" \n")
        XCTAssertEqual(cabinet.navigationItem.title, "Billing")

        webView.setDocumentTitle(nil)
        XCTAssertEqual(cabinet.navigationItem.title, "Billing")
    }

    private func loadingIndicator(in cabinet: UIViewController) throws -> UIActivityIndicatorView {
        try XCTUnwrap(cabinet.view.subviews.first {
            $0.accessibilityIdentifier == "cabinet.loading"
        } as? UIActivityIndicatorView)
    }
}

private final class CabinetWithoutAuthorization: XabberAccountWebViewController {
    override func viewDidLoad() { configure() }
}

private final class TitleChangingWebView: WKWebView {
    private var documentTitle: String?
    override var title: String? { documentTitle }

    func setDocumentTitle(_ title: String?) {
        willChangeValue(forKey: "title")
        documentTitle = title
        didChangeValue(forKey: "title")
    }
}
