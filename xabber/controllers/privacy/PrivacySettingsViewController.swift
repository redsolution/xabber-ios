//
//  PrivacySettingsViewController.swift
//  xabber
//
//  Created by Игорь Болдин on 02.02.2024.
//  Copyright © 2024 Igor Boldin. All rights reserved.
//

import Foundation
import UIKit

class PrivacySettingsViewController: SimpleBaseViewController {
    
    class CheckmarkCell: UITableViewCell {
        static let cellName: String = "PrivacySettingsViewControllerCheckmarkCell"

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            selectionStyle = .none
            textLabel?.font = .preferredFont(forTextStyle: .body)
            textLabel?.adjustsFontForContentSizeCategory = true
            textLabel?.numberOfLines = 0
            textLabel?.isAccessibilityElement = false
            isAccessibilityElement = true
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func configure(title: String, key: String, isSelected: Bool) {
            textLabel?.text = title
            let configuration = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
            imageView?.image = UIImage(systemName: isSelected ? "largecircle.fill.circle" : "circle", withConfiguration: configuration)
            imageView?.tintColor = isSelected ? .systemTeal : .secondaryLabel
            imageView?.isAccessibilityElement = false
            accessoryType = .none
            accessibilityIdentifier = "privacy.deviceMetadata.\(key)"
            accessibilityLabel = title
            accessibilityTraits = isSelected ? [.button, .selected] : [.button]
        }
    }
    
    class BoolCell: UITableViewCell {
        static let cellName: String = "PrivacySettingsViewControllerBoolkCell"
        
        open var key: String!
        
        let switchView: UISwitch = {
            let view = UISwitch(frame: .zero)
            
            return view
        }()
        
        let titleLabel: UILabel = {
            let label = UILabel()
            
            return label
        }()
        
        let stack: UIStackView = {
            let stack = UIStackView()
            
            return stack
        }()
        
        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            contentView.addSubview(stack)
            stack.fillSuperviewWithOffset(top: 4, bottom: 4, left: 20, right: 16)
            stack.addArrangedSubview(self.titleLabel)
            stack.addArrangedSubview(self.switchView)
            switchView.addTarget(self, action: #selector(onSwitchChangeValue), for: .valueChanged)
            selectionStyle = .none
        }
        
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
        
        @objc
        private func onSwitchChangeValue(_ sender: UISwitch) {
            SettingManager.shared.saveItem(key: self.key, bool: sender.isOn)
        }
    }
    
    let tableView: UITableView = {
        let view = UITableView(frame: .zero, style: .insetGrouped)
        
        view.register(CheckmarkCell.self, forCellReuseIdentifier: CheckmarkCell.cellName)
        view.register(BoolCell.self, forCellReuseIdentifier: BoolCell.cellName)
        view.register(PrivacyPushChoiceCell.self, forCellReuseIdentifier: PrivacyPushChoiceCell.reuseIdentifier)
        view.estimatedRowHeight = 44
        
        return view
    }()
    
    struct Datasource {
        enum Section {
            case privacy
            case typing
            case media
            case pushNotifications
            case recording
        }
        
        enum ValueType {
            case boolean
            case checkobox
            case payloadChoice
            case recording
        }
        
        let section: Section
        let valueType: ValueType
        let title: String
        let key: String
        let footerLabel: String
        let childs: [Datasource]
    }
    
    var recordingOwners: [String] = []
    var datasource: [Datasource] = []
    var selectedValue: String = CommonConfigManager.shared.config.default_privacy_level
    var payloadModeProvider: () -> PushPayloadMode = { PushPayloadPreferences.current }
    var payloadModeSetter: (PushPayloadMode) -> Void = { PushPayloadPreferences.set($0) }
    
