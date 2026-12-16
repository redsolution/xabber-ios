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

import UIKit

import LocalAuthentication

enum ScreenLockPreferences {
    private static func validOffset(_ value: Int) -> Int {
        PasscodeSettingsOptionLocalization.displayedAttemptOffsets.contains(value) ? value : 0
    }

    static var displayedAttemptOffset: Int {
        get {
            validOffset(SettingManager.shared.getInt(for: "", scope: .security,
                key: SettingsViewController.Datasource.Keys.displayedAttempts.rawValue))
        }
        set {
            SettingManager.shared.saveItem(for: "", scope: .security,
                key: SettingsViewController.Datasource.Keys.displayedAttempts.rawValue, value: validOffset(newValue))
        }
    }

    static var showsAttempts: Bool {
        SettingManager.shared.get(bool: SettingsViewController.Datasource.Keys.showAttempts.rawValue)
    }

    static func displayedRemaining(_ remaining: Int?, show: Bool, offset: Int) -> Int? {
        guard show, let remaining, remaining > 0 else { return nil }
        let (count, overflow) = remaining.addingReportingOverflow(validOffset(offset))
        return overflow ? remaining : count
    }

    static func prepareEnrollment() {
        // Stage a finite period before the verifier can commit, including interrupted enrollment.
        displayedAttemptOffset = 0
        ScreenLockPreferences.period = 3600
        ScreenLockPreferences.biometrics = false
        typealias Keys = SettingsViewController.Datasource.Keys
        SettingManager.shared.saveItem(for: "", scope: .security, key: Keys.passcodeAttempts.rawValue, value: 5)
        SettingManager.shared.saveItem(key: Keys.showAttempts.rawValue, bool: true)
    }

    static var blurEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "screenLockBlur") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "screenLockBlur") }
    }

    static var biometrics: Bool {
        get { SettingManager.shared.getKeyBool(for: "", scope: .security, key: "support_touch_id") ?? false }
        set { SettingManager.shared.saveItem(for: "", scope: .security, key: "support_touch_id", value: newValue) }
    }

    static var period: Int {
        get { SettingManager.shared.getInt(for: "", scope: .security, key: "passcode_timer") }
        set {
            SettingManager.shared.saveItem(for: "", scope: .security, key: "passcode_timer", value: newValue)
            ApplicationStateManager.shared.period = TimeInterval(newValue)
        }
    }
}

final class ScreenLockViewController: UITableViewController {
    enum Row: String { case enable, disable, change, timer, attempts, showAttempts, displayedAttempts, biometric, blur, erase }
    static func rows(enabled: Bool, biometric: Bool, required: Bool = false) -> [[Row]] {
        guard enabled else { return [[.enable], [.blur]] }
        var options: [Row] = [.timer, .attempts, .showAttempts, .displayedAttempts]
        if biometric { options.append(.biometric) }
        return [required ? [.change] : [.disable, .change], options + [.blur, .erase]]
    }

    static func status(_ on: Bool) -> String {
        on ? LockCopy.on : LockCopy.off
    }

    private var sections = [[Row]]()
    private var attemptLimit: Int?
    private var eraseEnabled = false
    private var showIntro = true
    private var biometricType = LABiometryType.none
    private let store = PasscodeCredentialStore.shared

