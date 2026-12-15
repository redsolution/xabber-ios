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

extension LastCallsViewController: UITableViewDataSource {
    func numberOfSections(in tableView: UITableView) -> Int {
        return 1
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        return Self.historyCell(in: tableView, at: indexPath, item: datasource[indexPath.row])
    }

    static func historyCell(in tableView: UITableView, at indexPath: IndexPath, item: Datasource) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: LastCallsViewController.ItemCell.cellName, for: indexPath) as? LastCallsViewController.ItemCell
            else {
                fatalError()
        }
        cell.configure(
            owner: item.owner,
            jid: item.jid,
            avatarUrl: item.avatarUrl,
            username: item.username,
            date: item.date,
            direction: item.direction,
            outgoing: item.outgoing
        )
        cell.setMask()
        cell.applyPlainGroupedSystemBackground()
        #if DEBUG
        cell.bindRecording(owner: item.owner, jid: item.jid, primary: item.messagePrimary)
        #endif
        return cell
    }
    
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return datasource.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        nil
    }
}
