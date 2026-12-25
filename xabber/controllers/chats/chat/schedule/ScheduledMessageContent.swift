import Foundation
import XMPPFramework

/// Only a validated, current-level group caption can replace addressing.
/// A nil edit leaves an existing packet's decorations to the text mapper.
struct ScheduledMentionEdit {
    let payload: ComposerMessagePayload

    init?(caption: ChatAttachmentCaptionState, context: ChatAttachmentFlowContext) {
        guard context.conversationType == .group, let payload = caption.payload(for: context) else { return nil }
        self.payload = payload
    }
}

/// A projection of a scheduled packet onto the existing native message presentation.
struct ScheduledMessageContent {
    private typealias Coordinates = MessageBodyCoordinates
    private typealias Dialect = MessageReferenceDialect
    private typealias EditableText = MessageTextEdit
    struct Attachment {
        let id: Int
        let reference: MessageReferenceStorageItem
    }

    let body: String
    let references: [MessageReferenceStorageItem]
    let attachments: [Attachment]
    let mentionIntent: GroupMessageMentionIntent

    var previewBody: String { ChatSpoilers.preview(body, references: references) }

    private static let referencesNamespace = "https://xabber.com/protocol/references"
    private static let fileNamespace = "https://xabber.com/protocol/files"
    private static let voiceNamespace = "https://xabber.com/protocol/voice-messages"
    private static let fileEncryptionNamespace = "urn:xmpp:esfs:0"
    private static let fileEncryptedElementName = "encrypted"
    private static let bodyName = "body"
    private static let referenceType = "type"
    private static let mutableReference = "mutable"

    static func read(_ item: ScheduledMessageListItem) -> Self? {
        guard let contentXML = item.contentXML else { return nil }
        return read(messageXML: contentXML, owner: item.owner, conversation: item.conversation, sourceDate: item.deliverAt)
    }

    static func read(messageXML: String, owner: String, conversation: String, sourceDate: Date? = nil) -> Self? {
        guard let message = try? XMPPMessage(xmlString: messageXML), let source = Source(message) else { return nil }
        let projection = Projection(source)
        let references = parseReferences(source.message, primary: "", jid: conversation, owner: owner, sourceDate: sourceDate)
        var fileReferences = references.filter { files.contains($0.kind) }
        let attachments = projection.files.compactMap { file -> Attachment? in
            guard let index = fileReferences.firstIndex(where: { $0.kind_ == file.kind && $0.fileSharingURI == file.uri }) else {
                return nil
            }
            return Attachment(id: file.index, reference: fileReferences.remove(at: index))
        }
        for reference in references where [.markup, .mention, .quote].contains(reference.kind) {
            reference.begin = max(0, reference.begin - projection.leadingUTF16)
            reference.end = max(0, reference.end - projection.leadingUTF16)
        }
        return Self(body: projection.body, references: references, attachments: attachments,
                    mentionIntent: GroupMessageMentionsCodec.decode(from: source.message))
    }

    static func makeMessage(
        owner: String,
        conversation: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        body: String,
        references: [MessageReferenceStorageItem],
        additionalChildren: [DDXMLElement] = []
    ) -> XMPPMessage? {
        guard [.regular, .group, .saved, .omemo].contains(conversationType),
              XMPPJID(string: owner)?.bare == owner,
              XMPPJID(string: conversation)?.bare == conversation,
              references.allSatisfy({
                  files.contains($0.kind)
                      ? uploadedFile($0, in: conversationType)
                      : [.markup, .mention].contains($0.kind)
              }) else {
            return nil
        }
        let draft = MessageStorageItem()
        draft.owner = owner
        draft.opponent = conversation
        draft.conversationType = conversationType
        draft.legacyBody = body.nilIfBlank ?? ""
        for reference in references {
            draft.references.append(MessageReferenceStorageItem(value: reference))
        }
        draft.createLegacyBody()
        guard !draft.legacyBody.isEmpty else { return nil }
        let message = XMPPMessageScheduleManager(withOwner: owner).makePlaintextMessagePayload(
            to: conversation, body: draft.legacyBody, conversationType: conversationType,
            references: Array(draft.references), additionalChildren: additionalChildren
        )
        message.setXmlns(SCEReceivePolicy.client)
        guard (try? MessageManager.validatePreparedContentSize(message)) != nil else { return nil }
        if additionalChildren.contains(where: { getReferenceType($0) == "forward" }) {
            // Reparse the serialized carrier just as the live forwarding path
            // does, so inherited namespaces match those seen by the receiver.
            return try? ForwardStanzaCompatibility.message(xml: message.xmlString)
        }
        return message
    }

