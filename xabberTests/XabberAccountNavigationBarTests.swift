import UIKit
import WebKit
import XCTest
@testable import xabber

@MainActor
final class XabberAccountNavigationBarTests: XCTestCase {
    func testCabinetShowsItsInlineTitleBeforeThePageLoads() {
        let cabinet = CabinetWithoutAuthorization()
        cabinet.destination = .storage
        cabinet.loadViewIfNeeded()

        XCTAssertNil(cabinet.webView)
        XCTAssertEqual(cabinet.navigationItem.title, XabberAccountButtonState.unknown.title)
        XCTAssertEqual(cabinet.navigationItem.largeTitleDisplayMode, .never)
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
    }

    func testCabinetUsesItsDefaultTitleIfThePageHasNoTitle() {
        let cabinet = CabinetWithoutAuthorization()
        cabinet.loadViewIfNeeded()
        let webView = TitleChangingWebView(frame: .zero, configuration: WKWebViewConfiguration())
        cabinet.webView = webView
        webView.setDocumentTitle("Billing")

        webView.setDocumentTitle(" \n")
        XCTAssertEqual(cabinet.navigationItem.title, XabberAccountButtonState.unknown.title)

        webView.setDocumentTitle(nil)
        XCTAssertEqual(cabinet.navigationItem.title, XabberAccountButtonState.unknown.title)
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
