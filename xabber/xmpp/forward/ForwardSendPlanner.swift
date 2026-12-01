import Foundation
import XMPPFramework
import RealmSwift

enum ForwardPreparationError: Error, Equatable {
    case missingSource(String)
    case foreignOwner(String)
    case malformedSource(String)
    case unavailablePlaintext(String)
    case maximumDepth
    case oversizedContent
}

/// Older local stanzas may retain an undeclared `default:lang` attribute.
/// XML's language attribute has the reserved `xml` prefix; repair only the
/// unbound legacy spelling, leaving text and bound extension attributes alone.
enum ForwardStanzaCompatibility {
    static func detachedElement(xml: String) throws -> DDXMLElement {
        let document = try DDXMLDocument(xmlString: xml, options: 0)
        guard let root = document.rootElement(), let copy = root.copy() as? DDXMLElement else {
            throw ForwardPreparationError.malformedSource("XML")
        }
        return copy
    }

    static func message(xml: String) throws -> XMPPMessage {
        XMPPMessage(from: try detachedElement(xml: xml))
    }

    static func normalizeUnboundLanguage(in element: DDXMLElement) {
        if let attribute = element.attribute(forName: "default:lang"),
           attribute.uri?.isEmpty != false {
            let language = attribute.stringValue
            element.removeAttribute(forName: "default:lang")
            if element.attribute(forName: "xml:lang") == nil, let language {
                element.addAttribute(withName: "xml:lang", stringValue: language)
            }
        }
        (element.children ?? []).compactMap { $0 as? DDXMLElement }.forEach {
            normalizeUnboundLanguage(in: $0)
        }
    }
}

/// XML is captured at selection/admission time. Accessors return new trees so
/// neither a Realm update nor a caller mutating a parsed tree changes a retry.
struct ForwardSourceSnapshot {
    private let xml: String
    let date: Date?
    let selectionID: String
    let attributionCard: ForwardContactCard?
    let ownerCard: ForwardContactCard?

    init(message: XMPPMessage, date: Date?, selectionID: String,
         attributionCard: ForwardContactCard? = nil, ownerCard: ForwardContactCard? = nil) {
        let snapshot = message.copy() as! XMPPMessage
        ForwardStanzaCompatibility.normalizeUnboundLanguage(in: snapshot)
        xml = snapshot.xmlString
        self.date = date
        self.selectionID = selectionID
        self.attributionCard = attributionCard
        self.ownerCard = ownerCard
    }

    var message: XMPPMessage {
        // Captured XML came from an XML tree; it is never user-entered XML.
        let document = try! DDXMLDocument(xmlString: xml, options: 0)
        return XMPPMessage(from: document.rootElement()!)
    }
}

enum ForwardSendIntent { case forward, reply }

struct ForwardSendOptions {
    var hideComments: Bool
    var hideSender: Bool

    init(hideComments: Bool = false, hideSender: Bool = false) {
        self.hideComments = hideComments
        self.hideSender = hideSender
    }
}

struct ForwardPreparedUnit {
    enum Kind { case forwardEnvelope, plain }
    let body: String
    let kind: Kind
    /// True only when this carrier contains content belonging to a selected
    /// message at its current level, rather than a donated inner forward.
    let containsSelectedOwnContent: Bool
    private let referenceXML: [String]

    init(body: String, refs: [DDXMLElement], kind: Kind, containsSelectedOwnContent: Bool = false) {
        self.body = body
        self.kind = kind
        self.containsSelectedOwnContent = containsSelectedOwnContent
        referenceXML = refs.map(\.xmlString)
    }

    var refs: [DDXMLElement] {
        referenceXML.map {
            let root = try! DDXMLDocument(xmlString: $0, options: 0).rootElement()!
            // KissXML's detach mishandles the reserved xml namespace in nested
            // xml:lang attributes; a deep copy also owns its namespaces.
            return root.copy() as! DDXMLElement
        }
    }

    func appendContent(to message: XMPPMessage) {
        let bodyElement = DDXMLElement(name: "body", xmlns: "jabber:client")
        bodyElement.stringValue = body
        message.addChild(bodyElement)
        refs.forEach(message.addChild)
    }

    /// Includes the serialized body element and escaped XML, not String.count.
    var serializedByteCount: Int {
        let element = DDXMLElement(name: "body", xmlns: "jabber:client")
        element.stringValue = body
        return element.xmlString.utf8.count + referenceXML.reduce(0) { $0 + $1.utf8.count }
    }
}