    override func loadDatasource() {
        super.loadDatasource()
        
        self.datasource = [
            Datasource(
                section: .privacy,
                valueType: .checkobox,
                title: L10n.text("privacy__title__device_metadata_sharing", fallback: "Device metadata"),
                key: "",
                footerLabel: L10n.text("privacy_settings__footer_label__incognito_mode_text_description", fallback: "Incognito Mode text description"),
                childs: [
                    Datasource(
                        section: .privacy,
                        valueType: .checkobox,
                        title: L10n.text("privacy__title__server_and_contacts", fallback: "Server and Contacts"),
                        key: SettingManager.PrivacyLevel.serverContacts.rawValue,
                        footerLabel: L10n.text("privacy_settings__footer_label__this_option_shares_your_device_information_type_and_os_with_both_the", fallback: "This option shares your device information (type and OS) with both the server and your contacts, allowing users to see which devices are connected to their account. Your contacts will also see information about your device, enhancing the user experience at the cost of some privacy."),
                        childs: []
                    ),
                    Datasource(
                        section: .privacy,
                        valueType: .checkobox,
                        title: L10n.text("privacy__title__server_only", fallback: "Server Only"),
                        key: SettingManager.PrivacyLevel.server.rawValue,
                        footerLabel: L10n.text("privacy_settings__footer_label__with_this_setting_your_device_information_is_shared_only_with_the_server", fallback: "With this setting, your device information is shared only with the server for device management, ensuring users can manage their connected devices. Contacts, however, will see anonymized data instead, preserving your privacy. This setting provides a balance between functional device management and personal privacy."),
                        childs: []
                    ),
                    Datasource(
                        section: .privacy,
                        valueType: .checkobox,
                        title: L10n.text("privacy__title__incognito_mode", fallback: "Incognito Mode"),
                        key: SettingManager.PrivacyLevel.incognito.rawValue,
                        footerLabel: L10n.text("privacy_settings__footer_label__incognito_mode_offers_maximum_privacy_by_not_sharing_any_device_details_both", fallback: "Incognito Mode offers maximum privacy by not sharing any device details. Both the server and your contacts will see only anonymized data, even in the context of device management. This setting ensures your device information remains completely private, prioritizing user anonymity over personalized device management."),
                        childs: []
                    )
                ]
            ),
            Datasource(
                section: .typing,
                valueType: .boolean,
                title: L10n.text("privacy__title__typing_notifications", fallback: "Typing Notifications"),
                key: "",
                footerLabel: L10n.text("privacy_settings__footer_label__typing_notifications_text_description", fallback: "typing notifications text description"),
                childs: [
                    Datasource(
                        section: .privacy,
                        valueType: .boolean,
                        title: L10n.text("privacy__title__send_typing_notifications", fallback: "Send typing notifications"),
                        key: SettingManager.PrivacySettings.typingNotification.rawValue,
                        footerLabel: L10n.text("privacy_settings__footer_label__server_and_contacts_text_description", fallback: "Server and Contacts text description"),
                        childs: []
                    )
                ]
            ),
            Datasource(
                section: .pushNotifications,
                valueType: .payloadChoice,
                title: L10n.text("settings_account__label_push_notifications", fallback: "Push notifications"),
                key: "",
                footerLabel: L10n.text("notifications_settings__payload_mode__footer", fallback: "Choose preferred push content. Full can include the message; partial loads it when needed."),
                childs: [
                    Datasource(section: .pushNotifications, valueType: .payloadChoice,
                               title: L10n.text("notifications_settings__payload_mode__full", fallback: "Full"),
                               key: PushPayloadMode.full.rawValue, footerLabel: "", childs: []),
                    Datasource(section: .pushNotifications, valueType: .payloadChoice,
                               title: L10n.text("notifications_settings__payload_mode__partial", fallback: "Partial"),
                               key: PushPayloadMode.summary.rawValue, footerLabel: "", childs: [])
                ]
            )
        ]
        
        #if DEBUG
        let owners = recordingOwners.filter { !$0.isEmpty }
        if CommonConfigManager.shared.config.support_calls, !owners.isEmpty {
            let title = RecordingSettingsViewController.sectionTitle
            let rows = owners.map {
                Datasource(section: .recording, valueType: .recording,
                           title: owners.count == 1 ? title : $0, key: $0, footerLabel: "", childs: [])
            }
            datasource.append(Datasource(section: .recording, valueType: .recording,
                title: owners.count == 1 ? "" : title, key: "", footerLabel: "", childs: rows))
        }
        #endif
        self.selectedValue = SettingManager.shared.getString(for: "privacy_level") ?? CommonConfigManager.shared.config.default_privacy_level
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    override func activateConstraints() {
        super.activateConstraints()
        self.tableView.fillSuperview()
    }
    
    override func configure() {
        super.configure()
        self.view.addSubview(self.tableView)
        self.navigationItem.title = L10n.text("privacy__title__privacy_settings", fallback: "Privacy settings")
        self.navigationController?.isNavigationBarHidden = false
        if CommonConfigManager.shared.config.use_large_title {
            self.navigationItem.largeTitleDisplayMode = .automatic
        } else {
            self.navigationItem.largeTitleDisplayMode = .never
        }
        self.navigationController?.navigationBar.prefersLargeTitles = CommonConfigManager.shared.config.use_large_title
        self.navigationController?.navigationBar.setBackgroundImage(UIImage(), for: .default)
        self.navigationController?.navigationBar.shadowImage = UIImage()
        self.navigationController?.navigationBar.setNeedsLayout()
        self.tableView.delegate = self
        self.tableView.dataSource = self
    }
}

extension PrivacySettingsViewController: UITableViewDataSource {
    
