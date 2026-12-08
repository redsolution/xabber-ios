//
//
//
//  This program is free software; you can redistribute it and/or
//  modify it under the terms of the GNU General Public License as
//  published by the Free Software Foundation; either version 3 of the
//  License.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
//  General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//
//
//

import Foundation
import UIKit
import WebKit

extension SettingsViewController {

    @discardableResult
    internal func presentContainedSettingsModal(
        _ vc: UIViewController,
        modalPresentationStyle: UIModalPresentationStyle = .formSheet,
        replaceCurrentPresented: Bool = true
    ) -> Bool {
        let navigationController = UINavigationController(rootViewController: vc)
        return presentContainedNavigationModal(
            navigationController,
            rootViewController: vc,
            presentedContentViewController: vc,
            from: SettingsModalPresentationPolicy.presenter(for: self),
            modalPresentationStyle: modalPresentationStyle,
            replaceCurrentPresented: replaceCurrentPresented,
            forwardedDelegate: self
        )
    }
    
    @objc
    internal func dismissScreen() {
        self.dismiss(animated: true, completion: nil)
    }
    
    @objc
    internal func onEdit(sender: AnyObject) {
        self.tableView.setEditing(true, animated: true)
        navigationItem.setRightBarButton(doneEditButton, animated: true)
    }
    
    @objc
    internal func onDoneEditing(sender: AnyObject) {
        self.tableView.setEditing(false, animated: true)
        navigationItem.setRightBarButton(editButton, animated: true)
    }
    
    @objc
    internal func showAccountColorViewController() {
        let vc = AccountColorViewController()
        vc.isModal = true
        vc.configure(for: jid)
        presentContainedSettingsModal(vc)
    }

    @objc
    internal func addAccount() {
        EULANavigationGate.continueAfterAcceptance(from: self) { [weak self] in
            self?.continueToAddAccount()
        }
    }

    private func continueToAddAccount() {
        let vc = SignInCreditionalsViewController()
        vc.isModal = true
        presentContainedSettingsModal(vc)
    }
    
    internal func showAccountInfo(_ jid: String, isEnabled: Bool) {
        let vc = AccountInfoViewController()
        vc.jid = jid
        vc.configureTokens(for: jid)
        navigationController?.pushViewController(vc, animated: true)
        if isEnabled {
            AccountManager.shared.find(for: jid)?.action({ (user, stream) in
                user.blocked.requestBlocklist(stream)
            })
        }
    }

    internal func showSettings(by key: String?) {
        guard let key else {
            self.view.makeToast(L10n.text("settings__feature__not_implemented_toast", fallback: "This feature is not implemented."))
            return
        }
        if key == SettingsViewController.Datasource.Keys.languages.rawValue {
            self.hidesBottomBarWhenPushed = false
            let controller = LanguageSettingsViewController()
            controller.hidesBottomBarWhenPushed = true
            navigationController?.pushViewController(controller, animated: true)
            return
        }
        guard let datasource = SettingManager.shared.getDatasource(by: key) else {
            self.view.makeToast(L10n.text("settings__feature__not_implemented_toast", fallback: "This feature is not implemented."))
            return
        }
        let vc = SettingsItemDetailViewController()
        self.hidesBottomBarWhenPushed = false
        vc.hidesBottomBarWhenPushed = true
        vc.configure(for: datasource)
        self.navigationController?.pushViewController(vc, animated: true)
    }
    
    internal func onDeleteXMPPAccount(jid: String) {
        QuitAccountPresenter(jid: jid).presentAndQuit(in: self) {
            self.unsubscribe()
        }
    }
}


final class SettingsPlaceholderViewController: UIViewController {
    private let screenTitle: String
    init(screenTitle: String) {
        self.screenTitle = screenTitle
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = screenTitle
        view.backgroundColor = .systemGroupedBackground
        let label = UILabel()
        label.text = L10n.text("settings__placeholder__coming_soon", fallback: "Coming soon")
        label.textColor = .secondaryLabel
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }
}

final class SettingsAboutWebViewController: UIViewController {
    static let pageURL = URL(string: "https://www.xabber.com/")!
    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.text("about", fallback: "About")
        let webView = WKWebView(frame: .zero)
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        webView.load(URLRequest(url: Self.pageURL))
    }
}
