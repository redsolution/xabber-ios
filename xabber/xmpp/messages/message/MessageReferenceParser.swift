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
import XMPPFramework
import RealmSwift

private let groupchatXMLNS = "https://xabber.com/protocol/groups"
private let referencesXMLNS = "https://xabber.com/protocol/references"
private let geolocXMLNS = "http://jabber.org/protocol/geoloc"
private let contactSharingXMLNS = "https://xabber.com/protocol/contact-sharing"
private let avatarMetadataXMLNS = "urn:xmpp:avatar:metadata"
private let inlineForwardXMLNS = "urn:xmpp:forward:0"
private let delayedDeliveryXMLNS = "urn:xmpp:delay"
private let markupXMLNS = "https://xabber.com/protocol/markup"

/// Protected-file wire hashes use XEP-0300; durable attachment metadata keeps hex.
/// nil means no advertised digest, while an empty value preserves invalid input.
enum EncryptedAttachmentHashCodec {
    private static let namespace = "urn:xmpp:hashes:2"
    private static let filesNamespace = "https://xabber.com/protocol/files"

    static func normalizedHex(_ value: String?) -> String? {
        guard let value, value.utf8.count == 64,
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
        return value.lowercased()
    }

    static func element(metadata: [String: Any]?) -> DDXMLElement? {
        guard metadata?.keys.contains("hash") == true else { return nil }
        let element = DDXMLElement(name: "hash", xmlns: namespace)
        element.addAttribute(withName: "algo", stringValue: "sha-256")
        if let hex = normalizedHex(metadata?["hash"] as? String) {
            var bytes = Data(), index = hex.startIndex
            while index < hex.endIndex {
                let end = hex.index(index, offsetBy: 2)
                bytes.append(UInt8(hex[index..<end], radix: 16)!)
                index = end
            }
            element.stringValue = bytes.base64EncodedString()
        }
        // A malformed advertised value must not turn into an absent optional hash.
        return element
    }

    static func metadataValue(from file: DDXMLElement) -> String? {
        let hashes = directElementChildren(of: file).filter { $0.localName == "hash" }
        let canonical = hashes.filter { effectiveNamespace(of: $0) == namespace }
        let legacy = hashes.filter {
            let ns = effectiveNamespace(of: $0)
            return ns == nil || ns == "" || ns == filesNamespace
        }
        if canonical.isEmpty {
            guard !legacy.isEmpty else { return nil }
            guard legacy.count == 1, legacy[0].attributeStringValue(forName: "algo") == nil,
                  directElementChildren(of: legacy[0]).isEmpty,
                  let value = normalizedHex(legacy[0].stringValue) else { return "" }
            return value
        }
        // Presence of any canonical hash namespace suppresses legacy fallback.
        guard legacy.isEmpty else { return "" }
        let supported = canonical.filter { $0.attributeStringValue(forName: "algo") == "sha-256" }
        guard supported.count == 1, directElementChildren(of: supported[0]).isEmpty else { return "" }
        let text = (supported[0].stringValue ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n"))
        guard let bytes = Data(base64Encoded: text), bytes.count == 32,
              bytes.base64EncodedString() == text else { return "" }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

let inlineForwardMaximumDepth = 8

private func validatedHTTPThumbnailURI(_ rawValue: String) -> String? {
    let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard value.isNotEmpty else { return nil }
    let encoded = value.addingPercentEncoding(
        withAllowedCharacters: .urlQueryAllowed
    ) ?? value
    guard let url = URL(string: encoded),
          let scheme = url.scheme?.lowercased(),
          ["http", "https"].contains(scheme),
          url.host?.isNotEmpty == true else {
        return nil
    }
    return value
}

enum GroupSystemMessageSource: Equatable {
    case live
    case mam
}

enum MessageReferenceDialect {
    case native
    case web
}

/// Boundaries in plain scalars, the native escaped scalar form, and Web escaped UTF-16.
struct MessageBodyCoordinates {
    let scalars: [Unicode.Scalar]
    private let native: [Int]
    private let web: [Int]
    private let utf16: [Int]

    init(_ string: String) {
        scalars = Array(string.unicodeScalars)
        var native = [0], web = [0]
        var scalarOffset = 0, utf16Offset = 0
        for scalar in scalars {
            let width: Int
            switch scalar {
            case "&": width = 5
            case "<", ">": width = 4
            case "\"", "'": width = 6
            default: width = 1
            }
            scalarOffset += width
            utf16Offset += width + (scalar.value > 0xFFFF ? 1 : 0)
            native.append(scalarOffset)
            web.append(utf16Offset)
        }
        self.native = native
        self.web = web
        self.utf16 = native.indices.map { $0 + web[$0] - native[$0] }
    }

    /// A matching file fallback is stronger evidence than the sending resource, especially
    /// after a scheduled packet has already been converted to native offsets.
    func dialect(for references: [DDXMLElement]) -> MessageReferenceDialect? {
        var nativeMatches = 0, webMatches = 0
        for ref in references where ref.attributeStringValue(forName: "type") == "mutable" {
            guard let file = referenceChild(ref, named: "file-sharing", xmlns: "https://xabber.com/protocol/files"),
                  let uri = fileSharingPayload(file)?.uri else { continue }
            for dialect in [MessageReferenceDialect.native, .web] {
                guard let range = range(of: ref, as: dialect), text(in: range) == uri else { continue }
                if dialect == .native { nativeMatches += 1 } else { webMatches += 1 }
            }
        }
        if nativeMatches != webMatches { return nativeMatches > webMatches ? .native : .web }
        // This is a presentation hint, never a source of identity or permissions.
        guard let parent = references.first?.parent as? DDXMLElement,
              let from = parent.attributeStringValue(forName: "from"),
              let resource = XMPPJID(string: from)?.resource,
              resource.hasPrefix("xabber-web."), resource.utf8.count == 27,
              resource.suffix(16).allSatisfy({ $0.isHexDigit }) else { return nil }
        return .web
    }

    func displayRange(_ range: Range<Int>) -> Range<Int> {
        utf16[range.lowerBound]..<utf16[range.upperBound]
    }

    func scalars(forDisplay range: Range<Int>) -> Range<Int>? {
        guard let start = Self.find(range.lowerBound, in: utf16),
              let end = Self.find(range.upperBound, in: utf16) else { return nil }
        return start..<end
    }

    func range(of reference: DDXMLElement, as dialect: MessageReferenceDialect) -> Range<Int>? {
        let offsets = dialect == .native ? native : web
        guard let begin = reference.attributeStringValue(forName: "begin").flatMap(Int.init),
              let end = reference.attributeStringValue(forName: "end").flatMap(Int.init),
              let lower = Self.find(begin, in: offsets), let upper = Self.find(end, in: offsets),
              lower <= upper else { return nil }
        return lower..<upper
    }

    func wire(_ range: Range<Int>, as dialect: MessageReferenceDialect) -> Range<Int> {
        let offsets = dialect == .native ? native : web
        return offsets[range.lowerBound]..<offsets[range.upperBound]
    }

    func text(in range: Range<Int>) -> String {
        String(String.UnicodeScalarView(scalars[range]))
    }

    private static func find(_ value: Int, in offsets: [Int]) -> Int? {
        var lower = 0, upper = offsets.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if offsets[middle] < value { lower = middle + 1 } else { upper = middle }
        }
        return lower < offsets.count && offsets[lower] == value ? lower : nil
    }
}

struct MessageTextEdit {
    private struct Change {
        let old: Range<Int>
        let new: Range<Int>
    }

    let old: [Unicode.Scalar]
    let new: [Unicode.Scalar]
    let prefix: Int
    let suffix: Int
    private let changes: [Change]

    init(old: String, new: String) {
        self.old = Array(old.unicodeScalars)
        self.new = Array(new.unicodeScalars)
        prefix = zip(self.old, self.new).prefix { $0 == $1 }.count
        suffix = zip(self.old.dropFirst(prefix).reversed(), self.new.dropFirst(prefix).reversed())
            .prefix { $0 == $1 }.count
        changes = Self.changedSpans(
            self.old[prefix..<(self.old.count - suffix)],
            self.new[prefix..<(self.new.count - suffix)]
        )
    }

    func map(_ range: Range<Int>, exact: Bool) -> Range<Int>? {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= old.count else { return nil }
        if range.upperBound <= prefix { return range }
        let delta = new.count - old.count
        if range.lowerBound >= old.count - suffix {
            return (range.lowerBound + delta)..<(range.upperBound + delta)
        }
        let begin = mappedBoundary(range.lowerBound, isEnd: false)
        let end = mappedBoundary(range.upperBound, isEnd: true)
        guard begin < end else { return nil }
        let mapped = begin..<end
        // A changed link or mention label may no longer identify the original target.
        return !exact || old[range].elementsEqual(new[mapped]) ? mapped : nil
    }

    private func mappedBoundary(_ index: Int, isEnd: Bool) -> Int {
        var displacement = 0
        for change in changes {
            if index < change.old.lowerBound { break }
            if index <= change.old.upperBound {
                if change.old.isEmpty {
                    return isEnd ? change.new.lowerBound : change.new.upperBound
                }
                let distance = (index - change.old.lowerBound) * change.new.count / change.old.count
                return change.new.lowerBound + distance
            }
            displacement = change.new.upperBound - change.old.upperBound
        }
        return index + displacement
    }

    private static func changedSpans(
        _ old: ArraySlice<Unicode.Scalar>,
        _ new: ArraySlice<Unicode.Scalar>
    ) -> [Change] {
        guard !old.isEmpty || !new.isEmpty else { return [] }
        // Typical edits diff only the interior after equal prefix/suffix.
        // Bound work when a very large body is replaced in one edit.
        guard old.count <= 2048, new.count <= 2048 else {
            return [Change(old: old.startIndex..<old.endIndex, new: new.startIndex..<new.endIndex)]
        }
        let diff = new.difference(from: old)
        func offset(_ change: CollectionDifference<Unicode.Scalar>.Change) -> Int {
            switch change {
            case .insert(let offset, _, _), .remove(let offset, _, _): return offset
            }
        }
        let removed = Set(diff.removals.map(offset)), inserted = Set(diff.insertions.map(offset))
        var x = 0, y = 0, startX = 0, startY = 0
        var changes: [Change] = []
        func recordGap() {
            if x != startX || y != startY {
                changes.append(Change(old: (old.startIndex + startX)..<(old.startIndex + x),
                                      new: (new.startIndex + startY)..<(new.startIndex + y)))
            }
        }
        while x < old.count && y < new.count {
            if removed.contains(x) { x += 1; continue }
            if inserted.contains(y) { y += 1; continue }
            recordGap()
            x += 1
            y += 1
            startX = x
            startY = y
        }
        x = old.count
        y = new.count
        recordGap()
        return changes
    }
}

private struct MessageReferenceWireRange: Equatable {
    let begin: Int
    let end: Int

    func stringRange(in body: String) -> Range<String.Index>? {
        let scalars = body.unicodeScalars
        guard begin >= 0,
              end >= begin,
              end <= scalars.count else {
            return nil
        }

        let lowerScalarIndex = scalars.index(scalars.startIndex, offsetBy: begin)
        let upperScalarIndex = scalars.index(scalars.startIndex, offsetBy: end)
        // Wire offsets can split a composed character at a scalar boundary.
        // Converting with String.Index(_:within:) requires a Character boundary
        // and would reject valid ranges before a combining mark.
        return lowerScalarIndex..<upperScalarIndex
    }
}

private func messageReferenceWireRange(
    _ reference: DDXMLElement,
    in escapedBody: String
) -> MessageReferenceWireRange? {
    guard let beginValue = reference.attributeStringValue(forName: "begin"),
          let endValue = reference.attributeStringValue(forName: "end"),
          let begin = Int(beginValue),
          let end = Int(endValue) else {
        return nil
    }

    let range = MessageReferenceWireRange(begin: begin, end: end)
    return range.stringRange(in: escapedBody) == nil ? nil : range
}

private func referenceHasAnyWireRangeAttribute(_ reference: DDXMLElement) -> Bool {
    reference.attributeStringValue(forName: "begin") != nil ||
    reference.attributeStringValue(forName: "end") != nil
}

private func referenceRequiresWireRange(_ reference: DDXMLElement, kind: String) -> Bool {
    if ["media", "voice"].contains(kind) {
        return true
    }
    return reference.attributeStringValue(forName: "type") == "mutable" ||
    reference.attributeStringValue(forName: "type") == "decoration"
}

private func isAnonymousMutableReference(_ reference: DDXMLElement) -> Bool {
    let elementChildren = reference.children?.compactMap { $0 as? DDXMLElement } ?? []
    return SCEReceivePolicy.matches(reference, name: "reference", namespace: referencesXMLNS) &&
    reference.attributeStringValue(forName: "type") == "mutable" &&
    elementChildren.isEmpty &&
    getReferenceType(reference) == nil
}

private func geolocElement(from reference: DDXMLElement) -> DDXMLElement? {
    guard SCEReceivePolicy.matches(reference, name: "reference", namespace: referencesXMLNS),
          reference.attributeStringValue(forName: "type") == "mutable" else {
        return nil
    }
    let geolocElements = SCEReceivePolicy.children(of: reference, named: "geoloc", xmlns: geolocXMLNS)
    guard geolocElements.count == 1 else { return nil }
    return geolocElements[0]
}

private func validGeolocElement(from reference: DDXMLElement) -> DDXMLElement? {
    guard let geoloc = geolocElement(from: reference),
          validGeolocCoordinate(childText(geoloc, name: "lat"), range: -90.0...90.0) != nil,
          validGeolocCoordinate(childText(geoloc, name: "lon"), range: -180.0...180.0) != nil else {
        return nil
    }
    return geoloc
}

private func contactElement(from reference: DDXMLElement) -> DDXMLElement? {
    guard SCEReceivePolicy.matches(reference, name: "reference", namespace: referencesXMLNS),
          reference.attributeStringValue(forName: "type") == "mutable" else {
        return nil
    }
    let contactElements = SCEReceivePolicy.children(of: reference, named: "contact", xmlns: contactSharingXMLNS)
    guard contactElements.count == 1 else { return nil }
    return contactElements[0]
}

private func validContactJID(_ value: String?) -> String? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
          value.isNotEmpty,
          let jid = XMPPJID(string: value),
          jid.resource == nil,
          jid.bare == value else {
        return nil
    }
    return value
}

private func validContactEntity(_ value: String?) -> MessageContactEntityKind? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
          value.isNotEmpty else {
        return .contact
    }
    return MessageContactEntityKind(rawValue: value)
}

