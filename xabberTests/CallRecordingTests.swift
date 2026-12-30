import XCTest
import UserNotifications
import MediaPlayer
import XMPPFramework
import Alamofire
@testable import xabber

final class CallRecordingTests: XCTestCase {
    func testLogoutDiscardsOnlyThisOwnersOutboxBeforeReturningAndCanRepeat() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let owner = "one-\(UUID())@example.test"
        try CallRecordingOutbox.discardForLogout(owner: owner, in: root)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let first = try pendingRecording(owner: owner, in: root)
        let partial = try pendingRecording(owner: owner, in: root)
        let retained = try pendingRecording(owner: "other-" + owner, in: root)
        try files.removeItem(at: partial)
        let expected = try files.contentsOfDirectory(atPath: root.path)
            .filter { $0.hasPrefix(retained.lastPathComponent) }.sorted()
        let unknown = root.appendingPathComponent("unknown.ogg.json")
        try Data("malformed".utf8).write(to: unknown)

        try CallRecordingOutbox.discardForLogout(owner: owner, in: root)

        XCTAssertEqual(try Data(contentsOf: unknown), Data("malformed".utf8))
        try files.removeItem(at: unknown)
        XCTAssertFalse(files.fileExists(atPath: first.path))
        XCTAssertEqual(expected.count, 4)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path).sorted(), expected)
        try CallRecordingOutbox.discardForLogout(owner: owner, in: root)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path).sorted(), expected)
    }

    func testLogoutPreservesOwnershipManifestUntilAllOutboxFilesAreRemoved() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let owner = "one-\(UUID())@example.test"
        let audio = try pendingRecording(owner: owner, in: root)
        let manifest = audio.appendingPathExtension("json")
        let marker = audio.appendingPathExtension("attempt")

        XCTAssertThrowsError(try CallRecordingOutbox.discardForLogout(owner: owner, in: root, remove: { file in
            if file.lastPathComponent == marker.lastPathComponent { throw CocoaError(.fileWriteNoPermission) }
            try files.removeItem(at: file)
        })) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteNoPermission) }
        XCTAssertTrue(files.fileExists(atPath: manifest.path))
        XCTAssertFalse(files.fileExists(atPath: audio.path))
        let late = CallRecordingUpload(owner: owner, gallery: "gallery", sid: "late", peer: "peer", outgoing: false)
        XCTAssertFalse(try CallRecordingOutbox.stage(late, from: manifest, session: CallRecordingOutbox.session(for: owner),
                                                     in: root.appendingPathComponent("late")))

        try CallRecordingOutbox.discardForLogout(owner: owner, in: root)
        XCTAssertTrue(try files.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testLogoutPropagatesUnreadableOutboxWithoutDeletingUnattributedAudio() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let owner = "one-\(UUID())@example.test"
        let audio = try pendingRecording(owner: owner, in: root)
        let manifest = audio.appendingPathExtension("json")
        try files.removeItem(at: manifest)
        try files.createDirectory(at: manifest, withIntermediateDirectories: false)

        XCTAssertThrowsError(try CallRecordingOutbox.discardForLogout(owner: owner, in: root))
        XCTAssertTrue(files.fileExists(atPath: audio.path))
        try files.removeItem(at: manifest)
        try CallRecordingOutbox.discardForLogout(owner: owner, in: root)
    }

    func testRecordingFinishingAfterLogoutCannotQueueInNewSession() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source.ogg")
        try Data([1]).write(to: source)
        let outbox = root.appendingPathComponent("outbox")
        let job = CallRecordingUpload(owner: "one-\(UUID())@example.test", gallery: "gallery",
                                      sid: "same", peer: "peer", outgoing: false)
        let oldSession = CallRecordingOutbox.session(for: job.owner)
        try CallRecordingOutbox.discardForLogout(owner: job.owner, in: outbox)
        let newSession = CallRecordingOutbox.session(for: job.owner)

        XCTAssertFalse(try CallRecordingOutbox.stage(job, from: source, session: oldSession, in: outbox))
        XCTAssertFalse(files.fileExists(atPath: outbox.path))
        XCTAssertTrue(try CallRecordingOutbox.stage(job, from: source, session: newSession, in: outbox))
        try CallRecordingOutbox.discardForLogout(owner: job.owner, in: outbox)
        XCTAssertTrue(files.fileExists(atPath: source.path))
    }

    private func pendingRecording(owner: String, in directory: URL) throws -> URL {
        let audio = directory.appendingPathComponent(UUID().uuidString + ".ogg")
        let job = CallRecordingUpload(owner: owner, gallery: "gallery", sid: "same", peer: "peer", outgoing: true)
        try Data([1]).write(to: audio)
        try JSONEncoder().encode(job).write(to: audio.appendingPathExtension("json"))
        let attempt = RecordingUploadAttempt(audio: audio)
        _ = attempt.finish(saved: false)
        _ = try attempt.beforeSend()
        return audio
    }

    @MainActor
    func testGalleryStatusesReplaceOnePrivateNotificationWithPhoneThumbnail() throws {
        let job = CallRecordingUpload(owner: "me@example.org", gallery: "private-gallery",
                                      sid: "private-sid", peer: "peer@example.org", outgoing: false, started: 123)
        let requests = try [RecordingUploadNotification.failed, .retrying, .saved].map {
            try XCTUnwrap($0.request(for: job))
        }
        defer {
            for request in requests {
                for attachment in request.content.attachments { try? FileManager.default.removeItem(at: attachment.url) }
            }
        }
        XCTAssertEqual(Set(requests.map(\.identifier)).count, 1)
        XCTAssertEqual(Set(requests.map { $0.content.body }).count, 3)
        for request in requests {
            XCTAssertNil(request.trigger)
            XCTAssertTrue(request.content.userInfo.isEmpty)
            XCTAssertNil(request.content.badge)
            XCTAssertFalse(request.content.title.isEmpty)
            XCTAssertEqual(request.content.attachments.count, 1)
            XCTAssertEqual(RecordingUploadNotification.presentation(for: request), [.banner, .list])
            for value in [job.peer, job.owner, job.gallery, job.sid] {
                XCTAssertFalse((request.identifier + request.content.title + request.content.body).contains(value))
            }
        }
        var other = job
        other.started += 1
        XCTAssertNotEqual(other.notificationID, job.notificationID)
        let local = CallRecordingUpload(owner: "me", gallery: "", sid: "a", peer: "b", outgoing: true)
        XCTAssertNil(RecordingUploadNotification.saved.request(for: local))
        let unrelated = UNNotificationRequest(identifier: job.notificationID, content: UNMutableNotificationContent(), trigger: nil)
        XCTAssertNil(RecordingUploadNotification.presentation(for: unrelated))
    }

    func testRetryIsReportedOnlyWhenSendingAgainAndFailedAttemptsSurviveRestart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = root.appendingPathComponent("audio.ogg")
        let attempt = RecordingUploadAttempt(audio: audio)
        XCTAssertFalse(attempt.needsReconciliation)
        XCTAssertEqual(attempt.finish(saved: false), .failed)
        let resumed = RecordingUploadAttempt(audio: audio)
        XCTAssertFalse(resumed.needsReconciliation)
        XCTAssertEqual(try resumed.beforeSend(), .retrying)
        XCTAssertTrue(resumed.needsReconciliation)
        XCTAssertEqual(resumed.finish(saved: true), .saved)
        XCTAssertFalse(resumed.needsReconciliation)
        XCTAssertNil(try RecordingUploadAttempt(audio: audio).beforeSend())
        XCTAssertEqual(try RecordingUploadAttempt(audio: audio).beforeSend(), .retrying)
        resumed.discard()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @MainActor
    func testAudioDockKeepsCallControlsAndRecordingUntilRestoreOrEnd() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        func settle(_ condition: () -> Bool) async throws {
            for _ in 0..<100 {
                if condition() { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTFail("Call presentation did not settle")
        }
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        let screen = CallScreenViewController()
        screen.owner = "me@example.org"
        screen.jid = "peer@example.org"
        screen.modalPresentationStyle = .fullScreen
        await withCheckedContinuation { continuation in
            host.present(screen, animated: false) { continuation.resume() }
        }
        XCTAssertTrue(screen.minimizeButton.isHidden)
        screen.didChangeState(to: .connected)
        XCTAssertFalse(screen.minimizeButton.isHidden)
        screen.minimizeButton.sendActions(for: .touchUpInside)
        try await settle { screen.audioDock?.superview != nil }
        XCTAssertNil(host.presentedViewController)
        let dock = try XCTUnwrap(screen.audioDock)
        XCTAssertTrue(dock.isDescendant(of: host.view))
        XCTAssertTrue(host.view.bounds.contains(dock.frame))
        dock.move(by: CGPoint(x: -999, y: 999))
        XCTAssertTrue(host.view.bounds.contains(dock.frame))
        let frame = dock.frame
        screen.renderRecording(connected: true, elapsed: 10)
        XCTAssertFalse(dock.dot.isHidden)
        screen.renderRecording(connected: true, elapsed: nil)
        XCTAssertTrue(dock.dot.isHidden)
        XCTAssertEqual(dock.frame, frame)
        dock.mic.sendActions(for: .touchUpInside)
        XCTAssertFalse(screen.micEnabled.value)
        dock.restore.sendActions(for: .touchUpInside)
        try await settle { screen.view.window != nil && !screen.isBeingPresented }
        XCTAssertTrue(host.presentedViewController === screen)
        XCTAssertNil(dock.superview)
        XCTAssertFalse(screen.micEnabled.value)
        screen.minimizeButton.sendActions(for: .touchUpInside)
        try await settle { screen.audioDock?.superview != nil }
        let second = try XCTUnwrap(screen.audioDock)
        screen.didChangeState(to: .ended)
        XCTAssertNil(second.superview)
        XCTAssertNil(screen.audioDock)
        XCTAssertNil(host.presentedViewController)
    }

    @MainActor
    func testCollapsedRecordingDotFollowsRecordingWithoutMovingStatusOrButtons() throws {
        let screen = CallScreenViewController()
        screen.owner = "me@example.org"
        screen.jid = "peer@example.org"
        screen.loadViewIfNeeded()
        screen.view.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
        screen.viewWillAppear(false)
        defer { screen.viewDidDisappear(false) }
        screen.statusLabel.text = "02:37"
        screen.renderRecording(connected: true, elapsed: 16)
        let dot = screen.collapsedRecordingDot
        XCTAssertTrue(dot.isHidden)
        screen.isCollapsed = true
        XCTAssertFalse(dot.isHidden)
        XCTAssertTrue(screen.recordingIndicator.isHidden)
        XCTAssertFalse(try XCTUnwrap(dot.accessibilityLabel).isEmpty)
        func positions() -> [CGRect] {
            screen.view.layoutIfNeeded()
            return [screen.usernameLabel, screen.statusLabel, screen.recordingButton, screen.endCallButton]
                .map { $0.convert($0.bounds, to: screen.view) }
        }
        let frames = positions()
        let dotFrame = dot.convert(dot.bounds, to: screen.view)
        XCTAssertGreaterThan(dotFrame.width, 0)
        XCTAssertTrue(screen.view.bounds.contains(dotFrame))
        XCTAssertFalse(dotFrame.intersects(frames[1]))
        XCTAssertEqual(dotFrame.midY, frames[1].midY, accuracy: 1)
        screen.renderRecording(connected: true, elapsed: nil)
        XCTAssertTrue(dot.isHidden)
        XCTAssertTrue(dot.layer.animationKeys()?.isEmpty ?? true)
        XCTAssertEqual(positions(), frames)
        screen.renderRecording(connected: true, elapsed: 42)
        XCTAssertFalse(dot.isHidden)
        XCTAssertEqual(positions(), frames)
        screen.isCollapsed = false
        XCTAssertTrue(dot.isHidden)
        XCTAssertFalse(screen.recordingIndicator.isHidden)
        XCTAssertTrue(try XCTUnwrap(screen.recordingIndicator.text).contains("00:42"))
    }

    @MainActor
    func testCallScreenRecordingControlAndTimer() throws {
        let screen = CallScreenViewController()
        screen.owner = "me@example.org"
        screen.jid = "peer@example.org"
        screen.loadViewIfNeeded()
        screen.view.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
        screen.viewWillAppear(false)
        defer { screen.viewDidDisappear(false) }
        XCTAssertEqual(screen.vendorLabel.currentTitle, CommonConfigManager.shared.config.app_name.uppercased())
        XCTAssertTrue(screen.recordingControls.isHidden)
        XCTAssertTrue(screen.recordingIndicator.isHidden)

        screen.renderRecording(connected: true, elapsed: nil)
        screen.view.layoutIfNeeded()
        XCTAssertTrue(screen.centralStack.arrangedSubviews.first === screen.avatarView)
        XCTAssertLessThanOrEqual(screen.avatarView.frame.maxY, screen.statusStack.frame.minY)
        XCTAssertTrue(screen.buttonsStack.arrangedSubviews.last === screen.recordingControls)
        XCTAssertFalse(screen.recordingControls.isHidden)
        XCTAssertTrue(screen.recordingControls.arrangedSubviews.first === screen.recordingButton)
        XCTAssertEqual(screen.bottomStack.axis, .vertical)
        XCTAssertFalse(screen.recordingButton.isSelected)
        XCTAssertEqual(screen.recordingButton.accessibilityIdentifier, "call.recording.toggle")
        let frame = screen.recordingButton.convert(screen.recordingButton.bounds, to: screen.view)
        XCTAssertGreaterThanOrEqual(frame.width, 44)
        XCTAssertLessThanOrEqual(frame.maxX, 320)
        XCTAssertFalse(frame.intersects(screen.endCallButton.convert(screen.endCallButton.bounds, to: screen.view)))

        func positions() -> [CGRect] {
            screen.view.layoutIfNeeded()
            let controls: [UIView] = [screen.avatarView, screen.usernameLabel, screen.statusLabel,
                                      screen.recordingButton, screen.endCallButton, screen.buttonsStack]
            return controls.map { $0.convert($0.bounds, to: screen.view) }
        }
        let idle = positions()
        screen.renderRecording(connected: true, elapsed: 16)
        XCTAssertEqual(positions(), idle)
        screen.renderRecording(connected: true, elapsed: nil)
        XCTAssertEqual(positions(), idle)
        screen.renderRecording(connected: true, elapsed: 16)
        XCTAssertTrue(screen.recordingButton.isSelected)
        XCTAssertFalse(screen.recordingIndicator.isHidden)
        XCTAssertTrue(try XCTUnwrap(screen.recordingIndicator.text).contains("00:16"))
        screen.view.frame = CGRect(x: 0, y: 0, width: 568, height: 320)
        screen.view.setNeedsLayout()
        screen.view.layoutIfNeeded()
        XCTAssertEqual(screen.bottomStack.axis, .horizontal)
        XCTAssertFalse(screen.recordingIndicator.isHidden)
        XCTAssertLessThanOrEqual(screen.endCallButton.convert(screen.endCallButton.bounds, to: screen.view).maxX, 568)
        let landscape = positions()
        screen.renderRecording(connected: true, elapsed: 3661)
        XCTAssertTrue(try XCTUnwrap(screen.recordingIndicator.text).contains("01:01:01"))
        screen.renderRecording(connected: true, elapsed: nil)
        XCTAssertEqual(positions(), landscape)
        XCTAssertTrue(screen.recordingIndicator.isHidden)
        XCTAssertFalse(screen.recordingButton.isSelected)
        screen.renderRecording(connected: false, elapsed: nil)
        XCTAssertTrue(screen.recordingControls.isHidden)
    }

    private let owner = "me@example.org"
    private let node = "notify.example.org"
    private let gallery = URL(string: "https://gallery.example.org/")!
    private let payload = "<call-recording xmlns='xabber:call:recording:0' sid='web_1' url='https://gallery.example.org/a.ogg' file-id='19' duration='12.5' meters=''/>"

    private func parse(_ xml: String, tracked: Bool = false) throws -> RecordingSignal? {
        RecordingSignal.parse(try XMPPMessage(xmlString: xml), owner: owner, node: node,
                              gallery: gallery, tracked: tracked)
    }

    func testGalleryReconciliationDecodesWebMetadataObjectAndString() throws {
        let fields: [String: Any] = ["type": "call-recording", "callSid": "abc", "duration": 8.5,
                                    "meters": Array(repeating: "0.35", count: 64).joined(separator: " "),
                                    "ts": 1700000000000]
        let text = String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        for metadata in [fields as Any, text as Any] {
            let item: NSDictionary = ["metadata": metadata, "file": "https://gallery.example.org/f", "id": 55]
            let signal = try XCTUnwrap(RecordingSignal.galleryItem(item, gallery: gallery))
            XCTAssertEqual(signal.sid, "abc")
            XCTAssertEqual(signal.started, 1700000000000)
            XCTAssertEqual(signal.levels?.count, 64)
            XCTAssertEqual(signal.fileID, "55")
        }
        XCTAssertNil(RecordingSignal.galleryItem(["metadata": ["type": "voice", "callSid": "abc"],
                                                  "file": "https://gallery.example.org/f"], gallery: gallery))
    }

    func testOnlySelfOriginatedForwardedNotificationIsAccepted() throws {
        let message = "<message from='\(node)' to='\(owner)'><notification xmlns='urn:xabber:xen:0'><forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client' from='\(owner)/web' to='\(node)'>\(payload)</message></forwarded></notification></message>"
        XCTAssertEqual(try parse(message)?.sid, "web_1")
        XCTAssertNil(try parse(message.replacingOccurrences(of: "\(owner)/web", with: "attacker@example.org/web")))
    }

    func testRecordingWebDirectAndBothCarbonDirections() throws {
        let leaf = "<message xmlns='jabber:client' from='\(owner)/web' to='\(owner)'>\(payload)<no-store xmlns='urn:xmpp:hints'/></message>"
        let signal = try XCTUnwrap(parse(leaf))
        XCTAssertEqual(signal.duration, 12.5)
        for tag in ["sent", "received"] {
            let outer = "<message from='\(owner)' to='\(owner)/ios'><\(tag) xmlns='urn:xmpp:carbons:2'><forwarded xmlns='urn:xmpp:forward:0'>\(leaf)</forwarded></\(tag)></message>"
            XCTAssertEqual(try parse(outer), signal)
            XCTAssertNil(try parse(outer.replacingOccurrences(of: "from='\(owner)'", with: "from='bad@example.org'")))
        }
        let messages = signal.messages(owner: owner, node: node)
        XCTAssertEqual(messages.count, 2)
        let hint = try XCTUnwrap(messages.first { $0.to?.bare == owner })
        XCTAssertNotNil(hint.element(forName: "no-store", xmlns: "urn:xmpp:hints"))
        XCTAssertNil(hint.body)
        let publication = try XCTUnwrap(messages.first { $0.to?.bare == node })
        XCTAssertEqual(publication.type, "chat")
        XCTAssertEqual(publication.element(forName: "call-recording", xmlns: "xabber:call:recording:0")?.attributeStringValue(forName: "file-id"), "19")
        XCTAssertNil(publication.element(forName: "no-store"))
    }

    func testRecordingNotificationRequiresTrustedArchiveAndOrigin() throws {
        let leaf = "<message xmlns='jabber:client' from='\(node)' to='\(owner)'><notification xmlns='urn:xabber:xen:0'>\(payload)</notification></message>"
        let archive = "<message from='\(node)' to='\(owner)/ios'><result xmlns='urn:xmpp:mam:2' id='a' queryid='q'><forwarded xmlns='urn:xmpp:forward:0'>\(leaf)</forwarded></result></message>"
        XCTAssertEqual(try parse(leaf)?.sid, "web_1")
        XCTAssertNil(try parse(archive))
        let wrapped = leaf.replacingOccurrences(of: "</message>", with: "<body>Notification</body></message>")
        XCTAssertEqual(try parse(wrapped)?.sid, "web_1")
        let foreign = "<addresses xmlns='http://jabber.org/protocol/address'><address type='ofrom' jid='evil@example.org'/></addresses>"
        XCTAssertNil(try parse(wrapped.replacingOccurrences(of: "</message>", with: foreign + "</message>")))
        XCTAssertEqual(try parse(archive, tracked: true)?.sid, "web_1")
        XCTAssertNil(try parse(leaf.replacingOccurrences(of: node, with: "other.example.org")))
        XCTAssertNil(try parse(leaf.replacingOccurrences(of: owner, with: "other@example.org")))
        XCTAssertNil(try parse(leaf.replacingOccurrences(of: "12.5", with: "nan")))
        XCTAssertNil(try parse(leaf.replacingOccurrences(of: "gallery.example.org", with: "untrusted.org")))
        XCTAssertNil(try parse(leaf.replacingOccurrences(of: "recording:0", with: "recording:9")))
        XCTAssertNil(try parse("<message from='\(owner)' to='\(owner)'><forwarded xmlns='urn:xmpp:forward:0'>\(leaf)</forwarded></message>"))
    }

    func testRecordingSignalWithoutPeerResolvesOnlyMatchingHistory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let signal = try XCTUnwrap(parse("<message from='\(owner)/web' to='\(owner)'>\(payload)</message>"))
        let index = CallRecordingIndex(directory: directory)
        index.receive(signal, owner: owner, gallery: "g")
        index.receive(signal, owner: owner, gallery: "g")
        let restored = CallRecordingIndex(directory: directory)
        let primary = MessageStorageItem.messageIdForVoIPCall(owner: owner, jid: "peer@example.org", callId: signal.sid)
        let link = try XCTUnwrap(restored.link(owner: owner, primary: primary, peer: "peer@example.org"))
        XCTAssertEqual(link.primary, primary)
        XCTAssertEqual(link.remote, signal.url)
        var newer = RecordingSignal(sid: signal.sid, url: gallery.appendingPathComponent("new.ogg"),
                                    fileID: "20", duration: 5, levels: nil)
        newer.started = 1700000000000
        restored.receive(newer, owner: owner, gallery: "g")
        restored.receive(signal, owner: owner, gallery: "g")
        XCTAssertEqual(restored.link(owner: owner, primary: primary, peer: "peer@example.org")?.remote, newer.url)
        XCTAssertNil(restored.link(owner: owner, primary: primary + "x", peer: "peer@example.org"))
        XCTAssertNil(restored.link(owner: "other@example.org", primary: primary, peer: "peer@example.org"))
    }

    func testRecordingLinksSurviveRestartAndSelectLatestAttemptPerAccount() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let index = CallRecordingIndex(directory: directory)
        var job = CallRecordingUpload(owner: "a", gallery: "g", sid: "same", peer: "b/device",
                                      outgoing: true, started: 100, duration: 12)
        let primary = MessageStorageItem.messageIdForVoIPCall(owner: "a", jid: "b", callId: "same")
        XCTAssertNil(index.link(owner: "a", primary: primary))
        index.store(job, filename: "first.ogg")
        job.started = 200
        index.store(job, remote: URL(string: "https://gallery.test/latest"))
        index.store(job, filename: "second.ogg")
        job.started = 100
        index.store(job, remote: URL(string: "https://gallery.test/old"))
        let restored = CallRecordingIndex(directory: directory)
        let link = try XCTUnwrap(restored.link(owner: "a", primary: primary))
        XCTAssertEqual(link.filename, "second.ogg")
        XCTAssertEqual(link.remote?.lastPathComponent, "latest")
        XCTAssertEqual(link.descriptor.referencePrimary, "recording:" + primary + ":200")
        XCTAssertEqual(link.descriptor.containerMessagePrimary, primary)
        XCTAssertEqual(link.descriptor.duration, 12)
        XCTAssertNil(restored.link(owner: "c", primary: primary))
        restored.remove(owner: "a")
        XCTAssertNil(CallRecordingIndex(directory: directory).link(owner: "a", primary: primary))
    }

    func testLocalOnlyRecordingPlaysPausesSeeksAndStopsForIncomingCall() throws {
        let job = CallRecordingUpload(owner: UUID().uuidString, gallery: "", sid: "local",
                                      peer: "b/device", outgoing: false)
        defer { CallRecordingIndex.shared.remove(owner: job.owner) }
        let writer = try CallRecordingWriter(upload: job)
        let saved = expectation(description: "Local recording linked")
        var url: URL?
        writer.enqueue(Array(repeating: 0, count: 48000), local: true)
        writer.finish {
            url = $0
            saved.fulfill()
        }
        wait(for: [saved], timeout: 5)
        let source = try XCTUnwrap(url)
        defer { try? FileManager.default.removeItem(at: source) }
        let key = MessageStorageItem.messageIdForVoIPCall(owner: job.owner, jid: "b", callId: job.sid)
        let descriptor = try XCTUnwrap(CallRecordingIndex.shared.link(owner: job.owner, primary: key)).descriptor
        XCTAssertNil(descriptor.remoteURL)
        XCTAssertEqual(descriptor.pcm.count, 64)
        XCTAssertEqual(descriptor.recordingFile, source)
        let player = AudioManagerVoiceMessagePlayer()
        let coordinator = VoiceMessagePlaybackCoordinator(downloader: URLSessionVoiceMessageDownloader(), player: player, publishRecordings: true)
        defer { coordinator.stopPlayback() }
        let started = expectation(description: "Decoded and started from one tap")
        let observer = coordinator.addObserver { change in
            if case .playing = change.state { started.fulfill() }
            if case .failed(let reason) = change.state { XCTFail(reason) }
        }
        let link = try XCTUnwrap(CallRecordingIndex.shared.link(owner: job.owner, primary: key))
        let rows = (0..<2).map { _ in CallRecordingPlayerView(compact: true, coordinator: coordinator) }
        let buttons = try rows.map { row -> UIButton in
            row.bind(link)
            return try XCTUnwrap(row.subviews.first { $0.accessibilityIdentifier == "callRecording.play" } as? UIButton)
        }
        buttons[0].sendActions(for: .touchUpInside)
        wait(for: [started], timeout: 5)
        coordinator.removeObserver(observer)
        XCTAssertGreaterThan(player.duration, 0)
        let system = MPNowPlayingInfoCenter.default()
        XCTAssertEqual(system.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1)
        XCTAssertEqual(system.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, coordinator.currentPlaybackSnapshot?.title)
        XCTAssertEqual(buttons[1].accessibilityLabel, "Pause recording")
        buttons[1].sendActions(for: .touchUpInside)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(system.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
        XCTAssertEqual(buttons[0].accessibilityLabel, "Resume recording")
        let position = coordinator.seek(referencePrimary: descriptor.referencePrimary, percentage: 0.5)
        XCTAssertEqual(position, player.duration / 2, accuracy: 0.01)
        buttons[0].sendActions(for: .touchUpInside)
        XCTAssertTrue(coordinator.hasActivePlayback)
        coordinator.interruptRecordingPlayback()
        XCTAssertFalse(coordinator.hasActivePlayback)
        XCTAssertNil(system.nowPlayingInfo)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testRecordingPlayerClearsBindingWhenReused() {
        let player = CallRecordingPlayerView()
        let job = CallRecordingUpload(owner: "a", gallery: "", sid: "sid", peer: "b",
                                      outgoing: false, started: 1, duration: 65)
        player.bind(CallRecordingLink(job: job, filename: "test.ogg", remote: nil))
        XCTAssertFalse(player.isHidden)
        XCTAssertEqual(player.time.text, "01:05")
        player.bind(nil)
        XCTAssertTrue(player.isHidden)
        XCTAssertNil(player.time.text)
    }

    func testWaveformNormalizesAudioAndSerializesWebMeters() throws {
        var meter = CallRecordingMeter()
        meter.append(Array(repeating: Int16.min, count: 12000)[...])
        meter.append(Array(repeating: Int16(0), count: 12000)[...])
        var job = CallRecordingUpload(owner: "a", gallery: "g", sid: "1", peer: "b", outgoing: false)
        job.levels = meter.levels
        XCTAssertEqual(job.levels?.count, 64)
        XCTAssertEqual(job.levels?.first, 1)
        XCTAssertEqual(job.levels?.last, 0)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: job.metadata) as? [String: Any])
        let values = try XCTUnwrap(json["meters"] as? String).split(separator: " ")
        XCTAssertEqual(values.count, 64)
        XCTAssertEqual(values.first, "1.00")
        XCTAssertEqual(values.last, "0.00")
    }

    func testGalleryMetadataUsesWebTypesAndPinsAccount() throws {
        let job = CallRecordingUpload(owner: "a", gallery: "one", sid: "123", peer: "b/resource",
                                      outgoing: true, started: 123000)
        XCTAssertTrue(job.matches(owner: "a", gallery: "one", encrypted: false))
        XCTAssertFalse(job.matches(owner: "b", gallery: "one", encrypted: false))
        XCTAssertFalse(job.matches(owner: "a", gallery: "two", encrypted: false))
        XCTAssertFalse(job.matches(owner: "a", gallery: "one", encrypted: true))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: job.metadata) as? [String: Any])
        XCTAssertEqual(json["type"] as? String, "call-recording")
        XCTAssertEqual(json["callSid"] as? String, "123")
        XCTAssertEqual(json["peer"] as? String, "b")
        XCTAssertEqual(json["direction"] as? String, "outgoing")
        XCTAssertEqual(json["ts"] as? Int, 123000)
        XCTAssertEqual(json["v"] as? Int, 1)
        XCTAssertNotNil(json["duration"] as? Double)
        XCTAssertNil(json["owner"])
    }

    func testRetryMatchesOnlySameAttemptInBothMetadataFormats() throws {
        let job = CallRecordingUpload(owner: "a", gallery: "one", sid: "123", peer: "b",
                                      outgoing: false, started: 123000)
        let metadata = try job.metadata
        XCTAssertTrue(job.identifies(["metadata": try JSONSerialization.jsonObject(with: metadata)]))
        XCTAssertTrue(job.identifies(["metadata": String(decoding: metadata, as: UTF8.self)]))
        XCTAssertFalse(job.identifies(["metadata": ["type": "call-recording", "callSid": "123", "ts": 124000]]))
        XCTAssertFalse(job.identifies(["metadata": "bad json"]))
    }

    func testMultipartIncludesOggAndOmitsContextOnlyForFallback() throws {
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: audio) }
        try Data("OggS".utf8).write(to: audio)
        for fallback in [false, true] {
            let form = MultipartFormData()
            AlamofireCloudStorageQuotaAPIClient.appendRecording(to: form, audio: audio, size: 4,
                filename: "call.ogg", metadata: Data("{}".utf8), asFile: fallback)
            let body = String(decoding: try form.encode(), as: UTF8.self)
            XCTAssertTrue(body.contains("Content-Type: audio/ogg"))
            XCTAssertTrue(body.contains("name=\"media_type\"\r\n\r\naudio/ogg"))
            XCTAssertTrue(body.contains("name=\"size\"\r\n\r\n4"))
            XCTAssertTrue(body.contains("name=\"metadata\"\r\n\r\n{}"))
            XCTAssertEqual(body.contains("name=\"context\""), !fallback)
            if !fallback { XCTAssertTrue(body.contains("\r\n\r\ncall\r\n")) }
            XCTAssertFalse(body.contains("+voice"))
        }
    }

    func testGalleryResponseRequiresFileAndLimitsFallback() {
        for code in [400, 422] {
            XCTAssertTrue(CallRecordingUpload.retryAsFile(.failure(statusCode: code, error: nil)))
        }
        for code in [401, 403, 409, 413, 429, 500] {
            XCTAssertFalse(CallRecordingUpload.retryAsFile(.failure(statusCode: code, error: nil)))
        }
        XCTAssertFalse(CallRecordingUpload.saved(.failure(statusCode: nil, error: URLError(.notConnectedToInternet))))
        XCTAssertFalse(CallRecordingUpload.saved(.response(statusCode: 200, value: [:])))
        XCTAssertTrue(CallRecordingUpload.saved(.response(statusCode: 201, value: ["file": "https://gallery.test/f"])))
    }

    func testHangupSavesOnceEvenAfterCaptureIsReleased() throws {
        let writer = try CallRecordingWriter()
        let finished = expectation(description: "Saved after hangup")
        var capture: CallRecordingCapture? = CallRecordingCapture(writer: writer)
        writer.callbacks.enter()
        capture?.stop { url in
            defer { finished.fulfill() }
            guard let url else { return XCTFail("Missing recording") }
            defer { try? FileManager.default.removeItem(at: url) }
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            XCTAssertEqual(url.deletingLastPathComponent().path,
                           documents.appendingPathComponent("Call Recordings").path)
            XCTAssertEqual(url.pathExtension, "ogg")
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: writer.url.path))
        }
        XCTAssertFalse(try XCTUnwrap(capture).active)
        capture?.stop { _ in XCTFail("Duplicate finalization") }
        capture = nil
        writer.enqueue([100, 200], local: true)
        writer.callbacks.leave()
        wait(for: [finished], timeout: 5)
    }

    func testStopBeforeFirstCallbackDiscardsEmptyFile() throws {
        let writer = try CallRecordingWriter()
        let finished = expectation(description: "Empty recording discarded")
        writer.finish { url in
            XCTAssertNil(url)
            XCTAssertFalse(FileManager.default.fileExists(atPath: writer.url.path))
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
    }

    func testShortRecordingContainsOpusAndCanBeDecoded() throws {
        let writer = try CallRecordingWriter()
        let finished = expectation(description: "Finalized Ogg")
        for _ in 0..<10 {
            writer.enqueue(Array(repeating: 500, count: 480), local: true)
            writer.enqueue(Array(repeating: -200, count: 480), local: false)
        }
        writer.finish { url in
            defer { finished.fulfill() }
            guard let url else { return XCTFail("Missing audio") }
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                let data = try Data(contentsOf: url)
                XCTAssertEqual(data.prefix(4), Data("OggS".utf8))
                XCTAssertNotNil(data.range(of: Data("OpusHead".utf8)))
                let decoded = try AudioMessageReceiver.shared.decode(url: url, temporary: true)
                defer { try? FileManager.default.removeItem(at: decoded) }
                XCTAssertGreaterThan(try Data(contentsOf: decoded).count, 0)
            } catch {
                XCTFail("Decode failed: \(error)")
            }
        }
        wait(for: [finished], timeout: 5)
    }

    func testMixesBothDirectionsAndClampsOverload() {
        let mixer = CallRecordingMixer()
        mixer.append([100, 0, 32000], local: true)
        mixer.append([0, -200, 3000], local: false)
        XCTAssertEqual(mixer.drain(), [100, -200, 32767])
    }

    func testLateRemoteAndFinalPartialBuffer() {
        let mixer = CallRecordingMixer()
        mixer.append([1, 2], local: true)
        XCTAssertTrue(mixer.drain().isEmpty)
        mixer.append([10], local: false)
        XCTAssertEqual(mixer.drain(), [11])
        XCTAssertEqual(mixer.drain(final: true), [2])
        XCTAssertTrue(mixer.drain(final: true).isEmpty)
    }

    func testMutedMicrophoneAndNotice() {
        let notice = CallRecordingNotice(samples: [100, 200, 300])
        XCTAssertEqual(notice.process(10, rate: 48000, muted: true), 0)
        XCTAssertEqual(notice.process(10, rate: 24000, muted: false), 110)
        XCTAssertEqual(notice.process(10, rate: 24000, muted: false), 310)
        XCTAssertEqual(notice.process(10, rate: 48000, muted: false), 10)
    }
}
