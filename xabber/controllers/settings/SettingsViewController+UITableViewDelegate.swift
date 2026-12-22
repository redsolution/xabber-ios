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
import RealmSwift
import CocoaLumberjack
import YubiKit

extension SettingsViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        return InfoScreenSectionMetrics.headerHeight(for: datasource[section].title, section: section)
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        switch datasource[indexPath.section].section {
        case .xmppAccounts:
            if indexPath.row == (accounts?.count ?? 0) {
                if #available(iOS 26, *) {
                    return 52
                } else {
                    return 44
                }
            }
            return 64
        case .session:
            return tableView.estimatedRowHeight
        default:
                if #available(iOS 26, *) {
                    return 52
                } else {
                    return 44
                }
        }
    }
    
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        
        tableView.deselectRow(at: indexPath, animated: true)
        
        guard datasource[indexPath.section].childs.isNotEmpty else {
            switch datasource[indexPath.section].section {
            case .xmppAccounts:
                if indexPath.row == (accounts?.count ?? 0) {
                    self.addAccount()
                } else {
                    if let item = accounts?[indexPath.row] {
                        self.showAccountInfo(item.jid, isEnabled: item.enabled)
                    }
                }
            default: break
            }
            return
        }
        
        let menuItem = datasource[indexPath.section].childs[indexPath.row]

        if let key = menuItem.key {
            switch key {
                case .securitySettings:
                    let owners = accounts?.filter("enabled == true").map(\.jid) ?? [jid]
                    let controller = settingsController(for: .security, owner: jid, securityOwners: owners)
                    navigationController?.pushViewController(controller, animated: true)
                    return
                case .privacyProxy:
                    navigationController?.pushViewController(settingsController(for: .privacyProxy, owner: jid), animated: true)
                    return
                case .dataStorage:
                    navigationController?.pushViewController(settingsController(for: .dataStorage, owner: jid), animated: true)
                    return
                case .aboutPage:
                    navigationController?.pushViewController(settingsController(for: .about, owner: jid), animated: true)
                    return
                case .accountSessions:
                    navigationController?.pushViewController(settingsController(for: .devices, owner: jid), animated: true)
                    return
                case .xabberAccount:
                    let vc = XabberAccountWebViewController()
                    vc.owner = self.jid
                    vc.jid = self.jid
                    navigationController?.pushViewController(vc, animated: true)
                case .premium:
                    let vc = PremiumSubscribtionViewController()
                    vc.owner = self.jid
                    vc.jid = self.jid
                    navigationController?.pushViewController(vc, animated: true)
                case .manageStorage:
                    navigationController?.pushViewController(settingsController(for: .cloudStorage, owner: jid), animated: true)
                    return
                case .accountEncryption:
                    navigationController?.pushViewController(settingsController(for: .encryption, owner: jid), animated: true)
                    return
                case .subscriptions:
                    let vc = PremiumSubscribtionViewController()
                    vc.owner = self.jid
                    vc.jid = self.jid
                    navigationController?.pushViewController(vc, animated: true)
                    return
                    
                case .developer:
                    guard let datasource = SettingManager.shared.getDatasource(by: key.rawValue) else {
                        return
                    }
                    let vc = SettingsItemDetailViewController()
                    self.hidesBottomBarWhenPushed = false
                    vc.hidesBottomBarWhenPushed = true
                    vc.configure(for: datasource)
                    navigationController?.pushViewController(vc, animated: true)
                    return

                case .eula:
                    let vc = EULAViewController(mode: .viewOnly)
                    vc.hidesBottomBarWhenPushed = true
                    navigationController?.pushViewController(vc, animated: true)
                    return

                case .safetyReporting:
                    let vc = SafetyReportingViewController()
                    vc.hidesBottomBarWhenPushed = true
                    navigationController?.pushViewController(vc, animated: true)
                    return
                
                case .yubikey:
                    showYubikey()
                    return

                case .passcode:
                    switch PasscodeLockPolicy.accessForCurrentState(jid: self.jid) {
                    case .available:
                        navigationController?.pushViewController(ScreenLockViewController(), animated: true)
                    case .premiumRequired:
                        openScreenLockFeature(owner: self.jid)
                        return
                    case .disabledByConfig:
                        self.view.makeToast(L10n.text("settings__toast__passcode_lock_is_unavailable", fallback: "Passcode Lock is unavailable"))
                        return
                    }
                    
                default: break
            }
        }
        
        if let viewController = menuItem.viewController {
            let controller = viewController.init()
            if let privacy = controller as? PrivacySettingsViewController {
                privacy.recordingOwners = accounts?.filter("enabled == true").map(\.jid) ?? [jid]
            }
            if let tableVC = controller as? SimpleTableViewController {
                tableVC.datasource = menuItem
                tableVC.jid = self.jid
                tableVC.resources = self.resources
                tableVC.currentResource = self.currentResource
                navigationController?.pushViewController(tableVC, animated: true)
                return
            } else {
                navigationController?.pushViewController(controller, animated: true)
            }
            return
        }
        
        switch datasource[indexPath.section].section {
        case .interface, .settings, .languages:
            self.showSettings(by: menuItem.key?.rawValue)
            return
        case .session:
            return
        default:
            break
            //self.view.makeToast("Feature is non implemented")
        }
    }
    
    private func showYubikey() {
        if SignatureManager.shared.certificate != nil {
            let vc = YubikeySetupViewController()
            vc.isFromOnboarding = false
            vc.isModal = true
            vc.owner = AccountManager.shared.users.first?.jid ?? ""
            navigationController?.pushViewController(vc, animated: true)
        } else {
            SignatureManager.shared.delegate = self
            FeedbackManager.shared.tap()
            if YubiKitDeviceCapabilities.supportsISO7816NFCTags {
                YubiKitExternalLocalization.nfcScanAlertMessage = L10n.text("last_calls__nfc_scan_alert_message__register_yubikey_for_account", fallback: "Register Yubikey for account")
                YubiKitManager.shared.startNFCConnection()
                YubiKitManager.shared.delegate = SignatureManager.shared
                SignatureManager.shared.currentAction = .certificate
            }
        }
    }

    func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        switch editingStyle {
        case .none:
            break
        case .delete:
            if datasource[indexPath.section].section == .xmppAccounts,
                let jid = accounts?[indexPath.row].jid {
                self.onDeleteXMPPAccount(jid: jid)
            }
        case .insert:
            break
        @unknown default:
            break
        }
    }
    
    func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        print(sourceIndexPath, destinationIndexPath)
        var jids: [String] = accounts!.compactMap({ return $0.jid })
        if jids.count <= 1 { return }
        guard let sourceJid = accounts?[sourceIndexPath.row].jid else { return }
        
        jids.remove(at: sourceIndexPath.row)
        jids.insert(sourceJid, at: destinationIndexPath.row)
        
        do {
            let realm = try WRealm.safe()
            try realm.write {
                jids.enumerated().forEach { (item) in
                    realm.object(ofType: AccountStorageItem.self,
                                 forPrimaryKey: item.element)?.order = item.offset
                }
            }
        } catch {
            DDLogDebug("SettingsViewController: \(#function). \(error.localizedDescription)")
        }
    }
    
    func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath, toProposedIndexPath proposedDestinationIndexPath: IndexPath) -> IndexPath {
        if (accounts?.count ?? 0) <= 1 { return sourceIndexPath }
        if sourceIndexPath.section != proposedDestinationIndexPath.section {
            return sourceIndexPath
        }
        if proposedDestinationIndexPath.row == (accounts?.count ?? 0) {
            return sourceIndexPath
        }
        return proposedDestinationIndexPath
    }
}

