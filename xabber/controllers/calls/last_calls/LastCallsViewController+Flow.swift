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

extension LastCallsViewController: SignatureManagerDelegate {
    func didConnectionStop(with error: Error?) {
        
    }
    
    func didGenerateDigitalSignature(with error: Error?) {
        
    }
    
    func retrieveCertificate(with error: Error?) {
        if let error = error {
            DispatchQueue.main.async {
                self.view.makeToast(L10n.text("message_manager_error_internal", fallback: "Internal error"))
            }
        } else {
            DispatchQueue.main.async {
                let vc = YubikeySetupViewController()
                vc.isFromOnboarding = false
                vc.owner = AccountManager.shared.users.first?.jid ?? ""
                self.navigationController?.pushViewController(vc, animated: true)
            }
        }
    }
    
    func retrieveYubikeyInfo(with error: Error?) {
        
    }
}

extension LastCallsViewController {
    internal func onCall(jid: String, owner: String) {
        VoIPManager.shared.startCall(owner: owner, jid: jid)
//        CallManager.shared.startCall(self, owner: owner, to: jid, type: .audio)
    }
    
    internal func onDelete(_ item: Datasource) {
        do {
            let realm = try WRealm.safe()
            try MessageDeleteManager.hideLocally(primaries: [item.messagePrimary], owner: item.owner,
                                                  in: realm, symmetric: false)
            if let referencePrimary = item.referencePrimary,
               referencePrimary.hasPrefix(item.owner + "_") {
                let callId = String(referencePrimary.dropFirst(item.owner.count + 1))
                try realm.write {
                    realm.object(ofType: CallMetadataStorageItem.self, forPrimaryKey: callId)?.isDeleted = true
                }
            }
            applyCallDatasource(datasource.filter {
                $0.owner != item.owner || $0.messagePrimary != item.messagePrimary
            })
            AccountManager.shared.find(for: item.owner)?.action { user, stream in
                guard stream.isAuthenticated else { return }
                user.msgDeleteManager.deleteMessage(stream, primary: item.messagePrimary, symmetric: false) { error, _ in
                    if let error { DispatchQueue.main.async { ToastPresenter().presentError(message: error) } }
                }
            }
        } catch {
            ToastPresenter().presentError(message: MessageDeleteManager.rewriteUnavailable)
        }
    }
}
