import Foundation
import XMPPFramework

/// A validated, XML-independent snapshot. A caller must validate the range
/// against its selected body before presenting the keyboard.
struct BotKeyboard: Equatable, Codable {
    enum Kind: String, Codable {
        case inline
        case reply
    }

    enum Action: Equatable, Codable {
        case send(String)
        case url(String)
        case command(String)
        case webapp(String)
        case callback(String)
    }

    struct Button: Equatable, Codable {
        let id: String?
        let label: String
        let action: Action
        let documentIndex: Int
    }

    let kind: Kind
    let begin: Int
    let end: Int
    let language: String?
    let oneTime: Bool
    let placeholder: String?
    let rows: [[Button]]
    /// A partial keyboard may be displayed, but its fallback must remain visible.
    let hasRejectedButtons: Bool
}

enum BotKeyboardParser {
    static let namespace = "https://xabber.com/protocol/bot-ui"
    static let referencesNamespace = "https://xabber.com/protocol/references"
    private static let maxRows = 16
    private static let maxButtons = 64
    private static let maxChildren = 256
    private static let maxFieldBytes = 256
    private static let maxDataBytes = 4096

    private struct Ordered<T> {
        let order: Int?
        let index: Int
        let value: T
    }

    static func parse(reference: DDXMLElement) -> BotKeyboard? {
        guard reference.localName == "reference", reference.uri == referencesNamespace,
              reference.attributeStringValue(forName: "type") == "mutable",
              let begin = nonnegative(reference.attributeStringValue(forName: "begin")),
              let end = nonnegative(reference.attributeStringValue(forName: "end")),
              begin <= end else { return nil }

        let payloads = elements(reference)
        guard payloads.count == 1, let payload = payloads.first,
              payload.localName == "keyboard", payload.uri == namespace,
              let kind = BotKeyboard.Kind(rawValue: payload.attributeStringValue(forName: "type") ?? "inline")
        else { return nil }

        let children = elements(payload)
        guard children.count <= maxChildren else { return nil }
        let rowElements = children.filter { $0.localName == "row" && $0.uri == namespace }
        guard rowElements.count <= maxRows else { return nil }
        let containers = rowElements.isEmpty ? [payload] : rowElements
        var rows: [Ordered<[BotKeyboard.Button]>] = []
        var seenChildren = children.count
        var seenButtons = 0
        var rejected = false
        var index = 0
        for (rowIndex, container) in containers.enumerated() {
            let allChildren = elements(container)
            if !rowElements.isEmpty { seenChildren += allChildren.count }
            guard seenChildren <= maxChildren else { return nil }
            let buttonElements = allChildren.filter { $0.localName == "button" && $0.uri == namespace }
            if !rowElements.isEmpty && buttonElements.isEmpty { rejected = true }
            seenButtons += buttonElements.count
            guard seenButtons <= maxButtons else { return nil }
            var buttons: [Ordered<BotKeyboard.Button>] = []
            for element in buttonElements {
                defer { index += 1 }
                guard let button = parseButton(element, kind: kind, index: index) else {
                    rejected = true
                    continue
                }
                buttons.append(Ordered(order: nonnegative(element.attributeStringValue(forName: "order")),
                                       index: index, value: button))
            }
            rows.append(Ordered(order: nonnegative(container.attributeStringValue(forName: "order")),
                                index: rowIndex, value: sort(buttons)))
        }
        var sortedRows = rowElements.isEmpty ? rows.map(\.value) : sort(rows)
        let callbackIDs = sortedRows.flatMap { $0 }.compactMap { button -> String? in
            guard case .callback = button.action else { return nil }
            return button.id
        }
        let duplicateIDs = Set(callbackIDs.filter { id in callbackIDs.filter { $0 == id }.count > 1 })
        if !duplicateIDs.isEmpty {
            rejected = true
            sortedRows = sortedRows.map { row in
                row.filter { button in
                    guard case .callback = button.action, let id = button.id else { return true }
                    return !duplicateIDs.contains(id)
                }
            }
        }
        sortedRows.removeAll { $0.isEmpty }
        if rowElements.isEmpty, let buttons = sortedRows.first {
            let requestedColumns = nonnegative(payload.attributeStringValue(forName: "columns")) ?? 1
            let columns = requestedColumns > 0 && requestedColumns <= 8 ? requestedColumns : 1
            sortedRows = stride(from: 0, to: buttons.count, by: columns).map {
                Array(buttons[$0..<min($0 + columns, buttons.count)])
            }
        }
        guard !sortedRows.isEmpty else { return nil }
        let placeholder = payload.attributeStringValue(forName: "placeholder")
        guard placeholder.map({ $0.utf8.count <= maxFieldBytes }) ?? true else { return nil }
        return BotKeyboard(kind: kind, begin: begin, end: end,
                           language: reference.attributeStringValue(forName: "xml:lang"),
                           oneTime: kind == .reply && payload.attributeStringValue(forName: "one-time") == "true",
                           placeholder: kind == .reply ? placeholder : nil,
                           rows: sortedRows, hasRejectedButtons: rejected)
    }

    private static func parseButton(_ element: DDXMLElement, kind: BotKeyboard.Kind, index: Int) -> BotKeyboard.Button? {
        guard let type = element.attributeStringValue(forName: "type"),
              let label = element.attributeStringValue(forName: "label"),
              !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              label.utf8.count <= maxFieldBytes,
              let data = element.attributeStringValue(forName: "data"), !data.isEmpty,
              data.utf8.count <= maxDataBytes else { return nil }
        let id = element.attributeStringValue(forName: "id")
        guard id.map({ !$0.isEmpty && $0.utf8.count <= maxFieldBytes }) ?? true else { return nil }
        let action: BotKeyboard.Action
        switch type {
        case "send": action = .send(data)
        case "url" where kind == .inline:
            guard let components = URLComponents(string: data),
                  components.scheme?.lowercased() == "https",
                  let host = components.host, !host.isEmpty,
                  components.user == nil, components.password == nil,
                  data.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            action = .url(data)
        case "command", "webapp" where kind == .inline:
            guard validCommand(data) else { return nil }
            action = type == "command" ? .command(data) : .webapp(data)
        case "callback" where kind == .inline: action = .callback(data)
        default: return nil
        }
        guard kind == .inline || type == "send" else { return nil }
        return BotKeyboard.Button(id: id, label: label, action: action, documentIndex: index)
    }

    private static func validCommand(_ data: String) -> Bool {
        guard data.hasPrefix("/"), !data.hasPrefix("//") else { return false }
        let rest = data.dropFirst()
        guard let first = rest.unicodeScalars.first,
              !CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains(first) else { return false }
        let node = rest.prefix { !$0.isWhitespace }
        return !node.isEmpty && node.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    private static func nonnegative(_ value: String?) -> Int? {
        guard let value, !value.isEmpty,
              value.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
              let number = Int(value) else { return nil }
        return number
    }

    private static func elements(_ parent: DDXMLElement) -> [DDXMLElement] {
        parent.children?.compactMap { $0 as? DDXMLElement } ?? []
    }

    private static func sort<T>(_ values: [Ordered<T>]) -> [T] {
        values.sorted {
            switch ($0.order, $1.order) {
            case let (a?, b?): return a == b ? $0.index < $1.index : a < b
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return $0.index < $1.index
            }
        }.map(\.value)
    }
}
