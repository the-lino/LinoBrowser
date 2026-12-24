import Foundation

enum AgentErrorCode: String, Codable, Sendable {
    case spaceRequired = "SPACE_REQUIRED"
    case spaceNotFound = "SPACE_NOT_FOUND"
    case tabNotFound = "TAB_NOT_FOUND"
    case tabLocked = "TAB_LOCKED"
    case frameNotFound = "FRAME_NOT_FOUND"
    case refStale = "REF_STALE"
    case dialogPending = "DIALOG_PENDING"
    case navigationFailed = "NAVIGATION_FAILED"
    case invalidParams = "INVALID_PARAMS"
    case timeout = "TIMEOUT"
    case unauthorized = "UNAUTHORIZED"
    case hostUnavailable = "HOST_UNAVAILABLE"
    case cliOutdated = "CLI_OUTDATED"
    case executionFailed = "EXECUTION_FAILED"
}

struct AgentError: Error, Sendable {
    let code: AgentErrorCode
    let message: String
    let spaces: [AgentSpaceSummary]?
    let pendingDialog: AgentPendingDialog?
    let requiredVersion: String?
    let updateCommand: String?

    init(
        code: AgentErrorCode,
        message: String,
        spaces: [AgentSpaceSummary]? = nil,
        pendingDialog: AgentPendingDialog? = nil,
        requiredVersion: String? = nil,
        updateCommand: String? = nil
    ) {
        self.code = code
        self.message = message
        self.spaces = spaces
        self.pendingDialog = pendingDialog
        self.requiredVersion = requiredVersion
        self.updateCommand = updateCommand
    }

    static func cliOutdated(helperPath: String = AgentCLIContract.bundledHelperPath()) -> AgentError {
        AgentError(
            code: .cliOutdated,
            message: AgentCLIContract.outdatedCLIMessage(helperPath: helperPath),
            requiredVersion: AgentCLIContract.cliVersion,
            updateCommand: AgentCLIContract.updateCommand(helperPath: helperPath)
        )
    }

    func toPayload() -> [String: Any] {
        var dict: [String: Any] = [
            "ok": false,
            "code": code.rawValue,
            "message": message
        ]
        if let requiredVersion {
            dict["required_version"] = requiredVersion
        }
        if let updateCommand {
            dict["update_command"] = updateCommand
        }
        if let spaces {
            dict["spaces"] = spaces.map { space in
                [
                    "id": space.id,
                    "name": space.name,
                    "emoji": space.emoji,
                    "tabs": space.tabCount,
                    "active": space.isActive,
                    "ephemeral": space.isEphemeral
                ] as [String: Any]
            }
        }
        if let pendingDialog {
            dict["pending_dialog"] = pendingDialog.toDictionary()
        }
        return dict
    }
}

/// Strict filesystem allow-list for Agent file writes (`--out`) and file uploads (`<input type="file">`).
/// Canonicalizes all symlinks and strictly restricts access to `/tmp`, `NSTemporaryDirectory()`, and `~/Downloads`.
enum AgentFilePathPolicy {
    static var allowedRoots: [URL] {
        var roots: [URL] = [
            URL(fileURLWithPath: "/tmp", isDirectory: true),
            FileManager.default.temporaryDirectory
        ]
        if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            roots.append(downloads)
        }
        var unique: [URL] = []
        var seen: Set<String> = []
        for root in roots {
            let resolved = root.resolvingSymlinksInPath().standardizedFileURL
            let key = resolved.path
            if seen.insert(key).inserted {
                unique.append(resolved)
            }
        }
        return unique
    }

    static func validateOutputURL(_ rawPath: String) throws -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AgentError(code: .invalidParams, message: "Output path must not be empty.")
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let rawURL = URL(fileURLWithPath: expanded).standardizedFileURL
        let fm = FileManager.default

        // Walk up to the deepest existing ancestor so we can resolve any intermediate symlinks cleanly
        var existingAncestor = rawURL
        var trailingComponents: [String] = []
        while !fm.fileExists(atPath: existingAncestor.path) {
            let last = existingAncestor.lastPathComponent
            let parent = existingAncestor.deletingLastPathComponent()
            if parent.path == existingAncestor.path { break }
            trailingComponents.insert(last, at: 0)
            existingAncestor = parent
        }

        // If target already exists, reject if it is a symlink pointing outside allowed roots or is a directory
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: rawURL.path, isDirectory: &isDir), isDir.boolValue {
            throw AgentError(code: .invalidParams, message: "Output path is a directory: \(rawPath)")
        }

        var canonical = existingAncestor.resolvingSymlinksInPath().standardizedFileURL
        for comp in trailingComponents {
            canonical.appendPathComponent(comp)
        }
        canonical = canonical.standardizedFileURL

        guard isUnderAllowedRoot(canonical) else {
            throw AgentError(
                code: .unauthorized,
                message: "Output path '\(rawPath)' is outside allowed directories (/tmp, temporary directory, ~/Downloads)."
            )
        }

        let parentDir = canonical.deletingLastPathComponent()
        if !fm.fileExists(atPath: parentDir.path) {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }
        return canonical
    }

    static func validateUploadURL(_ rawPath: String) throws -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AgentError(code: .invalidParams, message: "Upload file path must not be empty.")
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let rawURL = URL(fileURLWithPath: expanded)
        let canonical = rawURL.resolvingSymlinksInPath().standardizedFileURL

        guard isUnderAllowedRoot(canonical) else {
            throw AgentError(
                code: .unauthorized,
                message: "Upload path '\(rawPath)' is outside allowed directories (/tmp, temporary directory, ~/Downloads)."
            )
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical.path, isDirectory: &isDir) else {
            throw AgentError(code: .invalidParams, message: "Upload file not found: \(rawPath)")
        }
        guard !isDir.boolValue else {
            throw AgentError(code: .invalidParams, message: "Upload path must be a regular file, not a directory: \(rawPath)")
        }
        return canonical
    }

    private static func isUnderAllowedRoot(_ canonicalURL: URL) -> Bool {
        let candidate = canonicalURL.path
        for root in allowedRoots {
            let rootPath = root.path.hasSuffix("/") ? String(root.path.dropLast()) : root.path
            if candidate == rootPath || candidate.hasPrefix(rootPath + "/") {
                return true
            }
        }
        return false
    }
}

