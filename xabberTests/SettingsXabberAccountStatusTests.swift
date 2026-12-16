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

    func testExpiredOrOfflineLinkedAccountShowsReconnectingRatherThanConnect() {
        XCTAssertEqual(XabberAccountButtonState.resolve(connected: false, premium: true, checked: false, linked: true), .reconnecting)
        XCTAssertEqual(XabberAccountButtonState.resolve(connected: false, premium: false, checked: false, linked: true), .reconnecting)
        let button = GradientBorderButton(frame: .zero)
        button.setAccountState(.reconnecting, accentColor: .systemGreen)
        XCTAssertEqual(button.accountState, .reconnecting)
        XCTAssertNotEqual(button.accessibilityLabel, XabberAccountButtonState.disconnected.title)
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
        let states: [XabberAccountButtonState] = [.disconnected, .reconnecting, .unknown, .free, .premium]
        var labels = Set<String>()
        for state in states {
            button.setAccountState(state, accentColor: .systemBlue)
            labels.insert(button.configuration?.title ?? "")
            XCTAssertEqual(button.accessibilityLabel, state.title)
            XCTAssertNil(button.accessibilityValue)
            XCTAssertEqual(button.accessibilityIdentifier, "settings.xabberAccount")
        }
        XCTAssertEqual(labels.count, states.count)
    }

    func testPremiumBandIsOnePointAndUsesMaterialStar() throws {
        let button = GradientBorderButton(frame: CGRect(x: 0, y: 0, width: 300, height: 44))
        button.setAccountState(.premium, accentColor: .systemBlue)
        button.layoutIfNeeded()
        let mask = try XCTUnwrap(gradient(in: button).mask as? CAShapeLayer)
        let path = try XCTUnwrap(mask.path)
        XCTAssertTrue(path.contains(CGPoint(x: 150, y: 0.5), using: .evenOdd))
        XCTAssertFalse(path.contains(CGPoint(x: 150, y: 1.5), using: .evenOdd))
        let star = try XCTUnwrap(button.configuration?.image)
        XCTAssertFalse(star.isSymbolImage, "Match the web Material star rather than the SF star")
        XCTAssertEqual(star.size, CGSize(width: 18, height: 18))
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
        let owner = "account-button-notifications-\(UUID().uuidString)@example.invalid"
        var changedOwners = [String]()
        let observer = NotificationCenter.default.addObserver(forName: XabberAccountManager.authorizationDidChange,
            object: manager, queue: nil) { notification in
            if let jid = notification.userInfo?["jid"] as? String { changedOwners.append(jid) }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            manager.clearToken(for: owner)
            CredentialsManager.shared.removeXabberAccountLink(for: owner)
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

@MainActor
final class SettingsAccountAvatarTests: XCTestCase {
    private func image(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    func testAccountCellUsesStoredAvatarAndIgnoresPreviousAccountResponse() {
        let cell = SettingsViewController.AccountCell(style: .default, reuseIdentifier: nil)
        var requests: [(String?, (UIImage?) -> Void)] = []
        cell.avatarLoader = { url, _, _, _, completion in requests.append((url, completion)) }
        cell.configure(jid: "first@example.org", username: "First", status: .online, statusText: "", enabled: true, avatarUrl: "first-avatar")
        cell.configure(jid: "second@example.org", username: "Second", status: .online, statusText: "", enabled: true, avatarUrl: "second-avatar")
        XCTAssertEqual(requests.map { $0.0 }, ["first-avatar", "second-avatar"])
        let second = image(.blue)
        requests[1].1(second)
        requests[0].1(image(.red))
        XCTAssertEqual(cell.avatarView.image?.pngData(), second.pngData())
    }

    func testAccountCellReceivesImageAfterRealManagerCacheMiss() {
        let manager = DefaultAvatarManager()
        let cell = SettingsViewController.AccountCell(style: .default, reuseIdentifier: nil)
        let requested = expectation(description: "uncached download started")
        var completeDownload: ((UIImage?) -> Void)?
        manager.uncachedAvatarLoader = { _, _, _, completion in
            completeDownload = completion
            requested.fulfill()
        }
        cell.avatarLoader = { url, jid, owner, size, completion in
            manager.getAvatar(url: url, jid: jid, owner: owner, size: size,
                              deliverDownloadedImage: true, callback: completion)
        }
        let url = "https://avatars.example.org/\(UUID().uuidString).png"
        cell.configure(jid: "me@example.org", username: "Me", status: .online,
                       statusText: "", enabled: true, avatarUrl: url)
        wait(for: [requested], timeout: 2)
        let avatar = image(.blue)
        completeDownload?(avatar)
        XCTAssertEqual(cell.avatarView.image?.pngData(), avatar.pngData())
    }

    func testHeaderReceivesImageAfterManagerCacheMiss() {
        let manager = DefaultAvatarManager()
        let header = InfoScreenHeaderView(frame: .zero)
        let requested = expectation(description: "uncached header download started")
        var completeDownload: ((UIImage?) -> Void)?
        manager.uncachedAvatarLoader = { _, _, _, completion in
            completeDownload = completion
            requested.fulfill()
        }
        header.avatarLoader = { url, jid, owner, size, completion in
            manager.getAvatar(url: url, jid: jid, owner: owner, size: size,
                              deliverDownloadedImage: true, callback: completion)
        }
        header.configure(avatarUrl: "https://avatars.example.org/\(UUID().uuidString).png",
                         owner: "me@example.org", jid: "me@example.org", titleColor: .label,
                         title: "Me", subtitle: nil, thirdLine: nil)
        wait(for: [requested], timeout: 2)
        let avatar = image(.blue)
        completeDownload?(avatar)
        XCTAssertEqual(header.imageButton.image(for: .normal)?.pngData(), avatar.pngData())
    }

    func testManagerPreservesDefaultCacheMissCallbackBehavior() {
        let manager = DefaultAvatarManager()
        let requested = expectation(description: "uncached download started")
        var completeDownload: ((UIImage?) -> Void)?
        var callbacks: [UIImage?] = []
        manager.uncachedAvatarLoader = { _, _, _, completion in
            completeDownload = completion
            requested.fulfill()
        }
        manager.getAvatar(url: "https://avatars.example.org/\(UUID().uuidString).png",
                          jid: "me@example.org", owner: "me@example.org") { callbacks.append($0) }
        wait(for: [requested], timeout: 2)
        completeDownload?(image(.blue))
        XCTAssertEqual(callbacks.count, 1)
        XCTAssertNil(callbacks.first!)
    }

    func testHeaderRestoresSameAvatarAfterFallbackAndIgnoresStaleResponse() {
        let header = InfoScreenHeaderView(frame: .zero)
        var requests: [(String?, (UIImage?) -> Void)] = []
        header.avatarLoader = { url, _, _, _, completion in requests.append((url, completion)) }
        func configure(_ url: String?) {
            header.configure(avatarUrl: url, owner: "me@example.org", jid: "me@example.org", titleColor: .label, title: "Me", subtitle: nil, thirdLine: nil)
        }
        let avatar = image(.blue)
        configure("avatar")
        requests[0].1(avatar)
        configure(nil)
        requests[1].1(nil)
        configure("avatar")
        XCTAssertEqual(requests.count, 3)
        requests[2].1(avatar)
        requests[1].1(nil)
        XCTAssertEqual(header.imageButton.image(for: .normal)?.pngData(), avatar.pngData())
    }
}