private func validContactElement(from reference: DDXMLElement) -> DDXMLElement? {
    guard let contact = contactElement(from: reference),
          validContactJID(contact.attributeStringValue(forName: "jid")) != nil,
          validContactEntity(contact.attributeStringValue(forName: "entity")) != nil else {
        return nil
    }
    return contact
}

private func childText(_ element: DDXMLElement, name: String) -> String? {
    guard let value = referenceChild(element, named: name)?
        .stringValue?
        .trimmingCharacters(in: .whitespacesAndNewlines),
          value.isNotEmpty else {
        return nil
    }
    return value
}

private func validGeolocCoordinate(_ value: String?, range: ClosedRange<Double>) -> String? {
    guard let value,
          let coordinate = Double(value),
          coordinate.isFinite,
          range.contains(coordinate) else {
        return nil
    }
    return value
}

private func validGeolocAccuracy(_ value: String?) -> String? {
    guard let value else { return nil }
    guard let accuracy = Double(value), accuracy.isFinite, accuracy >= 0 else {
        return nil
    }
    return value
}

func groupchatUserElement(from message: XMPPMessage) -> DDXMLElement? {
    guard message.attributeStringValue(forName: "type") == "chat",
          let groupDecoration = uniqueCanonicalGroupChild(named: "x", in: message),
          (try? GroupProtocolCodec.decodeMessageAuthor(groupDecoration)) != nil else {
        return nil
    }
    return directElementChildren(of: groupDecoration).first
}

private func uniqueCanonicalGroupChild(named name: String, in parent: DDXMLElement) -> DDXMLElement? {
    let matches = directElementChildren(of: parent).filter {
        $0.name == name && effectiveNamespace(of: $0) == groupchatXMLNS
    }
    guard matches.count == 1 else { return nil }
    return matches[0]
}

private func directElementChildren(of element: DDXMLElement) -> [DDXMLElement] {
    element.children?.compactMap { $0 as? DDXMLElement } ?? []
}

private func effectiveNamespace(of element: DDXMLElement) -> String? {
    if let namespace = element.uri { return namespace }
    var current: DDXMLElement? = element
    while let candidate = current {
        if let namespace = candidate.xmlns() {
            return namespace
        }
        current = candidate.parent as? DDXMLElement
    }
    return nil
}

private func referenceChild(_ parent: DDXMLElement, named name: String, xmlns namespace: String? = nil) -> DDXMLElement? {
    guard let namespace = namespace ?? effectiveNamespace(of: parent) else { return nil }
    return SCEReceivePolicy.children(of: parent, named: name, xmlns: namespace).first
}