enum ChatSettingsSection: String, CaseIterable {
    case about, interface, notifications, privacy, security, devices, encryption, language
    case cloudStorage = "cloud-storage"
    case dataStorage = "data-storage"
    case privacyProxy = "privacy-proxy"
}

extension SettingsViewController {
    func settingsController(for section: ChatSettingsSection, owner: String, securityOwners: [String]? = nil) -> UIViewController {
        switch section {
        case .about: return SettingsAboutWebViewController()
        case .interface: return InterfaceSettingsViewController()
        case .notifications: return NotificationsSettingsViewController()
        case .language: return LanguageSettingsViewController()
        case .dataStorage: return DataStorageSettingsViewController()
        case .privacy:
            let controller = PrivacySettingsViewController()
            controller.recordingOwners = [owner]
            return controller
        case .security:
            let controller = SecuritySettingsViewController(owners: securityOwners ?? [owner])
            controller.jid = owner
            controller.onYubikeyPressed = { [weak self] in self?.showYubikey() }
            return controller
        case .privacyProxy:
            return SecuritySettingsViewController(owners: [owner], mode: .privacyProxy)
        case .devices:
            let controller = DevicesListViewController()
            controller.configure(for: owner)
            return controller
        case .cloudStorage:
            let controller = CloudStorageViewController()
            controller.configure(jid: owner)
            return controller
        case .encryption:
            let controller = AccountEncryptionInfoViewController()
            controller.owner = owner
            return controller
        }
    }
}