struct AgentSpaceSummary: Codable, Sendable, Equatable {
    let id: String
    let name: String
    let emoji: String
    let tabCount: Int
    let isActive: Bool
    let isEphemeral: Bool
}

struct AgentTabSummary: Codable, Sendable, Equatable {
    let id: String
    let shortID: String
    let title: String
    let url: String
    let spaceID: String
    let isActive: Bool
    let isLoading: Bool
    let isLite: Bool
    let isAgentControlled: Bool
}

struct AgentFrameSummary: Codable, Sendable, Equatable {
    let frameID: String
    let url: String
    let title: String
    let origin: String
    let isMain: Bool

    func toDictionary() -> [String: Any] {
        [
            "frame_id": frameID,
            "url": url,
            "title": title,
            "origin": origin,
            "is_main": isMain
        ]
    }
}

struct AgentPendingDialog: Codable, Sendable, Equatable {
    let id: String
    let kind: String
    let message: String
    let defaultText: String?

    func toDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "id": id,
            "kind": kind,
            "message": message
        ]
        if let defaultText {
            dict["default_text"] = defaultText
        }
        return dict
    }
}

struct AgentCollapsedRegion: Codable, Sendable, Equatable {
    let region: String
    let summary: String
    let scopeHint: String

    init(region: String, summary: String, scopeHint: String) {
        self.region = region
        self.summary = summary
        self.scopeHint = scopeHint
    }

    init?(dictionary: [String: Any]) {
        guard let region = dictionary["region"] as? String,
              let summary = dictionary["summary"] as? String
        else {
            return nil
        }
        self.region = region
        self.summary = summary
        self.scopeHint = dictionary["scopeHint"] as? String ?? region
    }
}

enum AgentSnapshotDetail: String, Codable, Sendable {
    case compact
    case interactive
    case full

    init(raw: String?) {
        switch raw?.lowercased() {
        case "interactive", "i":
            self = .interactive
        case "full", "f":
            self = .full
        default:
            self = .compact
        }
    }

    var defaultMaxNodes: Int {
        switch self {
        case .interactive: return 110
        case .compact: return 150
        case .full: return 260
        }
    }

    var defaultMaxChars: Int {
        switch self {
        case .interactive: return 4000
        case .compact: return 5500
        case .full: return 9000
        }
    }
}

struct AgentSnapshotOptions: Sendable {
    let detail: AgentSnapshotDetail
    let viewportOnly: Bool
    let scope: String?
    let maxDepth: Int?
    let frameID: String?
    let maxNodes: Int
    let maxChars: Int
    let outPath: String?