    static func attachmentXML(_ references: [MessageReferenceStorageItem]) -> [String]? {
        guard references.allSatisfy({ uploadedFile($0, in: $0.conversationType) }) else { return nil }
        let draft = MessageStorageItem()
        draft.references.append(objectsIn: references.map { MessageReferenceStorageItem(value: $0) })
        return draft.createReferences().map(\.xmlString)
    }

    /// An ordinary message may carry ESFS only inside a single regular media/voice file.
    static func permitsFileProtection(in message: XMPPMessage, owner: String,
                                      conversationType: ClientSynchronizationManager.ConversationType) -> Bool {
        guard let normalized = try? XMPPMessage(xmlString: message.xmlString) else { return false }
        for child in (normalized.children ?? []).compactMap({ $0 as? DDXMLElement }) {
            let count = protectionElementCount(in: child)
            guard count > 0 else { continue }
            guard conversationType == .regular, count == 1,
                  SCEReceivePolicy.matches(child, name: "reference", namespace: referencesNamespace),
                  let file = File(index: 0, reference: child), let metadata = file.protectedMetadata,
                  ChatEncryptedAttachmentDescriptor(metadata: metadata, url: URL(string: file.uri),
                      owner: owner, referenceIdentity: "scheduled").state == .encrypted else { return false }
        }
        return true
    }

    private static func protectionElementCount(in element: DDXMLElement) -> Int {
        let current = SCEReceivePolicy.matches(element, name: fileEncryptedElementName, namespace: fileEncryptionNamespace) ? 1 : 0
        return (element.children ?? []).compactMap { $0 as? DDXMLElement }
            .reduce(current) { $0 + protectionElementCount(in: $1) }
    }

    /// Convert only a detached packet used for native projection. The queued XML remains intact.
    static func normalizeWebRanges(_ message: XMPPMessage) -> XMPPMessage {
        Source(message)?.message ?? message
    }

