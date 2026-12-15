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
import XMPPFramework

extension ContactInfoViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        let title = datasource[section].title
        return InfoScreenSectionMetrics.headerHeight(for: title, section: section)
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        if datasource[indexPath.section].childs[indexPath.row].key == "circles" {
            return tableView.estimatedRowHeight
        }
        switch datasource[indexPath.section].childs[indexPath.row].kind {
            case .session:
                return tableView.estimatedRowHeight
            default:
                if #available(iOS 26, *) {
                    return 52
                } else {
                    if #available(iOS 26, *) {
                        return 52
                    } else {
                        return 44
                    }
                }
        }
    }
    
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let item = datasource[indexPath.section].childs[indexPath.row]
        if let key = item.key {
            switch key {
                case "jid_field":
                    let shareVC = UIActivityViewController(activityItems: [jid],
                                                           applicationActivities: [])
                    
                    if UIDevice.current.userInterfaceIdiom == .pad {
                        if let popoverController = shareVC.popoverPresentationController {
                            popoverController.sourceView = self.view
                            popoverController.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
                            popoverController.permittedArrowDirections = []
                        }
                    }
                    self.present(shareVC, animated: true, completion: nil)
                case "chat":
                    openChat()
                case "notify_chat_button":
                    onChangeNotifications()
                case "block":
                    onBlock()
                case ContactInfoBlockedSectionPolicy.unblockRowKey:
                    onBlock()
                case "delete_chat_button":
                    onDelete()
                case "qr_code":
                    onQRCode()
                case "circles":
                    editCircles()
                case "fingerprints":
                    showFingerprints()
                case "encrypted":
                    onStartEncryptedChat()
                case "report_user":
                    reportUser()
                #if DEBUG
                case "calls":
                    guard let realm = try? WRealm.safe() else { return }
                    let calls = CallsListCoordinator.contactCalls(in: realm, owner: owner, jid: jid)
                    let history = ContactCallsViewController(style: .insetGrouped)
                    history.title = item.title
                    history.calls = calls
                    AccountManager.shared.find(for: owner)?.cloudStorage.reconcileRecordings()
                    navigationController?.pushViewController(history, animated: true)
                #endif
                case "images":
                    let vc = PhotoGalleryForChatViewController()
                    vc.owner = self.owner
                    vc.jid = self.jid
                    vc.conversationType = self.conversationType
                    navigationController?.pushViewController(vc, animated: true)
                case "videos":
                    let vc = VideoGalleryForChatViewController()
                    vc.owner = self.owner
                    vc.jid = self.jid
                    vc.conversationType = self.conversationType
                    navigationController?.pushViewController(vc, animated: true)
                    
                case "voice":
                    let vc = VoiceGalleryForChatViewController()
                    vc.owner = self.owner
                    vc.jid = self.jid
                    vc.conversationType = self.conversationType
                    navigationController?.pushViewController(vc, animated: true)
                    
                case "files":
                    let vc = FilesGalleryForChatViewController()
                    vc.owner = self.owner
                    vc.jid = self.jid
                    vc.conversationType = self.conversationType
                    navigationController?.pushViewController(vc, animated: true)
                    
                default: break
            }
        }
    }
}

#if DEBUG
private final class ContactCallsViewController: UITableViewController {
    var calls: Results<MessageStorageItem>?
    private var token: NotificationToken?
    private var items: [LastCallsViewController.Datasource] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(LastCallsViewController.ItemCell.self,
                           forCellReuseIdentifier: LastCallsViewController.ItemCell.cellName)
        tableView.allowsSelection = false
        token = calls?.observe { [weak self] change in
            guard let self, let calls = self.calls, let realm = calls.realm else { return }
            self.items = CallsListCoordinator.mapDatasource(items: Array(calls), realm: realm)
            self.tableView.reloadData()
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        items.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        LastCallsViewController.historyCell(in: tableView, at: indexPath, item: items[indexPath.row])
    }
}
#endif
