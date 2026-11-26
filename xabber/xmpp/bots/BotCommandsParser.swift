import Foundation
import XMPPFramework

/// A complete BOTCMD command snapshot can be persisted without retaining XML nodes.
struct BotCommand: Equatable, Codable {
    struct LocalizedText: Equatable, Codable {
        let languageTag: String?
        let value: String
    }

    let node: String
    let kind: String
    let category: String?
    let names: [LocalizedText]
    let descriptions: [LocalizedText]
    let usages: [LocalizedText]
    let icon: String?

    var isExecutable: Bool { kind == "command" || kind == "webapp" }

    func localizedName(languageTag: String) -> String {
        localized(names, languageTag: languageTag) ?? node
    }

    func localizedDescription(languageTag: String) -> String? {
        localized(descriptions, languageTag: languageTag)
    }

    func localizedUsage(languageTag: String) -> String? {
        localized(usages, languageTag: languageTag)
    }

    private func localized(_ values: [LocalizedText], languageTag: String) -> String? {
        var candidate = Self.normalize(languageTag)
        while !candidate.isEmpty {
            if let match = values.first(where: { $0.languageTag.map(Self.normalize) == candidate }) {
                return match.value
            }
            guard let separator = candidate.lastIndex(of: "-") else { break }
            candidate = String(candidate[..<separator])
        }
        return values.first(where: { $0.languageTag == nil || $0.languageTag?.isEmpty == true })?.value
    }

    private static func normalize(_ tag: String) -> String {
        tag.replacingOccurrences(of: "_", with: "-").lowercased()
    }
}

enum BotCommandsParser {
    static let namespace = "https://xabber.com/protocol/bot-commands"

    /// Returns nil for malformed snapshots so callers can retain the last good value.
    static func parse(_ element: DDXMLElement) -> [BotCommand]? {
        guard element.localName == "commands", element.uri == namespace else { return nil }
        var commands: [BotCommand] = []
        var nodes: Set<String> = []
        for child in directChildren(element, named: "command") {
            guard let node = child.attributeStringValue(forName: "node"),
                  !node.isEmpty, !node.hasPrefix("/"),
                  node.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
                  nodes.insert(node).inserted else { return nil }
            let names = localizedChildren(child, named: "name")
            guard !names.isEmpty else { return nil }
            commands.append(BotCommand(
                node: node,
                kind: child.attributeStringValue(forName: "kind") ?? "command",
                category: child.attributeStringValue(forName: "category"),
                names: names,
                descriptions: localizedChildren(child, named: "description"),
                usages: localizedChildren(child, named: "usage"),
                icon: directChildren(child, named: "icon").first?.stringValue
            ))
        }
        return commands
    }

    private static func directChildren(_ parent: DDXMLElement, named name: String) -> [DDXMLElement] {
        (parent.children?.compactMap { $0 as? DDXMLElement } ?? []).filter {
            $0.localName == name && $0.uri == namespace
        }
    }

    private static func localizedChildren(_ parent: DDXMLElement, named name: String) -> [BotCommand.LocalizedText] {
        directChildren(parent, named: name).compactMap { element in
            guard let value = element.stringValue, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return BotCommand.LocalizedText(languageTag: element.attributeStringValue(forName: "xml:lang"), value: value)
        }
    }
}