    init() { super.init(style: .insetGrouped) }
    required init?(coder: NSCoder) { fatalError() }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        title = LockCopy.title
        do {
            let state = try store.enrollmentState()
            guard state == .enrolled || state == .notEnrolled else { throw PasscodeCredentialStore.Error.storageUnavailable }
            let enabled = state == .enrolled
            if enabled { showIntro = false }
            attemptLimit = enabled ? try store.attemptLimit() : nil
            eraseEnabled = enabled ? try store.hasEraseCode() : false
            let context = LAContext()
            _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            biometricType = context.biometryType
            sections = Self.rows(enabled: enabled, biometric: biometricType != .none, required: CommonConfigManager.shared.config.required_touch_id_or_password)
            tableView.tableHeaderView = showIntro ? introduction() : nil
            tableView.reloadData()
        } catch {
            ApplicationStateManager.shared.runPincodeTask(animated: false, force: true)
        }
    }

    private func introduction() -> UIView {
        let icon = UIImageView(image: UIImage(systemName: "lock.shield.fill"))
        icon.contentMode = .scaleAspectFit
        icon.heightAnchor.constraint(equalToConstant: 104).isActive = true
        let label = UILabel()
        label.text = LockCopy.title
        label.font = .preferredFont(forTextStyle: .title2)
        let info = UILabel()
        info.text = L10n.text("settings__passcode__warning", fallback: "Protect the app with a passcode. If you forget it, you will need to reinstall the app.")
        info.numberOfLines = 0
        info.textAlignment = .center
        info.font = .preferredFont(forTextStyle: .body)
        info.textColor = .secondaryLabel
        let stack = UIStackView(arrangedSubviews: [icon, label, info])
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 52, leading: 32, bottom: 8, trailing: 32)
        stack.axis = .vertical
        stack.spacing = 16
        stack.alignment = .center
        return stack
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let header = tableView.tableHeaderView else { return }
        let size = header.systemLayoutSizeFitting(CGSize(width: tableView.bounds.width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        if header.frame.size != size {
            header.frame.size = size
            tableView.tableHeaderView = header
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].count }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 1, attemptLimit != nil, ScreenLockPreferences.showsAttempts,
           ScreenLockPreferences.displayedAttemptOffset > 0 {
            return L10n.text("settings__screen_lock__offset_hint", fallback: "Only the displayed count changes. All local data is erased at the actual attempt limit.")
        }
        guard section == 0 else { return nil }
        return showIntro || sections[0].first == .enable ? LockCopy.initial : LockCopy.limit
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let row = sections[path.section][path.row]
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.accessibilityIdentifier = "settings.screenLock." + row.rawValue
        cell.textLabel?.numberOfLines = 0
        switch row {
        case .enable, .disable, .change:
            cell.textLabel?.text = row == .enable ? LockCopy.enable : row == .disable ? LockCopy.disable : LockCopy.change
            cell.textLabel?.textColor = view.tintColor
            if showIntro { cell.textLabel?.textAlignment = .center }
        case .timer:
            cell.textLabel?.text = L10n.text("settings__title__auto_lock", fallback: "Auto-Lock")
            configureMenu(cell, values: PasscodeSettingsOptionLocalization.autoLockSeconds,
                          current: ScreenLockPreferences.period, title: timerTitle) { [weak self] seconds in
                ScreenLockPreferences.period = seconds
                self?.tableView.reloadData()
            }
        case .attempts:
            cell.textLabel?.text = L10n.text("settings__title__attempts", fallback: "Attempts")
            configureMenu(cell, values: PasscodeSettingsOptionLocalization.attemptLimits,
                          current: attemptLimit ?? 0, title: {
                PasscodeSettingsOptionLocalization.attemptLimitTitle(attempts: $0, localizer: LocalizationRuntime.shared.service)
            }) { [weak self] limit in
                self?.open(.verifyCurrent(.attempts(limit)))
            }
        case .showAttempts:
            cell.textLabel?.text = L10n.text("settings__title__show_attempts_left", fallback: "Show attempts left")
            let toggle = UISwitch()
            toggle.accessibilityIdentifier = "settings.screenLock.showAttempts.switch"
            toggle.isOn = ScreenLockPreferences.showsAttempts
            toggle.addAction(UIAction { [weak self, weak toggle] _ in
                guard let toggle else { return }
                let requested = toggle.isOn
                toggle.setOn(!requested, animated: false)
                self?.open(.verifyCurrent(.showAttempts(requested)))
            }, for: .valueChanged)
            cell.accessoryView = toggle
            cell.selectionStyle = .none
        case .displayedAttempts:
            cell.textLabel?.text = L10n.text("settings__screen_lock__offset", fallback: "Extra attempts shown")
            configureMenu(cell, values: PasscodeSettingsOptionLocalization.displayedAttemptOffsets,
                          current: ScreenLockPreferences.displayedAttemptOffset, title: {
                PasscodeSettingsOptionLocalization.displayedAttemptOffsetTitle(offset: $0, localizer: LocalizationRuntime.shared.service)
            }) { [weak self] offset in
                self?.open(.verifyCurrent(.displayedAttempts(offset)))
            }
            let enabled = attemptLimit != nil && ScreenLockPreferences.showsAttempts
            cell.textLabel?.isEnabled = enabled
            (cell.accessoryView as? UIButton)?.isEnabled = enabled
        case .biometric, .blur:
            let blur = row == .blur
            cell.textLabel?.text = blur ? LockCopy.blur : (biometricType == .faceID ? LockCopy.face : LockCopy.touch)
            let toggle = UISwitch()
            toggle.accessibilityIdentifier = cell.accessibilityIdentifier.map { $0 + ".switch" }
            toggle.isOn = blur ? ScreenLockPreferences.blurEnabled : ScreenLockPreferences.biometrics
            toggle.addAction(UIAction { [weak self, weak toggle] _ in
                guard let toggle else { return }
                if blur { ScreenLockPreferences.blurEnabled = toggle.isOn }
                else if toggle.isOn { toggle.isOn = false; self?.enableBiometrics() }
                else { ScreenLockPreferences.biometrics = false }
            }, for: .valueChanged)
            cell.accessoryView = toggle
            cell.selectionStyle = .none
        case .erase:
            cell.textLabel?.text = LockCopy.erase
            cell.detailTextLabel?.text = Self.status(eraseEnabled)
            cell.accessoryType = .disclosureIndicator
        }
        return cell
    }

    private func configureMenu(_ cell: UITableViewCell, values: [Int], current: Int,
                               title: (Int) -> String, select: @escaping (Int) -> Void) {
        let button = UIButton(type: .system)
        button.setTitle(title(current), for: .normal)
        button.accessibilityIdentifier = cell.accessibilityIdentifier.map { $0 + ".menu" }
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.menu = UIMenu(children: values.map { value in
            UIAction(title: title(value), state: value == current ? .on : .off) { _ in
                if value != current { select(value) }
            }
        })
        button.showsMenuAsPrimaryAction = true
        button.sizeToFit()
        button.frame.size.width = min(button.bounds.width, tableView.bounds.width * 0.46)
        cell.accessoryView = button
        cell.selectionStyle = .none
    }

    private func timerTitle(_ seconds: Int) -> String {
        switch seconds {
        case 0: return LockCopy.disabled
        case 3600: return LockCopy.hour
        case 18000: return LockCopy.hours
        default: return PasscodeSettingsOptionLocalization.autoLockTitle(seconds: seconds, localizer: LocalizationRuntime.shared.service)
        }
    }

    private func enableBiometrics() {
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
            localizedReason: L10n.text("settings__biometrics__unlock_reason", fallback: "Unlock application with biometrics")) { [weak self] success, _ in
            DispatchQueue.main.async {
                guard let self, self.viewIfLoaded?.window != nil, success,
                      !PasscodeWipeCoordinator.shared.isPending,
                      (try? self.store.enrollmentState()) == .enrolled else { return }
                ScreenLockPreferences.biometrics = true
                self.tableView.reloadData()
            }
        }
    }

    private func open(_ mode: PasscodeViewController.Mode) {
        navigationController?.pushViewController(PasscodeViewController(mode: mode), animated: true)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        switch sections[path.section][path.row] {
        case .enable: open(.createNew)
        case .change: open(.verifyCurrent(.change))
        case .disable, .erase:
            let erase = sections[path.section][path.row] == .erase
            let alert = UIAlertController(title: erase ? LockCopy.erase : LockCopy.disable,
                message: erase ? LockCopy.warning : LockCopy.remove, preferredStyle: .alert)
            if erase {
                alert.addAction(UIAlertAction(title: eraseEnabled ? LockCopy.change : LockCopy.enable, style: .default) { [weak self] _ in
                    self?.open(.verifyCurrent(.setErase))
                })
            }
            if !erase || eraseEnabled {
                alert.addAction(UIAlertAction(title: LockCopy.disable, style: .destructive) { [weak self] _ in
                    self?.open(.verifyCurrent(erase ? .removeErase : .remove))
                })
            }
            alert.addAction(UIAlertAction(title: L10n.text("common__action__cancel", fallback: "Cancel"), style: .cancel))
            present(alert, animated: true)
        default: break
        }
    }
}