    func numberOfSections(in tableView: UITableView) -> Int {
        return self.datasource.count
    }
    
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return self.datasource[section].childs.count
    }
    
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let item =  self.datasource[indexPath.section].childs[indexPath.row]
        switch item.valueType {
            case .recording:
                let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
                cell.textLabel?.text = item.title
                cell.textLabel?.numberOfLines = 0
                cell.accessoryType = .disclosureIndicator
                cell.accessibilityIdentifier = "privacy.callRecording"
                return cell
            case .checkobox:
                guard let cell = tableView.dequeueReusableCell(withIdentifier: CheckmarkCell.cellName, for: indexPath) as? CheckmarkCell else {
                    fatalError()
                }
                cell.configure(title: item.title, key: item.key, isSelected: selectedValue == item.key)
                return cell
            case .payloadChoice:
                guard let cell = tableView.dequeueReusableCell(withIdentifier: PrivacyPushChoiceCell.reuseIdentifier, for: indexPath) as? PrivacyPushChoiceCell,
                      let mode = PushPayloadMode(rawValue: item.key) else { return UITableViewCell() }
                cell.configure(title: item.title, isSelected: payloadModeProvider() == mode,
                               accessibilityIdentifier: mode == .full ? "notifications.payloadMode.full" : "notifications.payloadMode.partial")
                return cell
            case .boolean:
                guard let cell = tableView.dequeueReusableCell(withIdentifier: BoolCell.cellName, for: indexPath) as? BoolCell else {
                    fatalError()
                }
                cell.key = item.key
                cell.titleLabel.text = item.title
                cell.switchView.setOn(SettingManager.shared.get(bool: item.key), animated: false)
                
                return cell
        }
        
    }
    
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return datasource[section].title
    }
    
    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        let item = datasource[section]
        if item.section == .pushNotifications { return item.footerLabel }
        if item.section != .privacy { return nil }
        guard let index = item.childs.firstIndex(where: { $0.key == self.selectedValue }) else {
            return nil
        }
        return item.childs[index].footerLabel
    }
    
    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        switch datasource[indexPath.section].section {
        case .privacy, .pushNotifications, .recording: return UITableView.automaticDimension
        default: return 40
        }
    }
    
}

extension PrivacySettingsViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let item = datasource[indexPath.section]
        #if DEBUG
        if item.section == .recording {
            tableView.deselectRow(at: indexPath, animated: true)
            guard let next = recordingDestination(owner: item.childs[indexPath.row].key) else {
                view.makeToast(L10n.text("calls__recording__premium_required", fallback: "Call recording requires a Premium subscription."))
                return
            }
            navigationController?.pushViewController(next, animated: true)
            return
        }
        #endif
        if item.section == .privacy {
            self.selectedValue = item.childs[indexPath.row].key
            tableView.reloadSections(IndexSet([indexPath.section]), with: .none)
            SettingManager.shared.saveItem(key: "privacy_level", string: self.selectedValue)
        } else if item.section == .pushNotifications,
                  let mode = PushPayloadMode(rawValue: item.childs[indexPath.row].key) {
            tableView.deselectRow(at: indexPath, animated: true)
            guard payloadModeProvider() != mode else { return }
            payloadModeSetter(mode)
            tableView.reloadSections(IndexSet(integer: indexPath.section), with: .none)
        }
    }
}



private final class PrivacyPushChoiceCell: UITableViewCell {
    static let reuseIdentifier = "PrivacyPushChoiceCell"

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: .default, reuseIdentifier: reuseIdentifier)
        textLabel?.font = .preferredFont(forTextStyle: .body)
        textLabel?.adjustsFontForContentSizeCategory = true
        textLabel?.numberOfLines = 0
        textLabel?.isAccessibilityElement = false
        isAccessibilityElement = true
        selectionStyle = .default
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, isSelected: Bool, accessibilityIdentifier: String) {
        textLabel?.text = title
        textLabel?.textColor = .label
        accessoryType = isSelected ? .checkmark : .none
        accessoryView = nil
        imageView?.image = nil
        self.accessibilityIdentifier = accessibilityIdentifier
        accessibilityLabel = title
        accessibilityTraits = isSelected ? [.button, .selected] : [.button]
    }
}