    static func edited(
        _ message: XMPPMessage,
        body: String,
        retainedAttachmentIDs: [Int]?,
        addedAttachmentXML: [String],
        conversationType: ClientSynchronizationManager.ConversationType = .regular,
        mentions: ScheduledMentionEdit? = nil
    ) -> XMPPMessage? {
        guard let source = Source(message), !references(in: message).contains(where: isSticker) else { return nil }
        let projection = Projection(source)
        let originalFiles = projection.files
        let selected = retainedAttachmentIDs ?? originalFiles.map(\.index)
        guard Set(selected).count == selected.count else { return nil }

        var attachments: [File] = []
        for id in selected {
            guard let file = originalFiles.first(where: { $0.index == id }), file.permitted(in: conversationType) else { return nil }
            attachments.append(file)
        }
        for xml in addedAttachmentXML {
            guard let reference = try? DDXMLElement(xmlString: xml),
                  let file = File(index: -1, reference: reference), file.permitted(in: conversationType) else { return nil }
            attachments.append(file)
        }

        let newBody = body.nilIfBlank ?? ""
        let projectedText = EditableText(old: projection.body, new: newBody)
        let result = source.message
        let originalMentionTargets = markupMentionTargets(in: result)
        let groupNS = "https://xabber.com/protocol/groups"
        let priorMentions = SCEReceivePolicy.children(of: result, named: "mentions", xmlns: groupNS)
        var raw = ""
        var outputRanges: [(reference: DDXMLElement, range: Range<Int>)] = []
        let oldReferences = references(in: result)
        let admitted = admittedMessageContentReferenceIndices(in: result)
        let mediaIDs = Set(originalFiles.map(\.index))

        // Preserve existing forwarded packets and other admitted fallback-only references.
        for (index, reference) in oldReferences.enumerated() where admitted.contains(index) && !mediaIDs.contains(index) {
            guard let range = source.range(of: reference), removesText(reference) else { continue }
            appendFallback(source.coordinates.text(in: range), reference: reference, to: &raw, mapped: &outputRanges)
        }
        if !raw.isEmpty && !newBody.isEmpty && !raw.hasSuffix("\n") { raw.append("\n") }
        let displayStart = raw.unicodeScalars.count
        raw += newBody

        guard !raw.isEmpty || !attachments.isEmpty else { return nil }
        for (index, reference) in oldReferences.enumerated() {
            if mediaIDs.contains(index) || (mentions != nil && isGroupMemberDecoration(reference)) {
                reference.detach()
                continue
            }
            guard let range = source.range(of: reference), !removesText(reference) else { continue }
            let visibleRange = projection.visibleOffset(range.lowerBound)..<projection.visibleOffset(range.upperBound)
            let bindsLabel = getReferenceType(reference) == "mention" ||
                reference.element(forName: "link", xmlns: "https://xabber.com/protocol/markup") != nil
            guard let mapped = projectedText.map(visibleRange, exact: bindsLabel) else {
                reference.detach()
                continue
            }
            outputRanges.append((reference, (displayStart + mapped.lowerBound)..<(displayStart + mapped.upperBound)))
        }
        if let formatted = mentions?.payload {
            guard conversationType == .group, formatted.body == body else { return nil }
            priorMentions.forEach { $0.detach() }
            let caption = Coordinates(newBody)
            let draft = MessageStorageItem()
            draft.references.append(objectsIn: formatted.references)
            for reference in draft.createReferences() {
                guard let range = caption.range(of: reference, as: .native), !range.isEmpty else { return nil }
                outputRanges.append((reference, (displayStart + range.lowerBound)..<(displayStart + range.upperBound)))
                result.addChild(reference)
            }
            if formatted.groupMentionIntent != .absent {
                guard let container = GroupMessageMentionsCodec.encode(
                    formatted.groupMentionIntent, capabilityGranted: formatted.groupMentionAllCapabilityGranted,
                    senderRole: formatted.groupMentionSenderRole
                ) else { return nil }
                result.addChild(container)
            }
        } else if newBody != projection.body, GroupMessageMentionsCodec.decode(from: result) == .all {
            // Legacy string edits have no token identity. An altered caption
            // must not retain an invisible request to notify the whole room.
            priorMentions.forEach { $0.detach() }
        }
        for file in attachments {
            guard let copy = file.reference.copy() as? DDXMLElement else { return nil }
            let fallback = file.fallback(in: source.coordinates) ?? file.defaultFallback(in: conversationType)
            appendFallback(fallback, reference: copy, to: &raw, mapped: &outputRanges)
            result.addChild(copy)
        }

        let output = Coordinates(raw)
        for (reference, range) in outputRanges {
            setRange(output.wire(range, as: source.dialect), on: reference)
        }
        if let current = bodies(in: result).first {
            current.stringValue = raw
        } else {
            result.addBody(raw)
        }
        if mentions == nil { removeStaleGroupMentionTargets(originalMentionTargets, from: result) }
        guard (try? MessageManager.validatePreparedContentSize(result)) != nil else { return nil }
        return result
    }

