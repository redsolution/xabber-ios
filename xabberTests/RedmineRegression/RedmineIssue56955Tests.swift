import XCTest
import UIKit
import CoreVideo
import WebRTC
import XMPPFramework
@testable import xabber

@MainActor
final class RedmineIssue56955Tests: XCTestCase {
    // Regression coverage for https://redmine.redsolution.ru/issues/56955
    private var manager: VoIPManager!
    private var call: VoIPCall!

    override func setUp() {
        super.setUp()
        manager = VoIPManager()
        call = VoIPCall(owner: "owner@example.test", fullJid: "peer@example.test/phone",
                        callId: "call-56955", callUUID: UUID(), outgoing: false)
        manager.currentCall = call
        manager.registerSession(callId: call.callId, callUUID: call.callUUID, owner: call.owner,
                                jid: call.jid, outgoing: false, phase: .connected)
        call.delegate = manager
    }

    override func tearDown() {
        manager.callScreenDelegate = nil
        call.delegate = nil
        manager.currentCall = nil
        manager = nil
        call = nil
        super.tearDown()
    }

    func testRemoteVideoSignalShowsVideoWhenCallScreenAlreadyExists() throws {
        let screen = makeScreen()
        manager.callScreenDelegate = screen

        try deliverVideoState("enable")

        XCTAssertTrue(screen.remoteVideoEnabled.value)
        XCTAssertNotNil(screen.remoteRenderer)
    }

    func testRemoteVideoEnabledBeforeScreenAppearsIsRestoredOnForeground() throws {
        try deliverVideoState("enable")
        let screen = makeScreen()
        manager.callScreenDelegate = screen

        enterForeground()

        XCTAssertTrue(screen.remoteVideoEnabled.value,
                      "The active call must restore the remote video state received before its screen existed")
        XCTAssertNotNil(screen.remoteRenderer, "Restoring enabled video must create a remote video view")
    }

    func testRemoteVideoDisabledBeforeScreenAppearsRemainsDisabledOnForeground() throws {
        try deliverVideoState("enable")
        try deliverVideoState("disable")
        let screen = makeScreen()
        manager.callScreenDelegate = screen

        enterForeground()

        XCTAssertFalse(screen.remoteVideoEnabled.value)
        XCTAssertNil(screen.remoteRenderer)
    }

    func testStaleCallCannotEnableVideoOnCurrentCallScreen() {
        let screen = makeScreen()
        manager.callScreenDelegate = screen
        let stale = VoIPCall(owner: call.owner, fullJid: call.jid, callId: "old-call",
                             callUUID: UUID(), outgoing: false)

        manager.VoIPCallDidChangeVideoState(stale, to: .enabled, myself: false)
        pumpMainRunLoop()

        XCTAssertFalse(screen.remoteVideoEnabled.value)
        XCTAssertNil(screen.remoteRenderer)
    }

    func testRemoteVideoStateFromPreviousCallIsNotRestoredForNewCall() throws {
        try deliverVideoState("enable")
        let previous = call!
        let next = VoIPCall(owner: previous.owner, fullJid: previous.jid, callId: "next-call",
                            callUUID: UUID(), outgoing: false)
        manager.registerSession(callId: next.callId, callUUID: next.callUUID, owner: next.owner,
                                jid: next.jid, outgoing: false, phase: .connected)
        manager.currentCall = next
        call = next
        manager.VoIPCallDidChangeVideoState(previous, to: .enabled, myself: false)
        let screen = makeScreen()
        manager.callScreenDelegate = screen

        enterForeground()

        XCTAssertFalse(screen.remoteVideoEnabled.value)
        XCTAssertNil(screen.remoteRenderer)
        previous.delegate = nil
    }

    private func makeScreen() -> CallScreenViewController {
        let screen = CallScreenViewController()
        screen.owner = call.owner
        screen.jid = call.jid
        screen.loadViewIfNeeded()
        return screen
    }

    private func deliverVideoState(_ state: String) throws {
        let document = try DDXMLDocument(xmlString: """
        <iq type="set" from="peer@example.test/phone" to="owner@example.test/ios">
          <query xmlns="\(VoIPCall.namespace)"><video id="call-56955" state="\(state)"/></query>
        </iq>
        """, options: 0)
        let iq = XMPPIQ(from: try XCTUnwrap(document.rootElement()))
        XCTAssertTrue(call.onChangeVideoState(iq))
        pumpMainRunLoop()
    }

    private func enterForeground() {
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification,
                                        object: UIApplication.shared)
        pumpMainRunLoop()
    }

    private func pumpMainRunLoop() {
        let until = Date().addingTimeInterval(0.15)
        while Date() < until { _ = RunLoop.current.run(mode: .default, before: until) }
    }
}

private final class Redmine56955FrameObserver: NSObject, RTCVideoRenderer {
    private let lock = NSLock()
    private var frames = 0
    var frameCount: Int { lock.lock(); defer { lock.unlock() }; return frames }
    func setSize(_ size: CGSize) {}
    func renderFrame(_ frame: RTCVideoFrame?) {
        guard frame != nil else { return }
        lock.lock(); frames += 1; lock.unlock()
    }
}

@MainActor
final class RedmineIssue56955VideoTrackTests: XCTestCase {
    func testRendererRegisteredBeforeRemoteTrackReceivesFrames() throws {
        try exerciseRemoteVideo(rendererFirst: true)
    }

    func testRendererRegisteredAfterRemoteTrackReceivesFrames() throws {
        try exerciseRemoteVideo(rendererFirst: false)
    }

    private func exerciseRemoteVideo(rendererFirst: Bool) throws {
        let client = WebRTCClient()
        defer { client.disconnect() }
        let factory = RTCPeerConnectionFactory()
        let source = factory.videoSource()
        let capturer = RTCVideoCapturer(delegate: source)
        let track = factory.videoTrack(with: source, trackId: "remote-video")
        let stream = factory.mediaStream(withStreamId: "remote-stream")
        stream.addVideoTrack(track)
        let renderer = Redmine56955FrameObserver()

        if rendererFirst { client.renderRemoteVideo(to: renderer) }
        client.peerConnection(client.peerConnection, didAdd: stream)
        if !rendererFirst { client.renderRemoteVideo(to: renderer) }

        var pixelBuffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, 16, 16,
                                          kCVPixelFormatType_32BGRA, nil, &pixelBuffer), kCVReturnSuccess)
        let buffer = RTCCVPixelBuffer(pixelBuffer: try XCTUnwrap(pixelBuffer))
        func sendFrame() {
            let timestamp = Int64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
            let frame = RTCVideoFrame(buffer: buffer, rotation: ._0, timeStampNs: timestamp)
            source.capturer(capturer, didCapture: frame)
        }
        let deadline = Date().addingTimeInterval(2)
        while renderer.frameCount == 0 && Date() < deadline {
            sendFrame()
            pumpMainRunLoop(for: 0.05)
        }
        XCTAssertGreaterThan(renderer.frameCount, 0, "The connected remote renderer must receive actual video frames")

        client.stopRenderRemoteVideo(renderer)
        pumpMainRunLoop(for: 0.1)
        let countAfterRemoval = renderer.frameCount
        for _ in 0..<4 {
            sendFrame()
            pumpMainRunLoop(for: 0.05)
        }
        XCTAssertEqual(renderer.frameCount, countAfterRemoval, "Removed renderer must not receive more frames")
        withExtendedLifetime((factory, source, capturer, track, stream)) {}
    }

    private func pumpMainRunLoop(for interval: TimeInterval) {
        let deadline = Date().addingTimeInterval(interval)
        while Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: deadline)
        }
    }
}