#if DEBUG
extension PrivacySettingsViewController {
    func recordingDestination(owner: String) -> UIViewController? {
        guard !owner.isEmpty else { return nil }
        if CallRecordingCapture.canStart(owner: owner) {
            return RecordingSettingsViewController(preferences: RecordingPreferences(owner: owner))
        }
        let cabinet = XabberAccountWebViewController()
        cabinet.destination = .callRecording
        guard CommonConfigManager.shared.config.support_xabber_account, cabinet.initialURL != nil else { return nil }
        cabinet.owner = owner
        cabinet.jid = owner
        return cabinet
    }
}

final class RecordingSettingsViewController: UITableViewController {
    static var sectionTitle: String {
        L10n.text("calls__recording__preferences", fallback: "Call recording")
    }
    private let preferences: RecordingPreferences

    private let destination: String?
    private var start: ((Bool) -> Bool)?
    private var automaticChoice: Bool
    private var announcementChoice: Bool

    init(preferences: RecordingPreferences, destination: String? = nil, start: ((Bool) -> Bool)? = nil) {
        self.preferences = preferences
        self.destination = destination
        self.start = start
        automaticChoice = preferences.automatic
        announcementChoice = preferences.announce
        super.init(style: .insetGrouped)
        title = Self.sectionTitle
        if destination != nil {
            navigationItem.largeTitleDisplayMode = .never
            navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel,
                target: self, action: #selector(cancelRecording))
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                title: L10n.text("calls__recording__record", fallback: "Record"), style: .done,
                target: self, action: #selector(confirmRecording))
            navigationItem.leftBarButtonItem?.accessibilityIdentifier = "callRecording.hint.cancel"
            navigationItem.rightBarButtonItem?.accessibilityIdentifier = "callRecording.hint.start"
            navigationItem.rightBarButtonItem?.accessibilityLabel = L10n.text("calls__recording__start", fallback: "Start recording")
        }
    }

    func invalidateRecording() {
        start = nil
    }

    @objc func cancelRecording() {
        invalidateRecording()
        dismiss(animated: true)
    }

    @objc func confirmRecording() {
        guard let start else { return }
        self.start = nil
        if start(announcementChoice) {
            preferences.automatic = automaticChoice
            preferences.announce = announcementChoice
        }
        dismiss(animated: true)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        let automatic = indexPath.section == 0
        let label = automatic
            ? L10n.text("calls__recording__automatic", fallback: "Record all calls automatically")
            : L10n.text("calls__recording__announce", fallback: "Announce recording to the other party")
        let toggle = UISwitch()
        toggle.accessibilityLabel = label
        toggle.accessibilityIdentifier = automatic ? "callRecording.automatic" : "callRecording.announce"
        toggle.isOn = automatic ? automaticChoice : announcementChoice
        toggle.addAction(UIAction { [weak self, weak toggle] _ in
            guard let self, let toggle else { return }
            if toggle.isOn && !CallRecordingCapture.canStart(owner: self.preferences.owner) {
                toggle.setOn(false, animated: true)
                self.view.makeToast(L10n.text("calls__recording__premium_required", fallback: "Call recording requires a Premium subscription."))
                return
            }
            if automatic { self.automaticChoice = toggle.isOn }
            else { self.announcementChoice = toggle.isOn }
            if self.destination == nil {
                if automatic { self.preferences.automatic = toggle.isOn }
                else { self.preferences.announce = toggle.isOn }
            } else if !automatic {
                self.tableView.reloadSections(IndexSet(integer: 1), with: .none)
            }
        }, for: .valueChanged)
        cell.textLabel?.numberOfLines = 0
        cell.textLabel?.text = label
        cell.accessoryView = toggle
        cell.selectionStyle = .none
        return cell
    }

    private var notice: String {
        announcementChoice
            ? L10n.text("calls__recording__notice", fallback: "Both voices will be saved in Files. The other person will hear a recording notice. Ask for their consent first.")
            : L10n.text("calls__recording__silent", fallback: "Both voices will be saved in Files. No announcement will be played. Ask for consent before recording.")
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard destination != nil, section == 0 else { return nil }
        return L10n.text("calls__recording__confirm", fallback: "Record this call?")
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if let destination {
            if section == 0 { return destination }
            let warning = L10n.text("calls__recording__responsibility", fallback: "You are responsible for following local laws on call recording.")
            return [notice, warning].joined(separator: "\n\n")
        }
        return section == 0
            ? L10n.text("calls__recording__automatic_help", fallback: "Recording starts when a call connects. Recordings are saved on this device and uploaded to your gallery when available. Ask for consent before recording.")
            : L10n.text("calls__recording__announce_help", fallback: "The other person hears a spoken notice once per call when recording starts. If muted, the notice waits until you unmute.")
    }
}
#endif