    private static func markupMentionTargets(in message: XMPPMessage) -> Set<String> {
        guard case .members = GroupMessageMentionsCodec.decode(from: message) else { return [] }
        let references = parseReferences(message, primary: "", jid: message.to?.bare ?? "", owner: message.from?.bare ?? "")
        return Set(GroupMessageMentionsCodec.memberIDs(from: references))
    }

    private static func isGroupMemberDecoration(_ reference: DDXMLElement) -> Bool {
        guard getReferenceType(reference) == "mention" else { return false }
        let markup = "https://xabber.com/protocol/markup"
        let uri = reference.element(forName: "link", xmlns: markup)?.stringValue
            ?? reference.element(forName: "mention", xmlns: markup)?.stringValue
        guard let uri else { return false }
        return GroupMessageMentionsCodec.canonicalMentionMemberID(from: uri) != nil
    }

    private static func removeStaleGroupMentionTargets(_ original: Set<String>, from message: XMPPMessage) {
        guard !original.isEmpty else { return }
        let namespace = "https://xabber.com/protocol/groups"
        guard let mentions = SCEReceivePolicy.children(of: message, named: "mentions", xmlns: namespace).first else { return }
        let surviving = markupMentionTargets(in: normalizeWebRanges(message))
        let stale = original.subtracting(surviving)
        let users = SCEReceivePolicy.children(of: mentions, named: "user", xmlns: namespace)
        let removed = users.filter { $0.attributeStringValue(forName: "id").map(stale.contains) == true }
        if !removed.isEmpty && removed.count == users.count { mentions.detach() }
        else { removed.forEach { $0.detach() } }
    }

    private static let files: Set<MessageReferenceStorageItem.Kind> = [.media, .voice]

    private static func uploadedFile(_ reference: MessageReferenceStorageItem,
                                     in type: ClientSynchronizationManager.ConversationType) -> Bool {
        guard files.contains(reference.kind), reference.isUploaded,
              let uri = reference.fileSharingURI, isRemote(uri), let url = URL(string: uri) else { return false }
        let descriptor = ChatEncryptedAttachmentDescriptor(
            metadata: reference.metadata, url: url, owner: reference.owner,
            referenceIdentity: reference.primary.isEmpty ? "schedule-file" : reference.primary
        )
        switch descriptor.state {
        case .plaintext: return type != .omemo
        case .encrypted:
            return (type == .regular || type == .omemo) && reference.conversationType == type && reference.metadata?["hash"] != nil
        case .invalid: return false
        }
    }

    private static func isRemote(_ uri: String) -> Bool {
        guard let url = URLComponents(string: uri), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty else { return false }
        return true
    }

    private static func references(in message: DDXMLElement) -> [DDXMLElement] {
        SCEReceivePolicy.children(of: message, named: "reference", xmlns: referencesNamespace)
    }

    private static func bodies(in message: XMPPMessage) -> [DDXMLElement] {
        SCEReceivePolicy.children(of: message, named: bodyName, xmlns: SCEReceivePolicy.client)
    }

    private static func removesText(_ reference: DDXMLElement) -> Bool {
        let kind = getReferenceType(reference)
        if ["media", "voice", "forward", "geoloc", "contact"].contains(kind ?? "") { return true }
        return kind == nil && reference.attributeStringValue(forName: referenceType) == mutableReference
            && (reference.children ?? []).allSatisfy { !($0 is DDXMLElement) }
    }

    private static func isSticker(_ reference: DDXMLElement) -> Bool {
        !SCEReceivePolicy.children(
            of: reference, named: "sticker", xmlns: "https://xabber.com/protocol/stickers"
        ).isEmpty
    }

    private static func setRange(_ range: Range<Int>, on element: DDXMLElement) {
        element.removeAttribute(forName: "begin")
        element.removeAttribute(forName: "end")
        element.addAttribute(withName: "begin", integerValue: range.lowerBound)
        element.addAttribute(withName: "end", integerValue: range.upperBound)
    }