func encryptedFileProtection(in file: DDXMLElement) -> (key: String, iv: String)? {
    let namespace = "urn:xmpp:esfs:0"
    let containers = SCEReceivePolicy.children(of: file, named: "encrypted", xmlns: namespace)
    guard !containers.isEmpty else { return nil }
    // An advertised ESFS container always retains protection markers. Missing or
    // ambiguous exact fields must not become an unencrypted URL fallback.
    guard containers.count == 1 else { return ("", "") }
    let keys = SCEReceivePolicy.children(of: containers[0], named: "key", xmlns: namespace)
    let ivs = SCEReceivePolicy.children(of: containers[0], named: "iv", xmlns: namespace)
    guard keys.count == 1, ivs.count == 1,
          directElementChildren(of: keys[0]).isEmpty,
          directElementChildren(of: ivs[0]).isEmpty else { return ("", "") }
    return (keys[0].stringValue ?? "", ivs[0].stringValue ?? "")
}

func protectedFileSize(in file: DDXMLElement) -> Int {
    let values = SCEReceivePolicy.children(of: file, named: "size", xmlns: "https://xabber.com/protocol/files")
    guard values.count == 1, directElementChildren(of: values[0]).isEmpty else { return -1 }
    let text = (values[0].stringValue ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n"))
    // Share exact integer admission with web; never coerce missing/partial text
    // to a valid empty-file size or lose precision across clients.
    guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
          let size = Int(text), size <= 9_007_199_254_740_991 else { return -1 }
    return size
}

private func referenceMessageBody(_ message: XMPPMessage) -> String {
    SCEReceivePolicy.children(of: message, named: "body", xmlns: "jabber:client").first?.stringValue ?? ""
}

/// Establishes that a keyboard belongs to the body actually shown by this
/// client. Legacy rows are rechecked against the original stored stanza.
enum BotKeyboardReferenceAdmission {
    private static let marker = "botui_body_admission"

    static func markValidated(_ reference: MessageReferenceStorageItem) {
        var metadata = reference.metadata ?? [:]
        metadata[marker] = 1
        reference.metadata = metadata
    }

    static func isValid(_ keyboard: BotKeyboard, in message: XMPPMessage) -> Bool {
        let bodies = SCEReceivePolicy.children(of: message, named: "body", xmlns: "jabber:client")
        guard let visible = bodies.first,
              visible.stringValue?.isEmpty == false,
              keyboard.begin < keyboard.end else { return false }
        let language = visible.attributeStringValue(forName: "xml:lang")
        func sameLanguage(_ lhs: String?, _ rhs: String?) -> Bool {
            switch (lhs, rhs) {
            case (nil, nil): return true
            case let (lhs?, rhs?): return !lhs.isEmpty && !rhs.isEmpty && lhs.caseInsensitiveCompare(rhs) == .orderedSame
            default: return false
            }
        }
        return sameLanguage(keyboard.language, language) &&
            bodies.filter { sameLanguage($0.attributeStringValue(forName: "xml:lang"), language) }.count == 1
    }

    static func verifiedReferences(for source: MessageStorageItem, in realm: Realm) -> [MessageReferenceStorageItem]? {
        let references = Array(source.references).filter { $0.kind == .keyboard }
        guard references.allSatisfy({ $0.botKeyboard != nil }) else { return nil }
        if references.isEmpty { return [] }
        if references.allSatisfy({ $0.metadata?[marker] as? Int == 1 }) { return references }

        // Previous app versions persisted keyboards before recording body
        // admission. Verify them against their own complete stored stanza.
        guard !source.outgoing, source.conversationType == .regular,
              let stored = realm.object(ofType: MessageStanzaStorageItem.self, forPrimaryKey: source.primary + "_stanza"),
              stored.owner == source.owner, stored.messageId == source.messageId,
              let document = try? DDXMLDocument(xmlString: stored.stanza, options: 0),
              let root = document.rootElement() else { return nil }
        let message = XMPPMessage(from: root)
        guard message.attributeStringValue(forName: "type") == "chat",
              message.from?.bare == source.opponent, message.to?.bare == source.owner,
              referenceMessageBody(message) == source.legacyBody else { return nil }
        let wireReferences = SCEReceivePolicy.children(of: message, named: "reference", xmlns: referencesXMLNS)
        let admissions = admittedMessageReferences(wireReferences, in: referenceMessageBody(message).xmlEscaping(reverse: false))
        let reconstructed = admissions.compactMap { admission -> BotKeyboard? in
            guard admission.kind == "keyboard",
                  keyboardAdmissionIsUnambiguous(admission, among: admissions),
                  let keyboard = BotKeyboardParser.parse(reference: admission.reference),
                  isValid(keyboard, in: message) else { return nil }
            return keyboard
        }
        return reconstructed == references.compactMap(\.botKeyboard) ? references : nil
    }
}

/// Classifying a reference also grants it permission to hide its fallback body.
/// Require the same qualified file/source shape used by materialization.
private func fileSharingPayload(_ fileSharing: DDXMLElement) -> (file: DDXMLElement, uri: String)? {
    guard SCEReceivePolicy.matches(fileSharing, name: "file-sharing", namespace: "https://xabber.com/protocol/files"),
          let file = referenceChild(fileSharing, named: "file"),
          let sources = referenceChild(fileSharing, named: "sources"),
          let uri = SCEReceivePolicy.children(of: sources, named: "uri", xmlns: "https://xabber.com/protocol/files")
            .compactMap({ $0.stringValue }).first(where: {
                URL(string: $0.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0) != nil
            }) else { return nil }
    return (file, uri)
}

private func groupchatMetadata(from user: DDXMLElement) -> [String: Any] {
    var metadata: [String: Any] = [:]
    metadata["id"] = user.attributeStringValue(forName: "id", withDefaultValue: "")
    metadata["jid"] = user.element(forName: "jid")?.stringValue ?? ""
    metadata["nickname"] = user.element(forName: "nickname")?.stringValue ?? ""
    metadata["role"] = user.element(forName: "role")?.stringValue ?? ""
    metadata["badge"] = user.element(forName: "badge")?.stringValue ?? ""
    if let avatarInfo = user.element(forName: "avatar")?.element(forName: "info")
        ?? user.element(forName: "metadata", xmlns: "urn:xmpp:avatar:metadata")?.element(forName: "info") {
        metadata["avatar_uri"] = avatarInfo.attributeStringValue(forName: "url", withDefaultValue: "")
        metadata["avatar_id"] = avatarInfo.attributeStringValue(forName: "id", withDefaultValue: "")
    }
    return metadata
}

private func groupchatMetadata(from member: GroupMember) -> [String: Any] {
    var metadata: [String: Any] = ["id": member.id]
    metadata["jid"] = member.jid ?? ""
    metadata["nickname"] = member.nickname ?? ""
    metadata["role"] = member.role?.rawValue ?? ""
    metadata["badge"] = member.badge ?? ""
    if let avatar = member.avatar {
        metadata["avatar_uri"] = avatar.url ?? ""
        metadata["avatar_id"] = avatar.id ?? ""
    }
    return metadata
}

func resolvedGroupchatAuthorDisplayName(
    userElement: DDXMLElement?,
    references: [MessageReferenceStorageItem]
) -> String? {
    let metadata = references.first(where: { $0.kind == .groupchat })?.metadata
    let candidates: [String?] = [
        userElement?.element(forName: "nickname")?.stringValue,
        metadata?["nickname"] as? String,
        userElement?.element(forName: "jid")?.stringValue,
        metadata?["jid"] as? String
    ]

    return candidates.compactMap { candidate in
        guard let candidate,
              candidate.trimmingCharacters(in: .whitespacesAndNewlines).isNotEmpty else {
            return nil
        }
        return candidate
    }.first
}

func parseSystemMessageMetadata(
    _ message: XMPPMessage,
    source: GroupSystemMessageSource = .live
) -> [String: Any]? {
    let messageType = message.attributeStringValue(forName: "type")
    guard messageType == "chat" || messageType == "headline",
          let groupDecoration = uniqueCanonicalGroupChild(named: "x", in: message),
          let event = try? GroupProtocolCodec.decodeSystemEvent(groupDecoration),
          event.type != .create || source == .mam else {
        return nil
    }

    var metadata: [String: Any] = ["type": event.type.rawValue]
    if let actor = event.user {
        metadata["user"] = groupchatMetadata(from: actor)
    }
    return metadata
}

private struct InlineForwardPayload {
    let message: XMPPMessage
    let from: String
    let to: String
    let originalDate: Date?
}

private func inlineForwardPayload(
    from reference: DDXMLElement
) -> InlineForwardPayload? {
    guard SCEReceivePolicy.matches(reference, name: "reference", namespace: referencesXMLNS),
          reference.attributeStringValue(forName: "type") == "mutable" else {
        return nil
    }

    let forwardedElements = directElementChildren(of: reference).filter {
        SCEReceivePolicy.matches($0, name: "forwarded", namespace: inlineForwardXMLNS)
    }
    guard forwardedElements.count == 1,
          directElementChildren(of: reference).count == 1 else { return nil }

    let forwardedChildren = directElementChildren(of: forwardedElements[0])
    let delayElements = forwardedChildren.filter {
        SCEReceivePolicy.matches($0, name: "delay", namespace: delayedDeliveryXMLNS)
    }
    guard delayElements.count <= 1 else { return nil }

    let stanzaElements = forwardedChildren.filter { child in
        !SCEReceivePolicy.matches(child, name: "delay", namespace: delayedDeliveryXMLNS)
    }
    guard stanzaElements.count == 1,
          SCEReceivePolicy.matches(stanzaElements[0], name: "message", namespace: "jabber:client") else {
        return nil
    }

    let original = XMPPMessage(from: stanzaElements[0])
    // The outer authenticated reference does not authenticate a nested OMEMO
    // stanza's plaintext siblings. This parser has no nested decrypt authority.
    let message = SCEReceivePolicy.hasOMEMO2(original)
        ? XMPPMessage(from: SCEReceivePolicy.sanitized(original))
        : original
    guard let from = message.from?.bare,
          from.isNotEmpty,
          let to = message.to?.bare,
          to.isNotEmpty else {
        return nil
    }

    let forwardedDate: Date?
    if let delay = delayElements.first {
        guard let stamp = delay.attributeStringValue(forName: "stamp")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              stamp.isNotEmpty,
              let parsedDate = stamp.xmppDate else {
            return nil
        }
        forwardedDate = parsedDate
    } else {
        forwardedDate = getDeliveryDate(message)
    }

    return InlineForwardPayload(
        message: message,
        from: from,
        to: to,
        originalDate: forwardedDate
    )
}

private struct MessageReferenceAdmission {
    let reference: DDXMLElement
    let index: Int
    var kind: String?
    var permittedFields: [String: String]?
    let range: MessageReferenceWireRange?
    let removesBody: Bool
    let forwardPayload: InlineForwardPayload?
    var ambiguousSpoiler = false

    var decorationRange: NSRange? {
        guard !ambiguousSpoiler, let range, ["markup", "mention", "quote"].contains(kind ?? "") else { return nil }
        return NSRange(location: range.begin, length: range.end - range.begin)
    }
}

/// Rich materialization and fallback removal share the same admission policy.
/// Decoration ranges may overlap, but two transformations of the same fallback
/// cannot both be represented. The first valid transformation owns its range.
private func admittedMessageReferences(
    _ references: [DDXMLElement],
    in escapedBody: String,
    forwardDepth: Int = 0
) -> [MessageReferenceAdmission] {
    var admitted: [MessageReferenceAdmission] = []
    let coordinates = !references.isEmpty && (escapedBody.contains("&") || escapedBody.utf16.count != escapedBody.unicodeScalars.count)
        ? MessageBodyCoordinates(escapedBody.xmlEscaping(reverse: true)) : nil
    let dialect = coordinates?.dialect(for: references)
    for (index, reference) in references.enumerated() {
        guard SCEReceivePolicy.matches(reference, name: "reference", namespace: referencesXMLNS) else {
            continue
        }
        let kind = getReferenceType(reference)
        let anonymous = isAnonymousMutableReference(reference)
        guard kind != nil || anonymous else { continue }
        if kind == "forward", forwardDepth >= inlineForwardMaximumDepth { continue }

        var range = messageReferenceWireRange(reference, in: escapedBody)
        if let coordinates, referenceHasAnyWireRangeAttribute(reference),
           dialect == .web || ["ogp", "markup", "mention", "quote"].contains(kind ?? "") {
            let native = coordinates.range(of: reference, as: .native)
            let alternative = coordinates.range(of: reference, as: .web)
            if dialect == nil, let native, let alternative, native != alternative, kind == "markup",
               referenceChild(reference, named: "spoiler", xmlns: markupXMLNS)?.childCount == 0 {
                // Both coordinate systems are plausible. Conceal their union without
                // attaching a link or other semantic action to the expanded range.
                let union = min(native.lowerBound, alternative.lowerBound)..<max(native.upperBound, alternative.upperBound)
                let wire = coordinates.wire(union, as: .native)
                admitted.append(MessageReferenceAdmission(
                    reference: reference, index: index, kind: kind,
                    range: MessageReferenceWireRange(begin: wire.lowerBound, end: wire.upperBound),
                    removesBody: false, forwardPayload: nil, ambiguousSpoiler: true
                ))
                continue
            }
            if dialect == nil, let native, let alternative, native != alternative,
               referenceChild(reference, named: "link", xmlns: markupXMLNS) != nil,
               kind == "markup" {
                // Both labels are possible. Do not silently attach a URL to the wrong one.
                continue
            }
            let selected: Range<Int>?
            switch dialect {
            case .web: selected = alternative
            case .native: selected = native
            case nil where kind == "ogp":
                let url = referenceChild(reference, named: "ogp", xmlns: ogpXMLNS)?.attributeStringValue(forName: "url")
                selected = [native, alternative].compactMap { $0 }.first { coordinates.text(in: $0) == url }
                    ?? native ?? alternative
            case nil: selected = native ?? alternative
            }
            guard let selected else { continue }
            let wire = coordinates.wire(selected, as: .native)
            range = MessageReferenceWireRange(begin: wire.lowerBound, end: wire.upperBound)
        }
        if kind == "sticker" {
            // Sticker decoration selects the image itself. Web versions emit
            // UTF-16 bounds or a 0..0 placeholder for the emoji fallback.
            admitted.append(MessageReferenceAdmission(
                reference: reference, index: index, kind: kind, range: range,
                removesBody: false, forwardPayload: nil
            ))
            continue
        }
        if referenceHasAnyWireRangeAttribute(reference), range == nil { continue }
        if anonymous || kind.map({ referenceRequiresWireRange(reference, kind: $0) }) == true {
            guard range != nil else { continue }
        }
        if ["media", "voice"].contains(kind ?? ""),
           reference.attributeStringValue(forName: "type") != "mutable" { continue }

        let removesBody = anonymous || ["media", "voice", "forward", "geoloc", "contact"].contains(kind ?? "")
        if let range, range.begin == range.end, ["markup", "mention", "quote"].contains(kind ?? "") { continue }
        admitted.append(MessageReferenceAdmission(
            reference: reference,
            index: index,
            kind: kind,
            range: range,
            removesBody: removesBody,
            forwardPayload: kind == "forward" ? inlineForwardPayload(from: reference) : nil
        ))
    }
    // Resolve decorations before removing quote prefixes or computing display offsets.
    var decorations: [Int: [String: String]] = [:]
    let runs = admitted.compactMap { item -> (NSRange, [String: String])? in
        guard let range = item.decorationRange else { return nil }
        var fields = MessageMarkup.fields(for: directElementChildren(of: item.reference))
        if item.kind == "quote" { fields["quote"] = "1" }
        decorations[item.index] = fields
        return MessageMarkup.isSource(fields) ? (range, fields) : nil
    }
    let scope = MessageMarkup.SourceScope(runs)
    var transformedRanges: [MessageReferenceWireRange] = []
    return admitted.compactMap { item in
        guard let range = item.range else { return item }
        var result = item
        if let bounds = item.decorationRange, let fields = decorations[item.index],
           let permitted = scope.permitted(fields, in: bounds) {
            guard !permitted.isEmpty else { return nil }
            result.permittedFields = permitted
            result.kind = permitted["quote"] == nil ? "markup" : "quote"
        }
        if result.removesBody || result.kind == "quote" {
            if transformedRanges.contains(where: { range.begin < $0.end && $0.begin < range.end }) {
                // A duplicate quote cannot strip another prefix or remove a sibling mask.
                guard result.kind == "quote", decorations[item.index]?["spoiler"] != nil else { return nil }
                result.kind = "markup"
                result.permittedFields = ["spoiler": "1"]
                return result
            }
            transformedRanges.append(range)
        }
        return result
    }
}

private func keyboardAdmissionIsUnambiguous(_ admission: MessageReferenceAdmission,
                                           among admissions: [MessageReferenceAdmission]) -> Bool {
    guard let range = admission.range else { return false }
    return !admissions.contains { other in
        guard other.index != admission.index, let otherRange = other.range,
              other.kind == "keyboard" || other.kind == "quote" || other.removesBody else { return false }
        return range.begin < otherRange.end && otherRange.begin < range.end
    }
}

/// Wire callers must use these same admitted direct entries rather than
/// independently choosing the first forwarded child of an arbitrary reference.
/// Indices address the qualified direct-reference array, excluding foreign
/// namespaces. KissXML can create different wrappers for the same XML node.
/// Scheduled messages must project exactly the same quote and source intervals as live messages.
func messageContentProjection(in message: XMPPMessage) -> [Int: (isQuote: Bool, isSource: Bool)] {
    let admissions = admittedMessageReferences(
        SCEReceivePolicy.children(of: message, named: "reference", xmlns: referencesXMLNS),
        in: referenceMessageBody(message).xmlEscaping(reverse: false)
    )
    return Dictionary(uniqueKeysWithValues: admissions.map {
        ($0.index, ($0.kind == "quote", MessageMarkup.isSource($0.permittedFields ?? [:])))
    })
}

func admittedMessageContentReferenceIndices(in message: XMPPMessage, depth: Int = 0) -> Set<Int> {
    Set(admittedMessageReferences(
        SCEReceivePolicy.children(of: message, named: "reference", xmlns: referencesXMLNS),
        in: referenceMessageBody(message).xmlEscaping(reverse: false),
        forwardDepth: depth
    ).map(\.index))
}

func admittedInlineForwardReferenceIndices(in message: XMPPMessage, depth: Int = 0) -> Set<Int> {
    guard depth < inlineForwardMaximumDepth else { return [] }
    return Set(admittedMessageReferences(
        SCEReceivePolicy.children(of: message, named: "reference", xmlns: referencesXMLNS),
        in: referenceMessageBody(message).xmlEscaping(reverse: false),
        forwardDepth: depth
    ).compactMap { $0.forwardPayload == nil ? nil : $0.index })
}

func admittedMessageContentReferences(in message: XMPPMessage, depth: Int = 0) -> [DDXMLElement] {
    admittedMessageReferences(
        SCEReceivePolicy.children(of: message, named: "reference", xmlns: referencesXMLNS),
        in: referenceMessageBody(message).xmlEscaping(reverse: false),
        forwardDepth: depth
    ).map(\.reference)
}

func admittedInlineForwardReferences(in message: XMPPMessage, depth: Int = 0) -> [DDXMLElement] {
    guard depth < inlineForwardMaximumDepth else { return [] }
    return admittedMessageReferences(
        SCEReceivePolicy.children(of: message, named: "reference", xmlns: referencesXMLNS),
        in: referenceMessageBody(message).xmlEscaping(reverse: false),
        forwardDepth: depth
    ).compactMap { $0.forwardPayload == nil ? nil : $0.reference }
}

/// Nested ciphertext remains sanitized here: outer authentication is not
/// authority to interpret plaintext siblings of a forwarded encrypted stanza.
func inlineForwardPayloadMessage(from reference: DDXMLElement) -> (message: XMPPMessage, date: Date?)? {
    guard let payload = inlineForwardPayload(from: reference) else { return nil }
    return (payload.message, payload.originalDate)
}

private func displayBody(
    from escapedBody: String,
    admissions: [MessageReferenceAdmission],
    through wireOffset: Int? = nil
) -> String {
    let limit = wireOffset ?? escapedBody.unicodeScalars.count
    guard var body = escapedBody.prefixThroughUnicodeScalars(limit) else { return "" }
    // Prefixes retain the admission computed against the full body. Re-parsing
    // a short prefix could otherwise admit a previously rejected overlap.
    for admission in admissions.sorted(by: { ($0.range?.begin ?? 0) > ($1.range?.begin ?? 0) }) {
        guard let originalRange = admission.range,
              originalRange.begin < limit,
              admission.removesBody || admission.kind == "quote" else { continue }
        let clippedRange = MessageReferenceWireRange(
            begin: originalRange.begin,
            end: min(originalRange.end, limit)
        )
        guard let range = clippedRange.stringRange(in: body) else { continue }
        if admission.removesBody {
            body.removeSubrange(range)
        } else {
            // Only a line prefix belongs to the quote. Preserve comparisons and nested markers.
            let beginsLine = range.lowerBound == body.startIndex || body.unicodeScalars[
                body.unicodeScalars.index(before: range.lowerBound)] == "\n"
            let fragment = String(body[range])
            let stripped = fragment.replacingOccurrences(
                of: beginsLine ? "(?m)^&gt; ?" : "(?<=\\n)&gt; ?", with: "", options: .regularExpression)
            body.replaceSubrange(range, with: stripped)
        }
    }
    return body.xmlEscaping(reverse: true)
}

func parseInlineMessages(
    _ message: XMPPMessage,
    parentId: String,
    jid: String,
    owner: String,
    depth: Int = 0
) -> [MessageForwardsInlineStorageItem] {
    guard depth < inlineForwardMaximumDepth else { return [] }

    let escapedBody = referenceMessageBody(message).xmlEscaping(reverse: false)

    let cards = ForwardContactDataCodec.cards(in: message)
    return admittedMessageReferences(
        SCEReceivePolicy.children(of: message, named: "reference", xmlns: referencesXMLNS),
        in: escapedBody,
        forwardDepth: depth
    ).compactMap { admission in
        guard let payload = admission.forwardPayload else {
            return nil
        }

        let outgoing = payload.from == owner && payload.to != owner
        let opponent = outgoing ? payload.to : payload.from
        let item = MessageForwardsInlineStorageItem()
        item.configureInline(
            payload.message,
            parentId: parentId,
            owner: owner,
            jid: jid,
            opponent: opponent,
            outgoing: outgoing,
            date: payload.originalDate,
            forwardJid: payload.from,
            forwardDepth: depth + 1,
            referenceIndex: admission.index,
            contactCard: ForwardContactDataCodec.matchingCard(for: payload.from, cards: cards)
        )

        do {
            let realm = try WRealm.safe()
            item.rosterItem = realm.object(
                ofType: RosterStorageItem.self,
                forPrimaryKey: [opponent, owner].prp()
            )
        } catch {
            DDLogDebug("\(#function). \(error.localizedDescription)")
        }
        return item
    }
}

/// Keep the original leaves for forwarding. Derived fields avoid reparsing XML during layout.
enum MessageMarkup {
    static let structural = ["pre", "markdown", "monospace", "heading", "li", "spoiler"]

    static func isSource(_ fields: [String: String]) -> Bool {
        fields["pre"] != nil || fields["markdown"] != nil
    }

    /// Shared by wire admission and rendering of older stored messages.
    struct SourceScope {
        private var blocks: [(range: NSRange, name: String)] = []

        init(_ runs: [(NSRange, [String: String])]) {
            // Markdown wins over pre. For malformed overlapping blocks of one
            // kind prefer the widest, breaking ties by position, never XML order.
            var occupied = IndexSet()
            for name in ["markdown", "pre"] {
                var candidates: [NSRange] = runs.compactMap { $0.1[name] == nil ? nil : $0.0 }
                candidates.sort {
                    $0.length == $1.length ? $0.location < $1.location : $0.length > $1.length
                }
                for range in candidates {
                    let bounds = range.location..<NSMaxRange(range)
                    guard !occupied.intersects(integersIn: bounds) else { continue }
                    occupied.insert(integersIn: bounds)
                    blocks.append((range, name))
                }
            }
        }

        /// nil leaves all decorations intact. An empty result rejects the run.
        func permitted(_ fields: [String: String], in range: NSRange) -> [String: String]? {
            var result: [String: String]?
            var container = true
            for block in blocks where NSIntersectionRange(range, block.range).length > 0 {
                if result == nil { result = fields.filter { $0.key == "spoiler" } }
                if range == block.range { result?[block.name] = fields[block.name] }
                if NSIntersectionRange(range, block.range) != block.range ||
                    (range == block.range && block.name == "markdown") {
                    container = false
                }
            }
            if result != nil && container {
                for key in ["quote", "heading", "li", "listType"] { result?[key] = fields[key] }
            }
            return result
        }
    }

    private static func language(_ leaf: DDXMLElement) -> String {
        let value = ["lang", "language"].compactMap {
            leaf.attributeStringValue(forName: $0)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first { !$0.isEmpty } ?? ""
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+#._-")
        return value.utf8.count <= 32 && value.unicodeScalars.allSatisfy(allowed.contains) ? value : ""
    }

    static func fields(for leaves: [DDXMLElement]) -> [String: String] {
        var fields: [String: String] = [:]
        for leaf in leaves {
            guard let name = leaf.localName, structural.contains(name),
                  SCEReceivePolicy.matches(leaf, name: name, namespace: markupXMLNS),
                  leaf.childCount == 0 else { continue }
            switch name {
            case "heading", "li":
                let level = Int(leaf.attributeStringValue(forName: "level") ?? "") ?? 0
                if name == "heading" {
                    fields[name] = (1...6).contains(level) ? String(level) : "3"
                } else {
                    fields[name] = (1...8).contains(level) ? String(level) : "1"
                    fields["listType"] = leaf.attributeStringValue(forName: "type") == "ordered" ? "ordered" : "bullet"
                }
            case "pre":
                fields[name] = language(leaf)
            default:
                fields[name] = "1"
            }
        }
        return fields
    }

    static func fields(in metadata: [String: Any]?) -> [String: String] {
        let cached = metadata?["structure"] as? [String: String] ?? [:]
        // Earlier caches omitted markdown/monospace and clamped levels differently.
        guard metadata?["structureVersion"] as? Int != 2,
              let xml = metadata?["markupLeaves"] as? [String] else { return cached }
        return fields(for: xml.compactMap { try? DDXMLElement(xmlString: $0) })
    }

    static func outgoingLeaf(_ xml: String) -> DDXMLElement? {
        guard let child = try? DDXMLElement(xmlString: xml), child.childCount == 0,
              child.uri == markupXMLNS else { return nil }
        let normalized = fields(for: [child])
        if let lang = normalized["pre"] {
            child.removeAttribute(forName: "language")
            child.removeAttribute(forName: "lang")
            if !lang.isEmpty { child.addAttribute(withName: "lang", stringValue: lang) }
        }
        for (attribute, value) in [("level", normalized["heading"] ?? normalized["li"]), ("type", normalized["listType"])] {
            if let value, child.attributeStringValue(forName: attribute) != nil {
                child.removeAttribute(forName: attribute)
                child.addAttribute(withName: attribute, stringValue: value)
            }
        }
        return child
    }
}

private let ogpXMLNS = "https://xabber.com/protocol/ogp"

func getReferenceType(_ ref: DDXMLElement) -> String? {
    guard SCEReceivePolicy.matches(ref, name: "reference", namespace: referencesXMLNS) else { return nil }
    if referenceChild(ref, named: "ogp", xmlns: ogpXMLNS) != nil {
        guard ref.attributeStringValue(forName: "type") == "mutable",
              directElementChildren(of: ref).count == 1 else { return nil }
        return "ogp"
    }
    if BotKeyboardParser.parse(reference: ref) != nil { return "keyboard" }
    // A reference carrying forwarding and another payload cannot be given
    // separate media/forward interpretations by different consumers.
    if directElementChildren(of: ref).contains(where: {
        SCEReceivePolicy.matches($0, name: "forwarded", namespace: inlineForwardXMLNS)
    }) {
        return inlineForwardPayload(from: ref) == nil ? nil : "forward"
    }
    if ForwardContactDataCodec.decode(ref) != nil { return "forward-contact-data" }
    if ChatStickerWireCodec.decode(ref) != nil { return "sticker" }
    if let voice = referenceChild(ref, named: "voice-message", xmlns: "https://xabber.com/protocol/voice-messages"),
       let fileSharing = referenceChild(voice, named: "file-sharing", xmlns: "https://xabber.com/protocol/files"),
       fileSharingPayload(fileSharing) != nil {
        return "voice"
    } else if referenceChild(ref, named: "system-message", xmlns: "https://xabber.com/protocol/system-message") != nil {
        return "system-message"
    } else if let fileSharing = referenceChild(ref, named: "file-sharing", xmlns: "https://xabber.com/protocol/files"),
              fileSharingPayload(fileSharing) != nil {
        return "media"
    } else if validGeolocElement(from: ref) != nil {
        return "geoloc"
    } else if validContactElement(from: ref) != nil {
        return "contact"
    } else if ref.attributeStringValue(forName: "type") == "decoration" {
        if referenceChild(ref, named: "quote", xmlns: "https://xabber.com/protocol/markup") != nil {
            return "quote"
        }
        if referenceChild(ref, named: "mention", xmlns: "https://xabber.com/protocol/markup") != nil {
            return "mention"
        }
        if let uri = referenceChild(ref, named: "link", xmlns: "https://xabber.com/protocol/markup")?.stringValue,
           uri.starts(with: "xmpp:") {
            return "mention"
        }
        return "markup"
    } else if inlineForwardPayload(from: ref) != nil {
        return "forward"
    }
    return nil
}

/// Resolve list-only decorations using the same admitted wire ranges and prefix
/// transformations as parseReferences, without materializing a message or attachments.
func chatListDisplayBody(_ body: String, references: [DDXMLElement], includeMentions: Bool = false) -> (text: String, runs: [ChatAttributedBodyReference]) {
    guard !references.isEmpty else { return (body, []) }
    let escaped = body.xmlEscaping(reverse: false)
    let admissions = admittedMessageReferences(references, in: escaped)
    let displayed = displayBody(from: escaped, admissions: admissions)
    var safe = displayed
    if let masked = PushNotificationArchiveParser.spoilerPreview(body: body, references: references) {
        // Ambiguous or mutable ranges produce a localized placeholder. Never derive text from it.
        guard masked.contains("█"), masked.utf16.count == body.utf16.count else { return (masked, []) }
        safe = masked
        if displayed != body {
            // Remove legacy prefixes only when the parser made this exact transformation.
            func stripMarkers(_ value: String) -> String {
                value.replacingOccurrences(of: "(?m)^> ?", with: "", options: .regularExpression)
            }
            guard stripMarkers(body) == displayed else { return (masked, []) }
            safe = stripMarkers(masked)
            guard safe.utf16.count == displayed.utf16.count else { return (masked, []) }
        }
    }
    var offsets: [Int: Int] = [:]
    func offset(_ index: Int) -> Int {
        if let cached = offsets[index] { return cached }
        let value = displayBody(from: escaped, admissions: admissions, through: index).utf16.count
        offsets[index] = value
        return value
    }
    let runs = admissions.compactMap { item -> ChatAttributedBodyReference? in
        guard item.decorationRange != nil, let range = item.range else { return nil }
        if includeMentions, item.kind == "mention" {
            return .mention(begin: offset(range.begin), end: offset(range.end), destination: nil)
        }
        let quote = item.kind == "quote"
        let styles = item.permittedFields == nil ? ["bold", "italic"].filter {
            referenceChild(item.reference, named: $0, xmlns: markupXMLNS)?.childCount == 0
        } : []
        guard quote || !styles.isEmpty else { return nil }
        return .markup(begin: offset(range.begin), end: offset(range.end), styles: styles,
                       structure: quote ? ["quote": "1"] : [:])
    }
    return (safe, runs)
}

func parseReferences(_ message: XMPPMessage, primary: String, jid: String, owner: String, echo: Bool = false, forwardDepth: Int = 0, sourceDate: Date? = nil) -> [MessageReferenceStorageItem] {
    var out: [MessageReferenceStorageItem] = []
    let escapingBody = referenceMessageBody(message).xmlEscaping(reverse: false)
    let references = SCEReceivePolicy.children(of: message, named: "reference", xmlns: referencesXMLNS)
    
    let messageDate = sourceDate ?? getReceivedMessageDate(message, owner: owner)
    
    let admissions = admittedMessageReferences(references, in: escapingBody, forwardDepth: forwardDepth)
    let parsedDisplayBody = displayBody(from: escapingBody, admissions: admissions)

    lazy var previewLinks = ChatLinkPreview.links(in: parsedDisplayBody)

    func displayOffset(for wireOffset: Int) -> Int? {
        guard escapingBody.prefixThroughUnicodeScalars(wireOffset) != nil else { return nil }
        return displayBody(from: escapingBody, admissions: admissions, through: wireOffset).utf16.count
    }
    
    func parse(_ admission: MessageReferenceAdmission, as overrideKind: String? = nil) -> MessageReferenceStorageItem? {
        let ref = admission.reference
        guard let kind = overrideKind ?? admission.kind else { return nil }
        let wireRange = admission.range
        let begin = wireRange.flatMap { displayOffset(for: $0.begin) } ?? 0
        let end = wireRange.flatMap { displayOffset(for: $0.end) } ?? 0
        let reference = MessageReferenceStorageItem()
        
        
        reference.conversationType = conversationTypeByMessage(message)
        reference.jid = jid
        reference.owner = owner
        reference.begin = begin
        reference.end = end
        reference.kind_ = kind
        if let messageDate { reference.sentDate = messageDate }
        var metadata: [String: Any] = [:]
        switch reference.kind {
            case .ogp:
                guard let wireRange, let payload = referenceChild(ref, named: "ogp", xmlns: ogpXMLNS),
                      let url = payload.attributeStringValue(forName: "url") else { return nil }
                metadata["url"] = url
                for field in directElementChildren(of: payload) {
                    guard SCEReceivePolicy.matches(field, name: "meta", namespace: ogpXMLNS),
                          let key = field.attributeStringValue(forName: "property"),
                          ChatLinkPreview.fields.contains(key),
                          metadata[key] == nil, let value = field.attributeStringValue(forName: "content"),
                          value.utf8.count <= 4096 else { continue }
                    metadata[key] = value
                }
                guard let preview = ChatLinkPreview(metadata: metadata),
                      let matches = previewLinks[preview.url.absoluteString] else { return nil }
                // Web may emit a placeholder instead of offsets. Never guess between repeated links.
                if wireRange.begin == 0 && wireRange.end == 0 {
                    guard matches.count == 1, let match = matches.first else { return nil }
                    reference.begin = match.location
                    reference.end = NSMaxRange(match)
                } else {
                    guard matches.contains(where: { $0.location == begin && NSMaxRange($0) == end }) else { return nil }
                }
            case .keyboard:
                guard forwardDepth == 0,
                      message.attributeStringValue(forName: "type") == "chat",
                      conversationTypeByMessage(message) == .regular,
                      message.from?.bare == jid,
                      message.to?.bare == owner,
                      keyboardAdmissionIsUnambiguous(admission, among: admissions),
                      let keyboard = BotKeyboardParser.parse(reference: ref),
                      BotKeyboardReferenceAdmission.isValid(keyboard, in: message) else { return nil }
                do {
                    try reference.setBotKeyboard(keyboard)
                    BotKeyboardReferenceAdmission.markValidated(reference)
                    metadata = reference.metadata ?? [:]
                } catch {
                    return nil
                }
            case .forwardContactData:
                guard let card = ForwardContactDataCodec.decode(ref) else { return nil }
                metadata = ForwardContactDataCodec.metadata(for: card)
            case .sticker:
                guard let sticker = ChatStickerWireCodec.decode(ref) else { return nil }
                reference.url = sticker.imageURL.absoluteString
                reference.mimeType = "image"
                reference.isUploaded = true
                metadata = sticker.metadata
            case .voice:
                guard let voice = referenceChild(ref, named: "voice-message", xmlns: "https://xabber.com/protocol/voice-messages"),
                    let fileSharing = referenceChild(voice, named: "file-sharing", xmlns: "https://xabber.com/protocol/files"),
                    let payload = fileSharingPayload(fileSharing) else {
                        return nil
                    }
                let file = payload.file
                let uri = payload.uri
                if let protection = encryptedFileProtection(in: file) {
                    metadata["encryption-key"] = protection.key
                    metadata["iv"] = protection.iv
                }
                let mediaType = referenceChild(file, named: "media-type")?.stringValue ?? ""
                metadata["media-type"] = mediaType
                reference.mimeType = "audio"//MimeIcon(mediaType).value.rawValue
                metadata["name"] = referenceChild(file, named: "name")?.stringValue ?? ""
                metadata["duration"] = referenceChild(file, named: "duration")?.stringValueAsNSInteger() ?? 0
                let isProtectedFile = metadata.keys.contains("encryption-key") || metadata.keys.contains("iv")
                metadata["size"] = isProtectedFile ? protectedFileSize(in: file) : (referenceChild(file, named: "size")?.stringValueAsNSInteger() ?? 0)
                if isProtectedFile {
                    metadata["hash"] = EncryptedAttachmentHashCodec.metadataValue(from: file)
                } else {
                    metadata["hash"] = referenceChild(file, named: "hash")?.stringValue ?? ""
                }
                let pcmRaw = referenceChild(file, named: "meters")?.stringValue ?? ""
                if pcmRaw.isNotEmpty {
                    metadata["pcm"] = pcmRaw
                }
                metadata["uri"] = uri
                reference.url = uri
            case .media:
                guard let fileSharing = referenceChild(ref, named: "file-sharing", xmlns: "https://xabber.com/protocol/files"),
                    let payload = fileSharingPayload(fileSharing) else {
                        return nil
                    }
                let file = payload.file
                let uri = payload.uri
                
                var isEncrypted: Bool = false
                
                if let protection = encryptedFileProtection(in: file) {
                    metadata["encryption-key"] = protection.key
                    metadata["iv"] = protection.iv
                    isEncrypted = true
                }
                
                let mediaType = referenceChild(file, named: "media-type")?.stringValue ?? ""
                metadata["media-type"] = mediaType
                reference.mimeType = MimeIcon(mediaType).value.rawValue
                metadata["name"] = referenceChild(file, named: "name")?.stringValue ?? ""
                metadata["height"] = referenceChild(file, named: "height")?.stringValueAsNSInteger() ?? 0
                metadata["width"] = referenceChild(file, named: "width")?.stringValueAsNSInteger() ?? 0
                if isEncrypted {
                    metadata["size"] = protectedFileSize(in: file)
                } else if let size = childText(file, name: "size").flatMap(Int.init), size >= 0 {
                    metadata["size"] = size
                }
                metadata["desc"] = referenceChild(file, named: "desc")?.stringValue ?? ""
                metadata["duration"] = referenceChild(file, named: "duration")?.stringValueAsNSInteger() ?? 0
                if isEncrypted {
                    metadata["hash"] = EncryptedAttachmentHashCodec.metadataValue(from: file)
                } else {
                    metadata["hash"] = referenceChild(file, named: "hash")?.stringValue ?? ""
                }
                metadata["orientation"] = referenceChild(file, named: "orientation")?.stringValue ?? ""
                metadata["video_duration"] = referenceChild(file, named: "video_duration")?.stringValue ?? ""
                metadata["uri"] = uri
                reference.url = uri
                
                if let messageDate {
                    let conversationType = reference.conversationType
                    let attachment = MessageMediaAttachmentStorageItem()
                    attachment.primary = MessageMediaAttachmentStorageItem.genPrimary(jid: jid, owner: owner, url: uri, messagePrimary: primary)
                    attachment.url_ = uri
                    attachment.jid = jid
                    attachment.owner = owner
                    attachment.conversationType = conversationType
                    attachment.messagePrimary = primary
                    attachment.archiveId = getStanzaId(message, owner: owner)
                    attachment.metadata = metadata
                    switch reference.mimeType {
                        case "image":
                            attachment.kind = .image
                        case "video":
                            attachment.kind = .video
                        case "audio":
                            attachment.kind = .audio
                        default:
                            attachment.kind = .file
                    }
                    attachment.date = messageDate
                    attachment.outgoing = message.from?.bare == owner
                    attachment.filename = referenceChild(file, named: "name")?.stringValue ?? ""
                    attachment.isDownloaded = false
                    attachment.isEncrypted = isEncrypted
                    attachment.sizeBytes = referenceChild(file, named: "size")?.stringValueAsNSInteger() ?? 0
                    attachment.metadata = metadata

                    if let thumb = referenceChild(file, named: "thumbnail", xmlns: "urn:xmpp:thumbs:1")
                        ?? referenceChild(file, named: "thumbnail"),
                       let thumbnailURI = thumb.attributeStringValue(forName: "uri") {
                        if let commaIndex = thumbnailURI.firstIndex(of: ","),
                           thumbnailURI.hasPrefix("data:image/") {
                            let base64String = String(
                                thumbnailURI[thumbnailURI.index(after: commaIndex)...]
                            )
                            attachment.verySmallThumb = base64String
                            if let thumbnailMediaType =
                                MessageMediaThumbnailDataURLPolicy.mediaType(
                                    fromDataURL: thumbnailURI
                                ) ?? thumb.attributeStringValue(forName: "media-type") {
                                metadata["thumbnail-media-type"] = thumbnailMediaType
                            }
                        } else if let remoteThumbnailURI = validatedHTTPThumbnailURI(
                            thumbnailURI
                        ) {
                            metadata["thumbnail-uri"] = remoteThumbnailURI
                        }
                    }
                    attachment.metadata = metadata

                    reference.pendingMediaAttachment = attachment
                }
            case .geoloc:
                guard let geoloc = geolocElement(from: ref),
                      let latitude = validGeolocCoordinate(
                        childText(geoloc, name: "lat"),
                        range: -90.0...90.0
                      ),
                      let longitude = validGeolocCoordinate(
                        childText(geoloc, name: "lon"),
                        range: -180.0...180.0
                      ) else {
                    return nil
                }
                let geoURI = "geo:\(latitude),\(longitude)"
                metadata["lat"] = latitude
                metadata["lon"] = longitude
                metadata["uri"] = childText(geoloc, name: "uri") ?? geoURI
                if let accuracy = validGeolocAccuracy(childText(geoloc, name: "accuracy")) {
                    metadata["accuracy"] = accuracy
                }
                if let text = childText(geoloc, name: "text") {
                    metadata["text"] = text
                }
                if let timestamp = childText(geoloc, name: "timestamp") {
                    metadata["timestamp"] = timestamp
                }
                reference.mimeType = "location"
                reference.url = geoURI
                reference.isUploaded = true
            case .contact:
                guard let contact = contactElement(from: ref),
                      let contactJID = validContactJID(contact.attributeStringValue(forName: "jid")),
                      let entity = validContactEntity(contact.attributeStringValue(forName: "entity")) else {
                    return nil
                }
                metadata["contact_jid"] = contactJID
                if let rawEntity = contact.attributeStringValue(forName: "entity")?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   rawEntity.isNotEmpty {
                    metadata["entity"] = entity.rawValue
                }
                if let nickname = childText(contact, name: "nickname") {
                    metadata["nickname"] = nickname
                }
                if let name = referenceChild(contact, named: "name") {
                    if let given = childText(name, name: "given") {
                        metadata["given"] = given
                    }
                    if let family = childText(name, name: "family") {
                        metadata["family"] = family
                    }
                }
                if let avatar = referenceChild(contact, named: "avatar"),
                   let avatarInfo = referenceChild(avatar, named: "info", xmlns: avatarMetadataXMLNS) {
                    [
                        ("id", "avatar_id"),
                        ("type", "avatar_type"),
                        ("bytes", "avatar_bytes"),
                        ("url", "avatar_url"),
                        ("width", "avatar_width"),
                        ("height", "avatar_height")
                    ].forEach { sourceKey, metadataKey in
                        guard let value = avatarInfo
                            .attributeStringValue(forName: sourceKey)?
                            .trimmingCharacters(in: .whitespacesAndNewlines),
                              value.isNotEmpty else {
                            return
                        }
                        metadata[metadataKey] = value
                    }
                }
                reference.mimeType = "contact"
                reference.url = "xmpp:\(contactJID)"
                reference.isUploaded = true
            case .markup:
                if admission.ambiguousSpoiler {
                    metadata["structure"] = ["spoiler": "1"]
                    metadata["markupLeaves"] = [DDXMLElement(name: "spoiler", xmlns: markupXMLNS).xmlString]
                    break
                }
                var styles: [String] = []
                if admission.permittedFields == nil {
                    styles = ["bold", "underline", "strike", "italic"].filter {
                        referenceChild(ref, named: $0, xmlns: markupXMLNS)?.childCount == 0
                    }
                    if admission.kind != "mention", let uri = referenceChild(ref, named: "link", xmlns: markupXMLNS)?.stringValue,
                       !uri.hasPrefix("xmpp:"), !uri.isEmpty {
                        styles.append("uri")
                        metadata["uri"] = uri
                        reference.url = uri
                    }
                }
                // Keep inert markup leaves even when this version has no renderer for them.
                let extra = directElementChildren(of: ref).filter { child in
                    guard let name = child.localName, !["bold", "italic", "underline", "strike", "link", "mention", "quote"].contains(name),
                          SCEReceivePolicy.matches(child, name: name, namespace: markupXMLNS),
                          child.childCount == 0 else { return false }
                    return admission.permittedFields.map { $0[name] != nil } ?? true
                }
                if !extra.isEmpty {
                    metadata["structureVersion"] = 2
                    metadata["markupLeaves"] = extra.map { $0.xmlString }
                    metadata["structure"] = MessageMarkup.fields(for: extra)
                }
                if styles.isNotEmpty || !extra.isEmpty {
                    metadata["styles"] = styles
                } else {
                    return nil
                }
            case .mention:
                let mentionElement = referenceChild(ref, named: "mention", xmlns: "https://xabber.com/protocol/markup")
                let legacyLink = referenceChild(ref, named: "link", xmlns: "https://xabber.com/protocol/markup")
                guard let uri = mentionElement?.stringValue ?? legacyLink?.stringValue, uri.starts(with: "xmpp:") else {
                    return nil
                }
                metadata["uri"] = uri
                reference.url = uri
                if let node = mentionElement?.attributeStringValue(forName: "node"), node.isNotEmpty {
                    metadata["node"] = node
                }
                if let memberId = parseMentionMemberId(uri) {
                    metadata["memberId"] = memberId
                }
                if let groupchatJid = parseMentionGroupchat(uri) {
                    metadata["groupchatJid"] = groupchatJid
                }
                let nsBody = parsedDisplayBody
                let bodyNSString = nsBody as NSString
                if reference.end <= bodyNSString.length, reference.begin < reference.end {
                    metadata["nickname"] = bodyNSString.substring(with: reference.range)
                }
            case .quote:
                metadata["marker"] = ">".xmlEscaping(reverse: false)
            case .systemMessage:
                if let system = referenceChild(ref, named: "system-message", xmlns: "https://xabber.com/protocol/system-message"),
                   let timer = referenceChild(system, named: "ephemeral", xmlns: "urn:xmpp:ephemeral:0")?.attributeIntegerValue(forName: "timer") {
                    metadata["ephemeral-timer"] = timer
                }
            case .groupchat:
                return nil
            default: break
        }
        reference.metadata = metadata
//        print("Reference received: ", reference, ref.prettyXMLString ?? "")
        return reference
    }
    
    if let v3User = groupchatUserElement(from: message) {
        let reference = MessageReferenceStorageItem()
        reference.conversationType = conversationTypeByMessage(message)
        reference.jid = jid
        reference.owner = owner
        reference.kind_ = "groupchat"
        if let messageDate { reference.sentDate = messageDate }
        reference.metadata = groupchatMetadata(from: v3User)
        out = [reference]
    }

    for admission in admissions {
        if let parsed = parse(admission) { out.append(parsed) }
        // One XML reference can carry a semantic action and several visual leaves.
        if admission.kind == "quote", admission.permittedFields == nil,
           let mention = parse(admission, as: "mention") { out.append(mention) }
        if admission.kind == "mention" || admission.kind == "quote",
           let markup = parse(admission, as: "markup") { out.append(markup) }
    }
    return out
}

private func parseMentionMemberId(_ uri: String) -> String? {
    guard let query = uri.split(separator: "?", maxSplits: 1).dropFirst().first else { return nil }
    let normalizedQuery = query.replacingOccurrences(of: ";", with: "&")
    return normalizedQuery
        .split(separator: "&")
        .compactMap { component -> String? in
            let parts = component.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0] == "id" else { return nil }
            return parts[1]
        }
        .first
}

private func parseMentionGroupchat(_ uri: String) -> String? {
    guard uri.starts(with: "xmpp:") else { return nil }
    let withoutScheme = String(uri.dropFirst("xmpp:".count))
    return withoutScheme.split(separator: "?", maxSplits: 1).first.map(String.init)
}

extension String {
    public func xmlEscaping(reverse: Bool) -> String {
        var out = self
        let symbols: [(String, String)] = [
            ("<", "&lt;"),
            (">", "&gt;"),
            ("\"", "&quot;"),
            ("'", "&apos;")
        ]
        if !reverse {
            out = out.replacingOccurrences(of: "&", with: "&amp;")
        }
        for (symbol, entity) in symbols {
            out = out.replacingOccurrences(of: reverse ? entity : symbol, with: reverse ? symbol : entity)
        }
        // Decode only one layer: literal `&lt;` text was encoded as `&amp;lt;`
        // and must remain literal after reversing the XML coordinate space.
        if reverse {
            out = out.replacingOccurrences(of: "&amp;", with: "&")
        }
        return out
    }

    fileprivate func prefixThroughUnicodeScalars(_ offset: Int) -> String? {
        let scalars = unicodeScalars
        guard offset >= 0, offset <= scalars.count else { return nil }
        let scalarIndex = scalars.index(scalars.startIndex, offsetBy: offset)
        // Keep the scalar boundary even when it lies inside a Character.
        return String(self[..<scalarIndex])
    }
    
    public func excludeFromBody(_ references: [DDXMLElement], groupchat: DDXMLElement?, forwardDepth: Int = 0) -> String {
        var mutatedReferences: [DDXMLElement] = references
        if let groupchatReference = groupchat {
            mutatedReferences.append(groupchatReference)
        }
        if self.isEmpty { return self }

        return displayBody(
            from: self,
            admissions: admittedMessageReferences(mutatedReferences, in: self, forwardDepth: forwardDepth)
        )
    }
}