/// Pure content planning. Transport IDs, encryption, queue admission and upload
/// belong to the common sender and are applied to every resulting carrier.
enum ForwardSendPlanner {
    static let contentByteLimit = 32_768
    private static let referencesNS = "https://xabber.com/protocol/references"
    private static let forwardNS = "urn:xmpp:forward:0"
    private static let groupsNS = "https://xabber.com/protocol/groups"
    private static let independentContentKinds: Set<String> = [
        "media", "voice", "geoloc", "contact", "sticker", "system-message"
    ]

    private struct Entry {
        let message: XMPPMessage
        let date: Date?
        let card: ForwardContactCard?
    }

    private struct Envelope {
        var entries: [Entry]
        var cards: [DDXMLElement]
    }

    private struct Decomposition {
        var donated: [Envelope] = []
        var own: Entry?
    }

    static func plan(sources: [ForwardSourceSnapshot], comment: String,
                     intent: ForwardSendIntent = .forward,
                     options: ForwardSendOptions = .init(),
                     byteBudget: Int = contentByteLimit) throws -> [ForwardPreparedUnit] {
        guard byteBudget > 0 else { throw ForwardPreparationError.oversizedContent }
        var donated: [Envelope] = []
        var own: [Entry] = []
        for source in orderedSources(sources) {
            let parts = try decompose(source.message, date: source.date,
                                      card: source.attributionCard,
                                      ownerCard: source.ownerCard,
                                      options: options, depth: 0,
                                      selectionID: source.selectionID)
            donated += parts.donated
            if let entry = parts.own { own.append(entry) }
        }

        if options.hideSender {
            let flattened = (donated.flatMap(\.entries) + own).enumerated().sorted {
                let left = $0.element.date ?? .distantPast
                let right = $1.element.date ?? .distantPast
                return left == right ? $0.offset < $1.offset : left < right
            }.map(\.element)
            var units = flattened.map(plainUnit)
            if !comment.isEmpty { units.append(ForwardPreparedUnit(body: comment, refs: [], kind: .plain)) }
            guard units.allSatisfy({ $0.serializedByteCount <= byteBudget }) else {
                throw ForwardPreparationError.oversizedContent
            }
            return units
        }

        // Reply and Forward differ in composer intent, not packet construction.
        // Decide comment placement before splitting the donated envelopes.
        let donatedEntryCount = donated.reduce(0) { $0 + $1.entries.count }
        let commentOnSingleDonation = own.isEmpty && donatedEntryCount == 1
        var units: [ForwardPreparedUnit] = []
        for envelope in donated {
            units += try split(entries: envelope.entries, cards: envelope.cards,
                               comment: commentOnSingleDonation ? comment : "",
                               budget: byteBudget, containsSelectedOwnContent: false)
        }
        if own.isEmpty {
            if !commentOnSingleDonation { units += try plainComment(comment, budget: byteBudget) }
            return units
        }
        units += try split(entries: own, cards: [], comment: comment,
                           budget: byteBudget, containsSelectedOwnContent: true)
        return units
    }

    /// Saved preserves each selected source as one carrier, even when that
    /// source itself contains forwards and separately authored content.
    static func planSaved(sources: [ForwardSourceSnapshot],
                          byteBudget: Int = contentByteLimit) throws -> [ForwardPreparedUnit] {
        guard byteBudget > 0 else { throw ForwardPreparationError.oversizedContent }
        return try orderedSources(sources).map { source in
            let parts = try decompose(source.message, date: source.date, card: source.attributionCard,
                                      ownerCard: source.ownerCard,
                                      options: .init(), depth: 0, selectionID: source.selectionID)
            let entries = parts.donated.flatMap(\.entries) + (parts.own.map { [$0] } ?? [])
            guard !entries.isEmpty else { throw ForwardPreparationError.malformedSource(source.selectionID) }
            let unit = serialize(entries: entries, cards: parts.donated.flatMap(\.cards), comment: "")
            guard unit.serializedByteCount <= byteBudget else { throw ForwardPreparationError.oversizedContent }
            return unit
        }
    }

