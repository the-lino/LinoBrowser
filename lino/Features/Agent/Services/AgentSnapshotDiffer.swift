import Foundation

enum AgentSnapshotDiffer {
    static let defaultMaxChars = 5500

    static func formatNode(_ node: AgentSnapshotNode, indent: Bool = true) -> String {
        let pad = indent && node.depth > 0 ? String(repeating: "  ", count: min(node.depth, 6)) : ""

        var roleToken = node.role
        if node.role == "inp", let type = node.type, type != "text" {
            roleToken = "inp[\(type)]"
        } else if node.role == "hdg", let level = node.level {
            roleToken = "h\(level)"
        } else if node.role == "iframe", let fid = node.frameID {
            roleToken = "iframe[\(fid)]"
        }

        var parts: [String] = []
        if let ref = node.ref, !ref.isEmpty {
            parts.append(ref)
        }
        parts.append(roleToken)

        if !node.name.isEmpty {
            parts.append("\"\(escapeQuotes(node.name))\"")
        }
        if let value = node.value, !value.isEmpty {
            parts.append("=\"\(escapeQuotes(value))\"")
        }
        if node.checked == true {
            parts.append("checked")
        }
        if node.selected == true {
            parts.append("selected")
        }
        if node.disabled {
            parts.append("disabled")
        }
        if node.expanded == true {
            parts.append("expanded")
        }
        if let href = node.href, !href.isEmpty, node.role != "iframe" {
            parts.append(href)
        }
        if node.role == "iframe", let origin = node.origin, !origin.isEmpty {
            parts.append("(\(origin))")
        }
        if let options = node.options, !options.isEmpty {
            parts.append("[\(options.joined(separator: ","))]")
        }
        return pad + parts.joined(separator: " ")
    }

    static func formatFull(_ snapshot: AgentPageSnapshot, maxChars: Int? = nil) -> String {
        let budget = max(256, maxChars ?? defaultMaxChars)
        var headerLines: [String] = []

        let cleanTitle = truncateTitle(snapshot.title, maxLen: 64)
        var header = "@tab \(snapshot.tabShortID) | \(cleanTitle) | \(snapshot.url) | y=\(snapshot.scrollY)/\(snapshot.scrollHeight)"
        if snapshot.width != 1280 || snapshot.height != 800 {
            header += " \(snapshot.width)x\(snapshot.height)"
        }
        if snapshot.activeFrameID != "main" {
            header += " [frame=\(snapshot.activeFrameID)]"
        }
        if snapshot.hasActiveModal {
            header += " [modal]"
        }
        headerLines.append(header)

        if let dialog = snapshot.pendingDialog {
            var line = "!dialog \(dialog.kind) \"\(escapeQuotes(dialog.message))\""
            if let def = dialog.defaultText, !def.isEmpty {
                line += " default=\"\(escapeQuotes(def))\""
            }
            line += " (call dialog accept/dismiss)"
            headerLines.append(line)
        }
        for alert in snapshot.alerts {
            headerLines.append("!alert \"\(escapeQuotes(alert))\"")
        }

        // Emit collapsed region notices right after header (compact, 1 line each)
        var bodyLines: [String] = []
        for collapsed in snapshot.collapsedRegions {
            bodyLines.append("\(collapsed.region) [collapsed: \(collapsed.summary) — scope=\"\(collapsed.scopeHint)\" to expand]")
        }

        for node in snapshot.nodes {
            bodyLines.append(formatNode(node, indent: true))
        }

        var footerParts: [String] = []
        if snapshot.aboveFoldCount > 0 {
            footerParts.append("+\(snapshot.aboveFoldCount) above fold")
        }
        if snapshot.belowFoldCount > 0 {
            footerParts.append("+\(snapshot.belowFoldCount) below fold")
        }
        let nonMainFrames = snapshot.frames.filter { !$0.isMain }
        if !nonMainFrames.isEmpty, snapshot.activeFrameID == "main" {
            let ids = nonMainFrames.prefix(4).map(\.frameID).joined(separator: ",")
            footerParts.append("frames: \(ids)")
        }

        return assembleWithinBudget(
            headerLines: headerLines,
            bodyLines: bodyLines,
            footerLine: footerParts.isEmpty ? nil : footerParts.joined(separator: " | "),
            budget: budget
        )
    }