    private static func appendFallback(
        _ fallback: String,
        reference: DDXMLElement,
        to body: inout String,
        mapped: inout [(reference: DDXMLElement, range: Range<Int>)]
    ) {
        if !body.isEmpty && !body.hasSuffix("\n") { body.append("\n") }
        let begin = body.unicodeScalars.count
        body.append(fallback)
        mapped.append((reference, begin..<(begin + fallback.unicodeScalars.count)))
    }

    private struct File {
        let index: Int
        let reference: DDXMLElement
        let kind: String
        let uri: String
        let isProtected: Bool
        let protectedMetadata: [String: Any]?

        func permitted(in type: ClientSynchronizationManager.ConversationType) -> Bool {
            isProtected ? (type == .omemo || type == .regular) && protectedMetadata != nil : type != .omemo
        }

        func defaultFallback(in type: ClientSynchronizationManager.ConversationType) -> String {
            if type == .regular, let protectedMetadata,
               let link = ChatAttachmentWebLink.make(metadata: protectedMetadata, source: uri) { return link }
            return uri
        }

        init?(index: Int, reference: DDXMLElement) {
            guard let kind = getReferenceType(reference), ["media", "voice"].contains(kind) else { return nil }
            let voice = SCEReceivePolicy.children(of: reference, named: "voice-message", xmlns: voiceNamespace).first
            guard let share = SCEReceivePolicy.children(of: voice ?? reference, named: "file-sharing", xmlns: fileNamespace).first,
                  let sources = SCEReceivePolicy.children(of: share, named: "sources", xmlns: fileNamespace).first,
                  let uri = SCEReceivePolicy.children(of: sources, named: "uri", xmlns: fileNamespace).compactMap(\.stringValue).first,
                  isRemote(uri) else { return nil }
            self.index = index
            self.reference = reference
            self.kind = kind
            self.uri = uri
            let file = SCEReceivePolicy.children(of: share, named: "file", xmlns: fileNamespace).first
            let protection = file.flatMap { encryptedFileProtection(in: $0) }
            isProtected = protection != nil
            if let file, let protection, !protection.key.isEmpty, !protection.iv.isEmpty {
                var metadata: [String: Any] = ["encryption-key": protection.key, "iv": protection.iv, "size": protectedFileSize(in: file)]
                metadata["hash"] = EncryptedAttachmentHashCodec.metadataValue(from: file)
                metadata["name"] = SCEReceivePolicy.children(of: file, named: "name", xmlns: fileNamespace).first?.stringValue
                metadata["media-type"] = SCEReceivePolicy.children(of: file, named: "media-type", xmlns: fileNamespace).first?.stringValue
                protectedMetadata = metadata
            } else {
                protectedMetadata = nil
            }
        }

        func fallback(in coordinates: Coordinates, dialect: Dialect = .native) -> String? {
            guard let range = coordinates.range(of: reference, as: dialect) else { return nil }
            let value = coordinates.text(in: range)
            if value == uri || value.hasSuffix("\n" + uri) { return value }
            guard let protectedMetadata,
                  let link = value.split(separator: "\n").last,
                  ChatAttachmentWebLink.matches(String(link), metadata: protectedMetadata, source: uri) else { return nil }
            return value
        }
    }

    private struct Source {
        let message: XMPPMessage
        let coordinates: Coordinates
        let dialect: Dialect

