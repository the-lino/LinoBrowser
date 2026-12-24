import Foundation

enum UserscriptRunAt: String, Codable, Sendable, Equatable {
    case documentStart = "document-start"
    case documentEnd = "document-end"
    case documentIdle = "document-idle"

    init(rawDirective: String) {
        switch rawDirective.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "document-start":
            self = .documentStart
        case "document-idle":
            self = .documentIdle
        default:
            self = .documentEnd
        }
    }
}

struct UserscriptMetadata: Codable, Equatable, Sendable {
    var name: String
    var namespace: String?
    var version: String
    var description: String?
    var author: String?
    var iconURL: String?
    var downloadURL: String?
    var updateURL: String?
    var matches: [String]
    var includes: [String]
    var excludes: [String]
    var runAt: UserscriptRunAt
    var grants: [String]
    var requires: [String]
    var connects: [String]
    var noFrames: Bool
    var injectInto: String?

    var isGrantNoneOnly: Bool {
        let normalized = grants
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        return !normalized.isEmpty && normalized.allSatisfy { $0 == "none" }
    }

    var allMatchPatterns: [String] {
        matches + includes
    }

    var matchDomainsSummary: String {
        let patterns = allMatchPatterns
        if patterns.isEmpty {
            return L10n.string("No sites matched")
        }
        if patterns.contains(where: { $0 == "*://*/*" || $0 == "<all_urls>" || $0 == "*" || $0 == "http*://*/*" }) {
            return L10n.string("All websites")
        }
        var hosts: [String] = []
        var seen = Set<String>()
        for pattern in patterns {
            let label = Self.shortHostLabel(for: pattern)
            if !label.isEmpty, seen.insert(label).inserted {
                hosts.append(label)
            }
            if hosts.count >= 3 { break }
        }
        if hosts.isEmpty {
            return patterns.prefix(2).joined(separator: ", ")
        }
        let suffix = patterns.count > hosts.count ? " +\(patterns.count - hosts.count)" : ""
        return hosts.joined(separator: ", ") + suffix
    }

    private static func shortHostLabel(for pattern: String) -> String {
        var trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if let schemeRange = trimmed.range(of: "://") {
            trimmed = String(trimmed[schemeRange.upperBound...])
        }
        if let slashIndex = trimmed.firstIndex(of: "/") {
            trimmed = String(trimmed[..<slashIndex])
        }
        if trimmed.hasPrefix("*.") {
            trimmed = String(trimmed.dropFirst(2))
        }
        return trimmed
    }
}

struct UserscriptRecord: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var sourceFileName: String
    var sourceURL: String?
    var installedAt: Date
    var updatedAt: Date
    var metadata: UserscriptMetadata
    var enabledSpaceIDs: Set<UUID>

    func isEnabled(in spaceID: UUID) -> Bool {
        enabledSpaceIDs.contains(spaceID)
    }
}

struct UserscriptInstallDraft: Identifiable, Sendable {
    let id = UUID()
    let source: String
    let sourceURL: String?
    let suggestedFileName: String
    let metadata: UserscriptMetadata
    let prefetchedRequires: [String: String]
    let failedRequires: [String]
}

struct UserscriptMenuCommand: Identifiable, Equatable, Sendable {
    let scriptID: UUID
    let scriptName: String
    let commandID: String
    let caption: String

    var id: String {
        "\(scriptID.uuidString):\(commandID)"
    }
}

enum UserscriptJSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([UserscriptJSONValue])
    case object([String: UserscriptJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let intVal = try? container.decode(Int64.self) {
            self = .int(intVal)
        } else if let doubleVal = try? container.decode(Double.self) {
            self = .double(doubleVal)
        } else if let stringVal = try? container.decode(String.self) {
            self = .string(stringVal)
        } else if let arrayVal = try? container.decode([UserscriptJSONValue].self) {
            self = .array(arrayVal)
        } else if let objectVal = try? container.decode([String: UserscriptJSONValue].self) {
            self = .object(objectVal)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let v):
            try container.encode(v)
        case .int(let v):
            try container.encode(v)
        case .double(let v):
            try container.encode(v)
        case .string(let v):
            try container.encode(v)
        case .array(let v):
            try container.encode(v)
        case .object(let v):
            try container.encode(v)
        }
    }

    func toFoundationObject() -> Any {
        switch self {
        case .null:
            return NSNull()
        case .bool(let v):
            return v
        case .int(let v):
            return v
        case .double(let v):
            return v
        case .string(let v):
            return v
        case .array(let v):
            return v.map { $0.toFoundationObject() }
        case .object(let v):
            return v.mapValues { $0.toFoundationObject() }
        }
    }

    static func fromFoundationObject(_ any: Any?) -> UserscriptJSONValue {
        guard let any, !(any is NSNull) else { return .null }
        if let num = any as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            let objCType = String(cString: num.objCType)
            if objCType == "f" || objCType == "d" {
                let d = num.doubleValue
                if d.isFinite, d.rounded(.towardZero) == d,
                   d >= Double(Int64.min), d < Double(Int64.max)
                {
                    return .int(Int64(d))
                }
                return .double(d)
            }
            return .int(num.int64Value)
        }
        if let str = any as? String {
            return .string(str)
        }
        if let arr = any as? [Any] {
            return .array(arr.map { fromFoundationObject($0) })
        }
        if let dict = any as? [String: Any] {
            return .object(dict.mapValues { fromFoundationObject($0) })
        }
        return .string(String(describing: any))
    }
}

extension Notification.Name {
    static let userscriptsDidChange = Notification.Name("lino.userscriptsDidChange")
    static let userscriptStorageDidChange = Notification.Name("lino.userscriptStorageDidChange")
}