    init(params: [String: Any]) {
        let detail = AgentSnapshotDetail(raw: params["detail"] as? String)
        self.detail = detail
        self.viewportOnly = (params["viewport"] as? Bool) ?? true
        let rawScope = (params["scope"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.scope = (rawScope?.isEmpty == false) ? rawScope : nil
        self.maxDepth = params["depth"] as? Int
        let rawFrame = (params["frame"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.frameID = (rawFrame?.isEmpty == false) ? rawFrame : nil
        self.maxNodes = max(10, min((params["max_nodes"] as? Int) ?? detail.defaultMaxNodes, 400))
        self.maxChars = max(256, min((params["max_chars"] as? Int) ?? detail.defaultMaxChars, 32_000))
        let rawOut = (params["out"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.outPath = (rawOut?.isEmpty == false) ? rawOut : nil
    }

    func toJSOptions() -> [String: Any] {
        var opts: [String: Any] = [
            "detail": detail.rawValue,
            "viewport": viewportOnly,
            "maxNodes": maxNodes
        ]
        if let scope { opts["scope"] = scope }
        if let maxDepth { opts["maxDepth"] = maxDepth }
        return opts
    }
}

struct AgentReadOptions: Sendable {
    let maxChars: Int
    let offset: Int
    let includeLinks: Bool
    let scope: String?
    let frameID: String?
    let outPath: String?

    init(params: [String: Any]) {
        self.maxChars = max(200, min((params["max_chars"] as? Int) ?? 5000, 32_000))
        self.offset = max(0, (params["offset"] as? Int) ?? 0)
        self.includeLinks = (params["links"] as? Bool) ?? false
        let rawScope = (params["scope"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.scope = (rawScope?.isEmpty == false) ? rawScope : nil
        let rawFrame = (params["frame"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.frameID = (rawFrame?.isEmpty == false) ? rawFrame : nil
        let rawOut = (params["out"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.outPath = (rawOut?.isEmpty == false) ? rawOut : nil
    }

    func toJSOptions() -> [String: Any] {
        var opts: [String: Any] = [
            "maxChars": maxChars,
            "offset": offset,
            "includeLinks": includeLinks
        ]
        if let scope { opts["scope"] = scope }
        return opts
    }
}

struct AgentLogOptions: Sendable {
    let enable: Bool?
    let clear: Bool
    let level: String?
    let kind: String?
    let filter: String?
    let frameID: String?

    init(params: [String: Any]) {
        self.enable = params["enable"] as? Bool
        self.clear = (params["clear"] as? Bool) ?? true
        let rawLevel = (params["level"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.level = (rawLevel?.isEmpty == false) ? rawLevel : nil
        let rawKind = (params["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.kind = (rawKind?.isEmpty == false) ? rawKind : nil
        let rawFilter = (params["filter"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.filter = (rawFilter?.isEmpty == false) ? rawFilter : nil
        let rawFrame = (params["frame"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.frameID = (rawFrame?.isEmpty == false) ? rawFrame : nil
    }
}

struct AgentSnapshotNode: Codable, Sendable, Equatable {
    let ref: String?
    let role: String
    let name: String
    let depth: Int
    let region: String
    let level: Int?
    let type: String?
    let value: String?
    let checked: Bool?
    let disabled: Bool
    let expanded: Bool?
    let selected: Bool?
    let href: String?
    let options: [String]?
    let frameID: String?
    let origin: String?

    var fingerprint: String {
        [
            role,
            name,
            level.map(String.init) ?? "",
            type ?? "",
            value ?? "",
            checked.map { $0 ? "1" : "0" } ?? "",
            disabled ? "1" : "0",
            expanded.map { $0 ? "1" : "0" } ?? "",
            selected.map { $0 ? "1" : "0" } ?? "",
            href ?? "",
            frameID ?? ""
        ].joined(separator: "|")
    }

    init(
        ref: String? = nil,
        role: String,
        name: String = "",
        depth: Int = 0,
        region: String = "main",
        level: Int? = nil,
        type: String? = nil,
        value: String? = nil,
        checked: Bool? = nil,
        disabled: Bool = false,
        expanded: Bool? = nil,
        selected: Bool? = nil,
        href: String? = nil,
        options: [String]? = nil,
        frameID: String? = nil,
        origin: String? = nil
    ) {
        self.ref = ref
        self.role = role
        self.name = name
        self.depth = depth
        self.region = region
        self.level = level
        self.type = type
        self.value = value
        self.checked = checked
        self.disabled = disabled
        self.expanded = expanded
        self.selected = selected
        self.href = href
        self.options = options
        self.frameID = frameID
        self.origin = origin
    }

    init?(dictionary: [String: Any]) {
        guard let role = dictionary["role"] as? String else {
            return nil
        }
        let rawRef = dictionary["ref"] as? String
        self.ref = (rawRef?.isEmpty == false) ? rawRef : nil
        self.role = role
        self.name = dictionary["name"] as? String ?? ""
        self.depth = max(0, (dictionary["depth"] as? Int) ?? 0)
        self.region = dictionary["region"] as? String ?? "main"
        self.level = dictionary["level"] as? Int
        self.type = dictionary["type"] as? String
        self.value = dictionary["value"] as? String
        self.checked = dictionary["checked"] as? Bool
        self.disabled = dictionary["disabled"] as? Bool ?? false
        self.expanded = dictionary["expanded"] as? Bool
        self.selected = dictionary["selected"] as? Bool
        self.href = dictionary["href"] as? String
        self.options = dictionary["options"] as? [String]
        self.frameID = dictionary["frameID"] as? String
        self.origin = dictionary["origin"] as? String
    }

    func withFrameID(_ newFrameID: String?) -> AgentSnapshotNode {
        AgentSnapshotNode(
            ref: ref,
            role: role,
            name: name,
            depth: depth,
            region: region,
            level: level,
            type: type,
            value: value,
            checked: checked,
            disabled: disabled,
            expanded: expanded,
            selected: selected,
            href: href,
            options: options,
            frameID: newFrameID,
            origin: origin
        )
    }
}

struct AgentPageSnapshot: Sendable, Equatable {
    let tabShortID: String
    let activeFrameID: String
    let url: String
    let title: String
    let width: Int
    let height: Int
    let scrollY: Int
    let scrollHeight: Int
    let aboveFoldCount: Int
    let belowFoldCount: Int
    let hasActiveModal: Bool
    let nodes: [AgentSnapshotNode]
    let collapsedRegions: [AgentCollapsedRegion]
    let frames: [AgentFrameSummary]
    let alerts: [String]
    let pendingDialog: AgentPendingDialog?

    init(
        tabShortID: String,
        activeFrameID: String = "main",
        url: String,
        title: String,
        width: Int,
        height: Int,
        scrollY: Int,
        scrollHeight: Int,
        aboveFoldCount: Int = 0,
        belowFoldCount: Int = 0,
        hasActiveModal: Bool = false,
        nodes: [AgentSnapshotNode],
        collapsedRegions: [AgentCollapsedRegion] = [],
        frames: [AgentFrameSummary] = [],
        alerts: [String] = [],
        pendingDialog: AgentPendingDialog? = nil
    ) {
        self.tabShortID = tabShortID
        self.activeFrameID = activeFrameID
        self.url = url
        self.title = title
        self.width = width
        self.height = height
        self.scrollY = scrollY
        self.scrollHeight = scrollHeight
        self.aboveFoldCount = aboveFoldCount
        self.belowFoldCount = belowFoldCount
        self.hasActiveModal = hasActiveModal
        self.nodes = nodes
        self.collapsedRegions = collapsedRegions
        self.frames = frames
        self.alerts = alerts
        self.pendingDialog = pendingDialog
    }

    init?(
        tabShortID: String,
        activeFrameID: String = "main",
        dictionary: [String: Any],
        frames: [AgentFrameSummary] = [],
        alerts: [String] = [],
        pendingDialog: AgentPendingDialog? = nil
    ) {
        guard let url = dictionary["url"] as? String else { return nil }
        self.tabShortID = tabShortID
        self.activeFrameID = activeFrameID
        self.url = url
        self.title = dictionary["title"] as? String ?? ""
        self.width = dictionary["width"] as? Int ?? 1280
        self.height = dictionary["height"] as? Int ?? 800
        self.scrollY = dictionary["scrollY"] as? Int ?? 0
        self.scrollHeight = dictionary["scrollHeight"] as? Int ?? 800
        self.aboveFoldCount = dictionary["aboveFoldCount"] as? Int ?? 0
        self.belowFoldCount = dictionary["belowFoldCount"] as? Int ?? 0
        self.hasActiveModal = dictionary["hasActiveModal"] as? Bool ?? false

        let rawNodes = dictionary["nodes"] as? [[String: Any]] ?? []
        let parsedNodes = rawNodes.compactMap { AgentSnapshotNode(dictionary: $0) }

        // Match cross-origin iframe nodes to registered WKFrameInfo IDs by origin/URL
        let subframes = frames.filter { !$0.isMain }
        var usedFrameIDs: Set<String> = []
        self.nodes = parsedNodes.map { node in
            guard node.role == "iframe", node.frameID == nil else { return node }
            let match = subframes.first { frame in
                guard !usedFrameIDs.contains(frame.frameID) else { return false }
                if let href = node.href, !href.isEmpty, frame.url == href { return true }
                if let origin = node.origin, !origin.isEmpty, frame.origin == origin { return true }
                return false
            }
            if let match {
                usedFrameIDs.insert(match.frameID)
                return node.withFrameID(match.frameID)
            }
            return node
        }

        let rawCollapsed = dictionary["collapsedRegions"] as? [[String: Any]] ?? []
        self.collapsedRegions = rawCollapsed.compactMap { AgentCollapsedRegion(dictionary: $0) }
        self.frames = frames
        self.alerts = alerts
        self.pendingDialog = pendingDialog
    }
}