        init?(_ input: XMPPMessage) {
            guard SCEReceivePolicy.matches(input, name: "message", namespace: SCEReceivePolicy.client),
                  !SCEReceivePolicy.containsOMEMO2(input), bodies(in: input).count <= 1,
                  let copy = input.copy() as? DDXMLElement else { return nil }
            let raw = bodies(in: input).first?.stringValue ?? ""
            var coordinates = Coordinates(raw)
            let detached = XMPPMessage(from: copy)
            let references = references(in: detached)
            let files = references.enumerated().compactMap { File(index: $0.offset, reference: $0.element) }
            let nativeMatches = files.filter { $0.fallback(in: coordinates, dialect: .native) != nil }.count
            let webMatches = files.filter { $0.fallback(in: coordinates, dialect: .web) != nil }.count
            // Current Web sends a minimal inner stanza without either client identity.
            // When media anchors disambiguate, they take priority over the envelope shape.
            let webEnvelope = getOriginId(input) == nil
            let dialect: Dialect = webMatches > nativeMatches || (webMatches == nativeMatches && webEnvelope) ? .web : .native
            if dialect == .web {
                for reference in references {
                    if let range = coordinates.range(of: reference, as: .web) {
                        setRange(coordinates.wire(range, as: .native), on: reference)
                    } else if reference.attributeStringValue(forName: "begin") != nil {
                        setRange(-1..<0, on: reference)
                    }
                }
            }
            if raw.isEmpty && !files.isEmpty {
                var synthesized = ""
                var mapped: [(reference: DDXMLElement, range: Range<Int>)] = []
                for file in files {
                    appendFallback(file.uri, reference: file.reference, to: &synthesized, mapped: &mapped)
                }
                coordinates = Coordinates(synthesized)
                for (reference, range) in mapped { setRange(coordinates.wire(range, as: .native), on: reference) }
                if let current = bodies(in: detached).first { current.stringValue = synthesized }
                else { detached.addBody(synthesized) }
            }
            self.message = detached
            self.coordinates = coordinates
            self.dialect = dialect
        }

        func range(of reference: DDXMLElement) -> Range<Int>? {
            coordinates.range(of: reference, as: .native)
        }
    }

    private struct Projection {
        let body: String
        let files: [File]
        let leadingUTF16: Int
        private let rawToVisible: [Int]
        private let firstVisible: Int
        private let lastVisible: Int

        init(_ source: Source) {
            let scalars = source.coordinates.scalars
            var removed = Array(repeating: false, count: scalars.count)
            var sourceRanges: [Range<Int>] = []
            var files: [File] = []
            let admitted = messageContentProjection(in: source.message)
            for (index, reference) in references(in: source.message).enumerated() {
                guard let projection = admitted[index] else { continue }
                if let file = File(index: index, reference: reference) { files.append(file) }
                guard let range = source.range(of: reference) else { continue }
                if removesText(reference) {
                    for index in range { removed[index] = true }
                    continue
                }
                if projection.isSource { sourceRanges.append(range) }
                if projection.isQuote {
                    for index in range where scalars[index] == ">" && (index == 0 || scalars[index - 1] == "\n") {
                        removed[index] = true
                        if index + 1 < range.upperBound, scalars[index + 1] == " " { removed[index + 1] = true }
                    }
                }
            }
            var visible: [Unicode.Scalar] = [], offsets = [0]
            for (index, scalar) in scalars.enumerated() {
                if !removed[index] { visible.append(scalar) }
                offsets.append(visible.count)
            }
            let whitespace = CharacterSet.whitespacesAndNewlines
            let first = min(visible.firstIndex { !whitespace.contains($0) } ?? visible.count,
                            sourceRanges.map { offsets[$0.lowerBound] }.min() ?? visible.count)
            let last = max(visible.lastIndex { !whitespace.contains($0) }.map { $0 + 1 } ?? first,
                           sourceRanges.map { offsets[$0.upperBound] }.max() ?? first)
            self.firstVisible = first
            self.lastVisible = last
            self.body = String(String.UnicodeScalarView(visible[first..<last]))
            self.leadingUTF16 = visible[..<first].reduce(0) { $0 + ($1.value > 0xFFFF ? 2 : 1) }
            self.rawToVisible = offsets
            self.files = files
        }

        func visibleOffset(_ raw: Int) -> Int {
            max(firstVisible, min(lastVisible, rawToVisible[raw])) - firstVisible
        }
    }
}

private extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}