    private static func orderedSources(_ sources: [ForwardSourceSnapshot]) -> [ForwardSourceSnapshot] {
        sources.enumerated().sorted {
            let left = $0.element.date ?? .distantPast
            let right = $1.element.date ?? .distantPast
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
    }

    private static func split(entries: [Entry], cards: [DDXMLElement], comment: String,
                              budget: Int, containsSelectedOwnContent: Bool) throws -> [ForwardPreparedUnit] {
        var chunks: [[Entry]] = []
        var chunk: [Entry] = []
        for entry in entries {
            let candidate = serialize(entries: chunk + [entry], cards: cards, comment: "")
            if candidate.serializedByteCount <= budget {
                chunk.append(entry)
            } else {
                guard !chunk.isEmpty else { throw ForwardPreparationError.oversizedContent }
                chunks.append(chunk)
                chunk = [entry]
                guard serialize(entries: chunk, cards: cards, comment: "").serializedByteCount <= budget else {
                    throw ForwardPreparationError.oversizedContent
                }
            }
        }
        if !chunk.isEmpty { chunks.append(chunk) }
        // Move entries to a final chunk when reserving the new comment requires
        // it. A single entry plus its comment remains an indivisible new unit.
        if !comment.isEmpty {
            while let last = chunks.last,
                  serialize(entries: last, cards: cards, comment: comment).serializedByteCount > budget {
                guard last.count > 1 else { throw ForwardPreparationError.oversizedContent }
                let final = [last.last!]
                chunks[chunks.count - 1] = Array(last.dropLast())
                chunks.append(final)
            }
        }
        return chunks.enumerated().map { index, entries in
            serialize(entries: entries, cards: cards, comment: index == chunks.count - 1 ? comment : "",
                      containsSelectedOwnContent: containsSelectedOwnContent)
        }
    }

    private static func plainComment(_ comment: String, budget: Int) throws -> [ForwardPreparedUnit] {
        guard !comment.isEmpty else { return [] }
        let unit = ForwardPreparedUnit(body: comment, refs: [], kind: .plain)
        guard unit.serializedByteCount <= budget else { throw ForwardPreparationError.oversizedContent }
        return [unit]
    }

    private static func decompose(_ source: XMPPMessage, date: Date?, card: ForwardContactCard?,
                                  ownerCard: ForwardContactCard?,
                                  options: ForwardSendOptions, depth: Int,
                                  selectionID: String) throws -> Decomposition {
        guard depth < inlineForwardMaximumDepth else { throw ForwardPreparationError.maximumDepth }
        try validate(source, selectionID: selectionID)
        let forwards = admittedInlineForwardReferences(in: source)
        let canonicalForwardReferences = children(source, "reference", referencesNS).filter {
            !children($0, "forwarded", forwardNS).isEmpty
        }
        guard canonicalForwardReferences.count == forwards.count else {
            // Invalid canonical forwards remain readable on receive. They cannot
            // be wrapped into a new outgoing forward as if flattening succeeded.
            throw ForwardPreparationError.malformedSource(selectionID)
        }
        var result = Decomposition()
        var flat: [Entry] = []
        let parentCards = scopedCards(in: source).map { correctedOwnerCardXML($0, ownerCard: ownerCard) }
        let decodedParentCards = parentCards.compactMap(ForwardContactDataCodec.decode)
        func flush() {
            guard !flat.isEmpty else { return }
            result.donated.append(Envelope(entries: flat, cards: parentCards))
            flat = []
        }
        for reference in forwards {
            guard let forwarded = children(reference, "forwarded", forwardNS).first,
                  let raw = children(forwarded, "message", "jabber:client").first,
                  let payload = inlineForwardPayloadMessage(from: reference) else {
                throw ForwardPreparationError.malformedSource(selectionID)
            }
            let inner = XMPPMessage(from: raw.copy() as! DDXMLElement)
            try validate(inner, selectionID: selectionID)
            let innerCard = ForwardContactDataCodec.matchingCard(
                for: inner.attributeStringValue(forName: "from") ?? "",
                cards: decodedParentCards)
            let parts = try decompose(inner, date: payload.date, card: innerCard,
                                      ownerCard: ownerCard,
                                      options: ForwardSendOptions(hideComments: false, hideSender: options.hideSender),
                                      depth: depth + 1, selectionID: selectionID)
            if !parts.donated.isEmpty {
                flush()
                result.donated += parts.donated
            }
            if let own = parts.own { flat.append(own) }
        }
        flush()

        let ownMessage = try isolateOwnContent(source, excluding: forwards, hideComments: options.hideComments)
        if hasVisibleContent(ownMessage) {
            stripGroupRole(in: ownMessage)
            result.own = Entry(message: ownMessage, date: date,
                               card: correctedOwnerCard(card, for: ownMessage, ownerCard: ownerCard))
        }
        return result
    }

    private static func validate(_ source: XMPPMessage, selectionID: String) throws {
        guard SCEReceivePolicy.matches(source, name: "message", namespace: "jabber:client"),
              let from = source.from?.full, !from.isEmpty,
              let to = source.to?.full, !to.isEmpty,
              children(source, "body", "jabber:client").count <= 1 else {
            throw ForwardPreparationError.malformedSource(selectionID)
        }
        // A forwarded ciphertext does not authorize its plaintext siblings.
        guard !SCEReceivePolicy.hasOMEMO2(source) else {
            throw ForwardPreparationError.unavailablePlaintext(selectionID)
        }
    }

    private static func isolateOwnContent(_ source: XMPPMessage, excluding forwards: [DDXMLElement],
                                         hideComments: Bool) throws -> XMPPMessage {
        let copy = XMPPMessage(from: source.copy() as! DDXMLElement)
        if forwards.isEmpty && !hideComments { return copy }
        let sourceBody = children(source, "body", "jabber:client").first?.stringValue ?? ""
        let escaped = Array(sourceBody.xmlEscaping(reverse: false).unicodeScalars)
        let ranges = forwards.compactMap(range).sorted { $0.lowerBound < $1.lowerBound }
        let sourceRefs = children(source, "reference", referencesNS)
        let forwardIndices = admittedInlineForwardReferenceIndices(in: source)
        let remainingRefs = sourceRefs.enumerated().filter { index, _ in
            !forwardIndices.contains(index)
        }
        let admitted = admittedMessageContentReferenceIndices(in: source)
        for (index, reference) in remainingRefs {
            let hasRange = reference.attribute(forName: "begin") != nil || reference.attribute(forName: "end") != nil
            if hasRange {
                // Sticker references may use 0..0 or UTF-16 placeholder bounds;
                // the shared receive parser admits them independently of text.
                if getReferenceType(reference) == "sticker", admitted.contains(index) { continue }
                guard let bounds = range(reference), bounds.upperBound <= escaped.count else {
                    throw ForwardPreparationError.malformedSource(source.elementID ?? "")
                }
                if ["mutable", "decoration"].contains(reference.attributeStringValue(forName: "type") ?? ""),
                   !admitted.contains(index) {
                    throw ForwardPreparationError.malformedSource(source.elementID ?? "")
                }
            }
        }
        var retainedIndices = Array(escaped.indices).filter { index in
            !ranges.contains(where: { $0.contains(index) })
        }
        if hideComments {
            let mediaRanges = remainingRefs.map(\.element).filter { reference in
                guard let kind = getReferenceType(reference) else { return false }
                return ["media", "voice", "geoloc", "contact"].contains(kind)
            }.compactMap(range)
            retainedIndices = retainedIndices.filter { index in mediaRanges.contains { $0.contains(index) } }
        }
        let retainedSet = Set(retainedIndices)
        let newEscaped = String(String.UnicodeScalarView(retainedIndices.map { escaped[$0] }))
        children(copy, "body", "jabber:client").forEach { $0.detach() }
        let newBody = DDXMLElement(name: "body", xmlns: "jabber:client")
        newBody.stringValue = newEscaped.xmlEscaping(reverse: true)
        copy.addChild(newBody)
        // The removed copies are discarded. Removing them avoids KissXML's
        // detach path, which cannot rebind the reserved xml:lang namespace.
        let referenceIndices = (copy.children ?? []).enumerated().compactMap { index, node -> Int? in
            guard let element = node as? DDXMLElement,
                  SCEReceivePolicy.matches(element, name: "reference", namespace: referencesNS) else { return nil }
            return index
        }
        referenceIndices.reversed().forEach { copy.removeChild(at: UInt($0)) }
        for (index, reference) in remainingRefs {
            let refCopy = reference.copy() as! DDXMLElement
            if let originalRange = range(reference), originalRange.upperBound <= escaped.count {
                let surviving = originalRange.filter { retainedSet.contains($0) }
                let kind = getReferenceType(reference) ?? ""
                let independentEmptyRange = originalRange.isEmpty && admitted.contains(index) &&
                    independentContentKinds.contains(kind)
                if surviving.isEmpty, kind != "sticker", !independentEmptyRange { continue }
                let begin = retainedIndices.filter { $0 < originalRange.lowerBound }.count
                refCopy.removeAttribute(forName: "begin")
                refCopy.removeAttribute(forName: "end")
                refCopy.addAttribute(withName: "begin", integerValue: begin)
                refCopy.addAttribute(withName: "end", integerValue: begin + surviving.count)
            } else if getReferenceType(reference) == "sticker" {
                refCopy.removeAttribute(forName: "begin")
                refCopy.removeAttribute(forName: "end")
                refCopy.addAttribute(withName: "begin", integerValue: 0)
                refCopy.addAttribute(withName: "end", integerValue: 0)
            }
            copy.addChild(refCopy)
        }
        return copy
    }

    private static func hasVisibleContent(_ message: XMPPMessage) -> Bool {
        let body = children(message, "body", "jabber:client").first?.stringValue ?? ""
        if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return hasIndependentContentReference(in: message)
    }

    /// A pure Saved wrapper cannot discard independent media that has no text
    /// outside the forwarded range, such as a sticker with placeholder bounds.
    static func hasIndependentContentReference(in message: XMPPMessage) -> Bool {
        let admitted = admittedMessageContentReferenceIndices(in: message)
        return children(message, "reference", referencesNS).enumerated().contains { index, reference in
            admitted.contains(index) &&
                independentContentKinds.contains(getReferenceType(reference) ?? "")
        }
    }

    private static func plainUnit(_ entry: Entry) -> ForwardPreparedUnit {
        let body = children(entry.message, "body", "jabber:client").first?.stringValue ?? ""
        let refs = children(entry.message, "reference", referencesNS).filter {
            guard let kind = getReferenceType($0) else { return false }
            return ["media", "voice", "geoloc", "contact", "markup", "sticker", "system-message"].contains(kind)
        }
        return ForwardPreparedUnit(body: body, refs: refs, kind: .plain)
    }

    private static func serialize(entries: [Entry], cards: [DDXMLElement], comment: String,
                                  containsSelectedOwnContent: Bool = false) -> ForwardPreparedUnit {
        var body = ""
        var refs: [DDXMLElement] = []
        var offset = 0
        for entry in entries {
            let original = entry.message.copy() as! DDXMLElement
            stripGroupRole(in: original)
            let quote = fallback(for: entry)
            let reference = DDXMLElement(name: "reference", xmlns: referencesNS)
            reference.addAttribute(withName: "type", stringValue: "mutable")
            reference.addAttribute(withName: "begin", integerValue: offset)
            offset += quote.xmlEscaping(reverse: false).unicodeScalars.count
            reference.addAttribute(withName: "end", integerValue: offset)
            let forwarded = DDXMLElement(name: "forwarded", xmlns: forwardNS)
            if let date = entry.date {
                let delay = DDXMLElement(name: "delay", xmlns: "urn:xmpp:delay")
                delay.addAttribute(withName: "stamp", stringValue: date.XMPPFormattedDate)
                forwarded.addChild(delay)
            }
            forwarded.addChild(original)
            reference.addChild(forwarded)
            refs.append(reference)
            body += quote
        }
        body += comment
        var allCards = cards
        allCards += entries.compactMap(\.card).map(ForwardContactDataCodec.encode)
        // Keep full supplied xCard XML (including unknown properties), but reject
        // conflicting identity assertions exactly like the receive codec.
        let holder = XMPPMessage(messageType: .chat, to: nil, elementID: nil, child: nil)
        allCards.forEach { holder.addChild($0.copy() as! DDXMLElement) }
        let accepted = ForwardContactDataCodec.cards(in: holder)
        let entryJIDs = Set(entries.compactMap { $0.message.from?.bare })
        var included = Set<String>()
        for rawCard in allCards {
            guard let card = ForwardContactDataCodec.decode(rawCard), accepted.contains(card),
                  entryJIDs.contains(card.jid), included.insert(card.jid).inserted else { continue }
            refs.append(rawCard.copy() as! DDXMLElement)
        }
        return ForwardPreparedUnit(body: body, refs: refs, kind: .forwardEnvelope,
                                   containsSelectedOwnContent: containsSelectedOwnContent)
    }

    private static func fallback(for entry: Entry) -> String {
        let from = entry.card?.name ?? entry.message.from?.bare ?? ""
        let date = entry.date.map { "[\($0.XMPPFormattedDate)] " } ?? ""
        let text = children(entry.message, "body", "jabber:client").first?.stringValue ?? ""
        return (date + from + ":\n" + text).components(separatedBy: "\n")
            .map { "> " + $0 }.joined(separator: "\n") + "\n"
    }

    private static func scopedCards(in message: XMPPMessage) -> [DDXMLElement] {
        let accepted = ForwardContactDataCodec.cards(in: message)
        return children(message, "reference", referencesNS).filter {
            guard let card = ForwardContactDataCodec.decode($0) else { return false }
            return accepted.contains(card)
        }
    }

    private static func correctedOwnerCard(_ card: ForwardContactCard?, for message: XMPPMessage,
                                           ownerCard: ForwardContactCard?) -> ForwardContactCard? {
        guard let ownerCard, let from = message.from?.bare, from == ownerCard.jid else { return card }
        guard let card, card.jid == ownerCard.jid, card.kind == .individual else { return ownerCard }
        return ForwardContactCard(jid: card.jid, name: ownerCard.name, nickname: nil,
                                  kind: .individual, privacy: nil, avatarURI: card.avatarURI)
    }

    /// Retain the supplied xCard's unknown properties and avatar while fixing
    /// the current account's name; the underlying forwarded stanza is untouched.
    private static func correctedOwnerCardXML(_ raw: DDXMLElement, ownerCard: ForwardContactCard?) -> DDXMLElement {
        guard let ownerCard, let card = ForwardContactDataCodec.decode(raw),
              card.jid == ownerCard.jid, card.kind == .individual else { return raw }
        let copy = raw.copy() as! DDXMLElement
        let ns = ForwardContactDataCodec.vcardXMLNS
        guard let vcard = children(copy, "vcard", ns).first,
              let fn = children(vcard, "fn", ns).first,
              let name = children(fn, "text", ns).first else { return raw }
        name.stringValue = ownerCard.name
        children(vcard, "nickname", ns).forEach { $0.detach() }
        return copy
    }

    private static func stripGroupRole(in message: DDXMLElement) {
        var users = children(message, "x", groupsNS).flatMap { children($0, "user", groupsNS) }
        users += children(message, "reference", referencesNS).flatMap { children($0, "user", groupsNS) }
        users.forEach { children($0, "role", groupsNS).forEach { $0.detach() } }
    }

    private static func range(_ reference: DDXMLElement) -> Range<Int>? {
        guard let begin = Int(reference.attributeStringValue(forName: "begin") ?? ""),
              let end = Int(reference.attributeStringValue(forName: "end") ?? ""),
              begin >= 0, end >= begin else { return nil }
        return begin..<end
    }

    private static func children(_ element: DDXMLElement, _ name: String, _ namespace: String) -> [DDXMLElement] {
        SCEReceivePolicy.children(of: element, named: name, xmlns: namespace)
    }
}

enum ForwardSourceLoader {
    static func load(ids: [String], owner: String, realm: Realm) throws -> [ForwardSourceSnapshot] {
        let ownerCard = ForwardOwnerIdentity.card(owner: owner, realm: realm)
        return try ids.map { primary in
            let row = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary)
            guard let raw = realm.object(ofType: MessageStanzaStorageItem.self,
                                         forPrimaryKey: [primary, "stanza"].prp()) else {
                throw ForwardPreparationError.missingSource(primary)
            }
            guard raw.owner == owner, row == nil || row?.owner == owner else {
                throw ForwardPreparationError.foreignOwner(primary)
            }
            guard let document = try? DDXMLDocument(xmlString: raw.stanza, options: 0),
                  let root = document.rootElement(), root.localName == "message" else {
                throw ForwardPreparationError.malformedSource(primary)
            }
            let message = XMPPMessage(from: root)
            if SCEReceivePolicy.hasOMEMO2(message) {
                guard row?.canForwardAuthenticatedPlaintext(stanzaXML: raw.stanza, owner: owner) == true else {
                    throw ForwardPreparationError.unavailablePlaintext(primary)
                }
                // Reconstruction retains the verified outer ciphertext first.
                // Remove only that transport wrapper from the snapshot; any
                // encrypted child supplied by the peer remains unavailable.
                SCEReceivePolicy.children(of: message, named: "encrypted", xmlns: SCEReceivePolicy.omemo).first?.detach()
                SCEReceivePolicy.children(of: message, named: "encryption", xmlns: "urn:xmpp:eme:0")
                    .filter { $0.attributeStringValue(forName: "namespace") == SCEReceivePolicy.omemo }
                    .forEach { $0.detach() }
            }
            // Old locally generated outgoing XML omitted the stream's implicit
            // namespace/from. Restore only what this owner-scoped local row knows.
            if (message.uri ?? "").isEmpty { message.setXmlns("jabber:client") }
            if row?.outgoing == true, message.attribute(forName: "from") == nil {
                message.addAttribute(withName: "from", stringValue: owner)
            }
            if let row, row.outgoing, message.attribute(forName: "to") == nil {
                message.addAttribute(withName: "to", stringValue: row.opponent)
            }
            // A Saved service wrapper has one canonical, admitted forward and
            // no own content. Rejected payloads must remain for planner validation.
            let references = admittedInlineForwardReferences(in: message)
            let canonicalForwardReferenceCount = SCEReceivePolicy.children(
                of: message, named: "reference", xmlns: "https://xabber.com/protocol/references"
            ).filter {
                !SCEReceivePolicy.children(of: $0, named: "forwarded", xmlns: "urn:xmpp:forward:0").isEmpty
            }.count
            if let row, row.conversationType == .saved,
               [message.from?.bare, message.to?.bare].contains(row.opponent),
               canonicalForwardReferenceCount == 1, references.count == 1,
               !ForwardSendPlanner.hasIndependentContentReference(in: message),
               message.body?.xmlEscaping(reverse: false)
                .excludeFromBody(references, groupchat: nil).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true,
               let payload = inlineForwardPayloadMessage(from: references[0]) {
                return ForwardSourceSnapshot(message: payload.message, date: payload.date,
                                             selectionID: primary,
                                             attributionCard: ForwardContactDataCodec.matchingCard(
                                                for: payload.message.from?.bare ?? "",
                                                cards: ForwardContactDataCodec.cards(in: message)),
                                             ownerCard: ownerCard)
            }
            let carriedCard = ForwardContactDataCodec.matchingCard(
                for: message.from?.bare ?? "", references: row?.references.toArray() ?? [])
            let originalDate: Date? = row?.systemMetadata?["forwardOriginalDateUnknown"] as? Bool == true
                ? nil : (getDeliveryDate(message) ?? row?.sentDate ?? raw.timestamp)
            return ForwardSourceSnapshot(message: message,
                                         date: originalDate,
                                         selectionID: primary,
                                         attributionCard: ForwardOwnerIdentity.matches(message.from?.bare ?? "", owner: owner)
                                            ? ownerCard : (carriedCard ?? localCard(for: message, owner: owner, realm: realm)),
                                         ownerCard: ownerCard)
        }
    }

