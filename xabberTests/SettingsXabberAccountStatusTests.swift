import XCTest
import UIKit
@testable import xabber

@MainActor
final class SettingsXabberAccountStatusTests: XCTestCase {
    func testDisconnectedAccountDoesNotInheritCachedPremium() {
        XCTAssertEqual(XabberAccountButtonState.resolve(connected: false, premium: true, checked: true), .disconnected)
    }

    func testUnverifiedOrFailedPlanReadIsNotPresentedAsFree() {
        XCTAssertEqual(XabberAccountButtonState.resolve(connected: true, premium: false, checked: false), .unknown)
        XCTAssertEqual(XabberAccountButtonState.resolve(connected: true, premium: false, checked: true), .free)
        XCTAssertEqual(XabberAccountButtonState.resolve(connected: true, premium: true, checked: false), .premium)
    }

    func testOnlyPremiumHasRainbowAndStarAndReuseClearsThem() {
        let button = GradientBorderButton(frame: CGRect(x: 0, y: 0, width: 300, height: 44))
        button.setAccountState(.premium, accentColor: .systemGreen)
        button.layoutIfNeeded()
        XCTAssertNotNil(button.configuration?.image)
        XCTAssertEqual(button.accountState, .premium)
        XCTAssertGreaterThan(try! XCTUnwrap(gradient(in: button).colors).count, 2)

        button.setAccountState(.free, accentColor: .systemGreen)
        XCTAssertNil(button.configuration?.image)
        XCTAssertEqual(button.accountState, .free)
        XCTAssertEqual(gradient(in: button).colors?.count, 2)
        XCTAssertEqual(gradient(in: button).colors![0] as! CGColor, UIColor.systemGreen.resolvedColor(with: button.traitCollection).cgColor)
        XCTAssertNotEqual(button.configuration?.title, "Xabber Account")

        button.setAccountState(.disconnected, accentColor: .systemGreen)
        XCTAssertNil(button.configuration?.image)
        XCTAssertNotEqual(gradient(in: button).colors![0] as! CGColor, UIColor.systemGreen.resolvedColor(with: button.traitCollection).cgColor)
        XCTAssertNotEqual(button.configuration?.title, XabberAccountButtonState.free.title)
    }

    func testStatusIsNamedForAccessibilityAndNotOnlyExpressedByColor() {
        let button = GradientBorderButton(frame: .zero)
        let states: [XabberAccountButtonState] = [.disconnected, .unknown, .free, .premium]
        var labels = Set<String>()
        for state in states {
            button.setAccountState(state, accentColor: .systemBlue)
            labels.insert(button.configuration?.title ?? "")
            XCTAssertEqual(button.accessibilityValue, state.rawValue)
            XCTAssertEqual(button.accessibilityIdentifier, "settings.xabberAccount")
        }
        XCTAssertEqual(labels.count, 4)
    }

    func testHeaderRefreshDoesNotDuplicateBorderOrConstraints() {
        let header = InfoScreenHeaderView(frame: CGRect(x: 0, y: 0, width: 390, height: 400))
        header.setupXabberAccountButton(state: .free, accentColor: .systemBlue)
        let count = header.xabberAccountButton.constraints.count
        for state in [XabberAccountButtonState.premium, .unknown, .disconnected, .free] {
            header.setupXabberAccountButton(state: state, accentColor: .systemBlue)
        }
        XCTAssertEqual(header.xabberAccountButton.constraints.count, count)
        XCTAssertEqual(header.xabberAccountButton.layer.sublayers?.filter { $0 is CAGradientLayer }.count, 1)
        XCTAssertEqual(header.xabberAccountButton.accountState, .free)
    }

    func testAuthorizationNotificationsIdentifyTheChangedAccount() {
        let manager = XabberAccountManager.shared
        let owner = "account-button-notifications@example.invalid"
        var changedOwners = [String]()
        let observer = NotificationCenter.default.addObserver(forName: XabberAccountManager.authorizationDidChange,
            object: manager, queue: nil) { notification in
            if let jid = notification.userInfo?["jid"] as? String { changedOwners.append(jid) }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            manager.clearToken(for: owner)
        }
        manager.storeToken(for: owner, token: "test-only-token", expire: Date().timeIntervalSince1970 + 60)
        manager.clearToken(for: owner)
        XCTAssertEqual(changedOwners, [owner, owner])
    }

    func testAnotherAccountsAuthorizationCannotRepaintTheVisibleAccount() {
        let controller = statusController()
        defer { controller.unsubscribe() }
        NotificationCenter.default.post(name: XabberAccountManager.authorizationDidChange, object: nil,
            userInfo: ["jid": "different@example.invalid"])
        let checked = expectation(description: "notification dispatched")
        DispatchQueue.main.async {
            XCTAssertEqual(controller.headerView.xabberAccountButton.accountState, .premium)
            checked.fulfill()
        }
        wait(for: [checked], timeout: 2)
    }

    func testQueuedAuthorizationCannotRepaintSettingsAfterLeaving() {
        let controller = statusController()
        NotificationCenter.default.post(name: XabberAccountManager.authorizationDidChange, object: nil,
            userInfo: ["jid": controller.jid])
        controller.unsubscribe()
        let checked = expectation(description: "late notification ignored")
        DispatchQueue.main.async {
            XCTAssertEqual(controller.headerView.xabberAccountButton.accountState, .premium)
            checked.fulfill()
        }
        wait(for: [checked], timeout: 2)
    }

    private func statusController() -> SettingsViewController {
        let controller = SettingsViewController()
        controller.jid = "visible@example.invalid"
        controller.loadViewIfNeeded()
        controller.subscribe()
        controller.headerView.setupXabberAccountButton(state: .premium, accentColor: .systemBlue)
        return controller
    }

    private func gradient(in button: UIButton) -> CAGradientLayer {
        try! XCTUnwrap(button.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first)
    }
}