    static func formatDiff(
        previous: AgentPageSnapshot?,
        current: AgentPageSnapshot,
        headerPrefix: String? = nil,
        openedTabShortID: String? = nil,
        maxChars: Int? = nil
    ) -> String {
        let budget = max(256, maxChars ?? defaultMaxChars)
        let extraSuffix = openedTabShortID.map { " | opened_tab=\($0)" } ?? ""

        guard let previous else {
            let full = formatFull(current, maxChars: budget)
            if let headerPrefix {
                return "\(headerPrefix)\(extraSuffix)\n\(full)"
            }
            return full
        }

        // Frame switched or page origin+path changed -> return full compact semantic tree
        if previous.activeFrameID != current.activeFrameID || !sameOriginAndPath(previous.url, current.url) {
            let full = formatFull(current, maxChars: budget)
            if let headerPrefix {
                return "\(headerPrefix)\(extraSuffix) | url changed\n\(full)"
            }
            return full
        }

        // Interactive ref nodes diffed by stable ref
        let prevRefNodes = Dictionary(uniqueKeysWithValues: previous.nodes.compactMap { n in n.ref.map { ($0, n) } })
        let currRefNodes = Dictionary(uniqueKeysWithValues: current.nodes.compactMap { n in n.ref.map { ($0, n) } })

        var diffLines: [String] = []
        var changedCount = 0

        for node in current.nodes {
            guard let ref = node.ref else { continue }
            if let old = prevRefNodes[ref] {
                if old.fingerprint != node.fingerprint {
                    changedCount += 1
                    diffLines.append("~\(formatChangedFields(old: old, new: node))")
                }
            } else {
                changedCount += 1
                diffLines.append("+\(formatNode(node, indent: false))")
            }
        }

        for old in previous.nodes {
            guard let ref = old.ref, currRefNodes[ref] == nil else { continue }
            changedCount += 1
            diffLines.append("-\(ref)")
        }

        // Also surface newly appeared non-ref context text / alerts / headings so state messages aren't missed
        let prevContext = Set(previous.nodes.filter { $0.ref == nil && isDiffRelevantContext($0) }.map(\.fingerprint))
        for node in current.nodes where node.ref == nil && isDiffRelevantContext(node) {
            if !prevContext.contains(node.fingerprint) {
                changedCount += 1
                diffLines.append("+\(formatNode(node, indent: false))")
            }
        }

        let totalBase = max(previous.nodes.count, current.nodes.count, 1)
        if (diffLines.count >= 6 && Double(changedCount) / Double(totalBase) > 0.55) || (previous.hasActiveModal != current.hasActiveModal) {
            let full = formatFull(current, maxChars: budget)
            let reason = (previous.hasActiveModal != current.hasActiveModal) ? "modal changed" : "major update"
            if let headerPrefix {
                return "\(headerPrefix)\(extraSuffix) | \(reason)\n\(full)"
            }
            return full
        }

        var headerLines: [String] = []
        let urlNote = previous.url == current.url ? "url unchanged" : "url=\(current.url)"
        let scrollNote = previous.scrollY != current.scrollY ? " | y=\(current.scrollY)/\(current.scrollHeight)" : ""
        if let headerPrefix {
            headerLines.append("\(headerPrefix)\(extraSuffix) | \(urlNote)\(scrollNote)")
        } else {
            headerLines.append("@tab \(current.tabShortID) | diff | \(urlNote)\(scrollNote)")
        }

        if let dialog = current.pendingDialog {
            headerLines.append("!dialog \(dialog.kind) \"\(escapeQuotes(dialog.message))\" (call dialog accept/dismiss)")
        }
        for alert in current.alerts {
            headerLines.append("!alert \"\(escapeQuotes(alert))\"")
        }

        if diffLines.isEmpty {
            diffLines.append("(no DOM changes)")
        }

        return assembleWithinBudget(
            headerLines: headerLines,
            bodyLines: diffLines,
            footerLine: nil,
            budget: budget
        )
    }

    // MARK: - Helpers

    private static func isDiffRelevantContext(_ node: AgentSnapshotNode) -> Bool {
        node.role == "alrt" || node.role == "hdg" || node.role == "txt" || node.role == "dialog"
    }

    private static func sameOriginAndPath(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        guard let u1 = URL(string: lhs), let u2 = URL(string: rhs) else {
            return lhs == rhs
        }
        return u1.scheme == u2.scheme
            && u1.host == u2.host
            && u1.port == u2.port
            && u1.path == u2.path
    }

    /// Line-safe budget assembly: never slices mid-line or mid-ref.
    private static func assembleWithinBudget(
        headerLines: [String],
        bodyLines: [String],
        footerLine: String?,
        budget: Int
    ) -> String {
        var out: [String] = headerLines
        var used = headerLines.reduce(0) { $0 + $1.count + 1 }
        let reserveForFooter = (footerLine?.count ?? 0) + 72
        var omitted = 0

        for line in bodyLines {
            let cost = line.count + 1
            if used + cost + reserveForFooter > budget, !out.isEmpty {
                omitted += 1
                continue
            }
            out.append(line)
            used += cost
        }

        if omitted > 0 {
            out.append("...[budget reached: \(omitted) lines omitted — use --scope or --detail interactive]")
        }
        if let footerLine {
            out.append(footerLine)
        }
        return out.joined(separator: "\n")
    }

    private static func formatChangedFields(old: AgentSnapshotNode, new: AgentSnapshotNode) -> String {
        guard let ref = new.ref else { return formatNode(new, indent: false) }
        if old.role != new.role || old.name != new.name {
            return formatNode(new, indent: false)
        }
        var changes: [String] = [ref]
        if old.value != new.value {
            changes.append("=\"\(escapeQuotes(new.value ?? ""))\"")
        }
        if old.checked != new.checked, let checked = new.checked {
            changes.append(checked ? "checked" : "unchecked")
        }
        if old.selected != new.selected, let selected = new.selected {
            changes.append(selected ? "selected" : "unselected")
        }
        if old.disabled != new.disabled {
            changes.append(new.disabled ? "disabled" : "enabled")
        }
        if old.expanded != new.expanded, let expanded = new.expanded {
            changes.append(expanded ? "expanded" : "collapsed")
        }
        if old.href != new.href, let href = new.href {
            changes.append(href)
        }
        if changes.count == 1 {
            return formatNode(new, indent: false)
        }
        return changes.joined(separator: " ")
    }

    private static func truncateTitle(_ title: String, maxLen: Int) -> String {
        let clean = title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if clean.count > maxLen {
            return String(clean.prefix(maxLen - 1)) + "…"
        }
        return clean
    }

    private static func escapeQuotes(_ str: String) -> String {
        str.replacingOccurrences(of: "\"", with: "\\\"")
    }
}