final class PasscodeViewController: UIViewController {
    enum VerifiedAction: Equatable { case change, remove, setErase, removeErase, attempts(Int), showAttempts(Bool), displayedAttempts(Int) }
    enum Mode { case createNew, verifyCurrent(VerifiedAction) }
    private let store = PasscodeCredentialStore.shared
    private let digits = PasscodeEdtitView()
    private let password = UITextField()
    private let prompt = UILabel()
    private let errorLabel = UILabel()
    private let options = UIButton(type: .system)
    private var format = PasscodeCredentialStore.Format.six
    private var action: VerifiedAction?
    private var verifying = false
    private var first: String?
    private var busy = false
    private var formatLocked = false

    init(mode: Mode) {
        if case .verifyCurrent(let action) = mode {
            self.action = action
            verifying = true
        }
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        password.isSecureTextEntry = true
        password.borderStyle = .roundedRect
        password.returnKeyType = .done
        password.addTarget(self, action: #selector(submitPassword), for: .editingDidEndOnExit)
        digits.didFinishedEnterCode = { [weak self] in self?.submit($0) }
        options.setTitle(LockCopy.options, for: .normal)
        options.showsMenuAsPrimaryAction = true
        errorLabel.textColor = .systemRed
        for label in [prompt, errorLabel] {
            label.textAlignment = .center
            label.numberOfLines = 0
            label.font = .preferredFont(forTextStyle: .body)
        }
        let stack = UIStackView(arrangedSubviews: [prompt, digits, password, errorLabel, options])
        stack.axis = .vertical
        stack.spacing = 14
        let preferredWidth = stack.widthAnchor.constraint(equalToConstant: 280)
        preferredWidth.priority = .defaultHigh
        preferredWidth.isActive = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            NSLayoutConstraint(item: stack, attribute: .centerY, relatedBy: .equal, toItem: view.keyboardLayoutGuide, attribute: .top, multiplier: 0.55, constant: 0),
            stack.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
            stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 216)
        ])
        do {
            if verifying {
                format = try store.format()
                formatLocked = try store.hasEraseCode()
            }
            update()
        } catch { block() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        focus()
    }

    private func focus() {
        guard !busy else { return }
        if format == .password { password.becomeFirstResponder() }
        else { digits.becomeFirstResponder() }
    }

    private func update() {
        title = action == .setErase && !verifying ? LockCopy.erase : LockCopy.title
        digits.maxLength = format.digits
        digits.code = ""
        password.text = nil
        password.isHidden = format != .password
        digits.isHidden = !password.isHidden
        options.isHidden = verifying || first != nil || action == .setErase
        prompt.text = verifying ? L10n.text("passcode__content__enter_passcode", fallback: "Enter passcode")
            : first == nil ? (format == .password ? LockCopy.passwordHint : LockCopy.enter)
            : L10n.text("settings__passcode__confirm_prompt", fallback: "Confirm your new passcode")
        password.accessibilityLabel = prompt.text
        errorLabel.text = nil
        let formats: [(PasscodeCredentialStore.Format, String)] = [(.six, LockCopy.six), (.four, LockCopy.four), (.password, LockCopy.password)]
        options.menu = UIMenu(children: formats.map { choice, title in
            UIAction(title: title, state: choice == format ? .on : .off) { [weak self] _ in
                guard let self, !self.busy else { return }
                if self.formatLocked && choice != self.format {
                    self.errorLabel.text = LockCopy.locked
                    return
                }
                self.format = choice
                self.update()
                self.focus()
            }
        })
    }

    @objc private func submitPassword() { submit(password.text ?? "") }

    private func submit(_ code: String) {
        guard !busy else { return }
        guard format.accepts(code) else { errorLabel.text = LockCopy.passwordHint; return }
        if !verifying {
            guard let first else {
                first = code
                update()
                focus()
                return
            }
            self.first = nil
            guard first.utf8.elementsEqual(code.utf8) else {
                update()
                errorLabel.text = L10n.text("passcode__presentation_call__passcodes_did_not_match_try_again", fallback: "Passcodes did not match. Try again.")
                focus()
                return
            }
        }
        busy = true
        navigationItem.hidesBackButton = true
        if !verifying && self.action == nil {
            ScreenLockPreferences.prepareEnrollment()
        }
        view.endEditing(true)
        password.text = nil
        digits.code = ""
        let verify = verifying
        let format = self.format
        let action = self.action
        DispatchQueue.global(qos: .userInitiated).async { [store, weak self] in
            let result = Result { () throws -> PasscodeCredentialStore.VerificationResult in
                if verify { return try store.verify(code) }
                if action == .setErase {
                    try store.setEraseCode(code)
                } else {
                    let attempts = action == .change ? try store.attemptLimit() : 5
                    try store.enroll(code, attempts: attempts, format: format)
                }
                return .matched
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.navigationItem.hidesBackButton = false
                switch result {
                case .success(.matched): self.finish()
                case .success(.incorrect):
                    self.errorLabel.text = L10n.text("passcode__presentation_call__incorrect_passcode_try_again", fallback: "Incorrect passcode. Try again.")
                    self.focus()
                case .failure(PasscodeCredentialStore.Error.duplicateCode):
                    self.update()
                    self.errorLabel.text = LockCopy.duplicate
                    self.focus()
                default: self.block()
                }
            }
        }
    }

    private func block() {
        busy = true
        ApplicationStateManager.shared.runPincodeTask(animated: false, force: true)
    }

    private func finish() {
        guard let navigationController, navigationController.topViewController === self else { return }
        do {
            if verifying {
                switch action {
                case .change, .setErase:
                    verifying = false
                    update()
                    focus()
                    return
                case .remove:
                    guard !CommonConfigManager.shared.config.required_touch_id_or_password else { return }
                    try store.clear()
                    ScreenLockPreferences.biometrics = false
                case .removeErase:
                    try store.setEraseCode(nil)
                case .attempts(let limit):
                    try store.setAttemptLimit(limit == 0 ? nil : limit)
                    SettingManager.shared.saveItem(for: "", scope: .security,
                        key: SettingsViewController.Datasource.Keys.passcodeAttempts.rawValue, value: limit)
                case .displayedAttempts(let offset):
                    ScreenLockPreferences.displayedAttemptOffset = offset
                case .showAttempts(let enabled):
                    SettingManager.shared.saveItem(key: SettingsViewController.Datasource.Keys.showAttempts.rawValue, bool: enabled)
                case nil: return
                }
            }
            navigationController.popViewController(animated: true)
        } catch { block() }
    }
}