    private static func localCard(for message: XMPPMessage, owner: String, realm: Realm) -> ForwardContactCard? {
        guard let jid = message.from?.bare, !jid.isEmpty else { return nil }
        let roster = realm.object(ofType: RosterStorageItem.self, forPrimaryKey: [jid, owner].prp())
        if let group = realm.object(ofType: GroupSnapshotStorageItem.self,
                                    forPrimaryKey: GroupStorageKey.groupPrimary(owner: owner, groupJID: jid)),
           group.owner == owner {
            return ForwardContactCard(jid: jid, name: group.name ?? roster?.displayName ?? jid,
                                      nickname: nil, kind: .group,
                                      privacy: group.privacyRaw.flatMap(ForwardContactCard.Privacy.init(rawValue:)),
                                      avatarURI: group.avatarURL)
        }
        let storedProfile = realm.object(ofType: vCardStorageItem.self, forPrimaryKey: jid)
        let vcard = storedProfile?.owner == owner ? storedProfile : nil
        let name = roster?.displayName ?? vcard?.generatedNickname ?? jid
        return ForwardContactCard(jid: jid, name: name, nickname: vcard?.nickname.isEmpty == false ? vcard?.nickname : nil,
                                  kind: groupchatUserElement(from: message) == nil ? .individual : .group,
                                  privacy: nil, avatarURI: roster?.avatarMaxUrl ?? roster?.avatarMinUrl)
    }
}