private enum LockCopy {
    static var title: String { L10n.text("settings__screen_lock__title", fallback: "Screen lock") }
    static var change: String { L10n.text("settings__title__change_passcode", fallback: "Change Passcode") }
    static var disable: String { L10n.text("settings__title__turn_passcode_off", fallback: "Turn Passcode Off") }
    static var on: String { L10n.text("settings__screen_lock__on", fallback: "On") }
    static var off: String { L10n.text("settings__screen_lock__off", fallback: "Off") }
    static var enable: String { L10n.text("settings__screen_lock__enable", fallback: "Turn Passcode On") }
    static var blur: String { L10n.text("settings__screen_lock__blur", fallback: "Blur Screen on Dismiss") }
    static var erase: String { L10n.text("settings__screen_lock__erase", fallback: "Code for Clear All Data") }
    static var face: String { L10n.text("settings__screen_lock__face", fallback: "Unlock with Face ID") }
    static var touch: String { L10n.text("settings__screen_lock__touch", fallback: "Unlock with Touch ID") }
    static var disabled: String { L10n.text("settings__screen_lock__disabled", fallback: "Disabled") }
    static var hour: String { L10n.text("settings__screen_lock__hour", fallback: "If away for 1 hour") }
    static var hours: String { L10n.text("settings__screen_lock__hours", fallback: "If away for 5 hours") }
    static var options: String { L10n.text("settings__screen_lock__options", fallback: "Passcode Options") }
    static var six: String { L10n.text("settings__screen_lock__six", fallback: "6-Digit Code") }
    static var four: String { L10n.text("settings__screen_lock__four", fallback: "4-Digit Code") }
    static var password: String { L10n.text("settings__screen_lock__password", fallback: "Alphanumeric Password") }
    static var enter: String { L10n.text("settings__screen_lock__enter", fallback: "Enter a new passcode") }
    static var passwordHint: String { L10n.text("settings__screen_lock__password_hint", fallback: "Enter at least 4 characters") }
    static var duplicate: String { L10n.text("settings__screen_lock__duplicate", fallback: "Choose two different codes.") }
    static var locked: String { L10n.text("settings__screen_lock__locked", fallback: "Turn off the data clearing code before changing the format.") }
    static var initial: String { L10n.text("settings__screen_lock__initial", fallback: "Five failed attempts will erase all local data.") }
    static var limit: String { L10n.text("settings__screen_lock__limit", fallback: "Reaching the attempt limit erases all local data.") }
    static var warning: String { L10n.text("settings__screen_lock__warning", fallback: "Entering this code on the lock screen immediately and permanently erases all local data and encryption keys for every account on this device. Server accounts are kept.") }
    static var remove: String { L10n.text("settings__screen_lock__remove", fallback: "This also disables biometrics and the data clearing code. Your data will be kept.") }
}
