import Foundation
import SwiftData

struct ParsedBookmarkItem: Equatable, Sendable {
    let title: String
    let url: URL
    let iconData: Data?
}

struct ParsedBookmarkFolder: Equatable, Sendable {
    let name: String
    let items: [ParsedBookmarkItem]
}

struct PinnedBookmarksImportSummary: Equatable, Sendable {
    let foldersCreated: Int
    let tabsAdded: Int
    let existingTabsGrouped: Int
}

/// Parses Chrome/Safari/Firefox Netscape Bookmark HTML files and organizes folders into `PinnedTabsList`
/// without altering existing favorites, normal tabs, or duplicating already-pinned tabs.
enum PinnedBookmarksHTMLImporter {
    private static let h3Regex = try! NSRegularExpression(pattern: #"<H3[^>]*>(.*?)</H3>"#, options: [.caseInsensitive])
    private static let anchorRegex = try! NSRegularExpression(pattern: #"<A\s+([^>]*)>(.*?)</A>"#, options: [.caseInsensitive])
    private static let hrefRegex = try! NSRegularExpression(pattern: #"HREF="([^"]+)""#, options: [.caseInsensitive])
    private static let iconRegex = try! NSRegularExpression(pattern: #"ICON="data:image/[^;]+;base64,([^"]+)""#, options: [.caseInsensitive])

    static func parseFolders(from html: String) -> [ParsedBookmarkFolder] {
        var folderStack: [String] = []
        var folderOrder: [String] = []
        var itemsByFolder: [String: [ParsedBookmarkItem]] = [:]

        for rawLine in html.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)

            if let match = h3Regex.firstMatch(in: line, options: [], range: fullRange),
               match.numberOfRanges > 1
            {
                let name = unescapeHTML(nsLine.substring(with: match.range(at: 1))).trimmingCharacters(in: .whitespacesAndNewlines)
                folderStack.append(name)
                if folderStack.count >= 2, itemsByFolder[name] == nil {
                    folderOrder.append(name)
                    itemsByFolder[name] = []
                }
                continue
            }

            if line.uppercased().contains("</DL>") {
                if !folderStack.isEmpty {
                    folderStack.removeLast()
                }
                continue
            }

            if folderStack.count >= 2,
               let aMatch = anchorRegex.firstMatch(in: line, options: [], range: fullRange),
               aMatch.numberOfRanges > 2
            {
                let attrs = nsLine.substring(with: aMatch.range(at: 1))
                let rawTitle = unescapeHTML(nsLine.substring(with: aMatch.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
                let nsAttrs = attrs as NSString
                let attrsRange = NSRange(location: 0, length: nsAttrs.length)

                guard let hrefMatch = hrefRegex.firstMatch(in: attrs, options: [], range: attrsRange),
                      hrefMatch.numberOfRanges > 1
                else { continue }

                let href = unescapeHTML(nsAttrs.substring(with: hrefMatch.range(at: 1))).trimmingCharacters(in: .whitespacesAndNewlines)
                guard let url = URL(string: href),
                      let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https"
                else { continue }

                var iconData: Data?
                if let iconMatch = iconRegex.firstMatch(in: attrs, options: [], range: attrsRange),
                   iconMatch.numberOfRanges > 1
                {
                    let b64 = nsAttrs.substring(with: iconMatch.range(at: 1))
                    iconData = Data(base64Encoded: b64)
                }

                let title = rawTitle.isEmpty ? (url.host ?? href) : rawTitle
                let currentFolder = folderStack.last!
                itemsByFolder[currentFolder, default: []].append(
                    ParsedBookmarkItem(title: title, url: url, iconData: iconData)
                )
            }
        }

        return folderOrder.compactMap { name in
            let items = itemsByFolder[name] ?? []
            return items.isEmpty ? nil : ParsedBookmarkFolder(name: name, items: items)
        }
    }

    @MainActor
    @discardableResult
    static func importFolders(
        from fileURL: URL,
        into container: TabContainer,
        modelContext: ModelContext,
        folderStore: PinnedFolderStore? = nil,
        collapseImportedFolders: Bool = true
    ) throws -> PinnedBookmarksImportSummary {
        let folderStore = folderStore ?? PinnedFolderStore.shared
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }
        let html = try String(contentsOf: fileURL, encoding: .utf8)
        let parsedFolders = parseFolders(from: html)

        var foldersCreated = 0
        var tabsAdded = 0
        var existingTabsGrouped = 0

        var existingFoldersByName: [String: PinnedFolder] = [:]
        for folder in folderStore.folders(for: container.id) {
            existingFoldersByName[folder.name.lowercased()] = folder
        }

        // Index existing pinned & fav tabs by canonical URL so we never duplicate exact bookmarks
        // while still preserving distinct paths on the same host.
        var existingPinnedByCanonicalURL: [String: Tab] = [:]
        for tab in container.tabs where tab.type == .pinned {
            let key = LauncherSuggestionRanker.canonicalURLKey(for: tab.savedURL ?? tab.url)
            if existingPinnedByCanonicalURL[key] == nil {
                existingPinnedByCanonicalURL[key] = tab
            }
        }
        let existingFavURLs = Set(
            container.tabs
                .filter { $0.type == .fav }
                .map { LauncherSuggestionRanker.canonicalURLKey(for: $0.savedURL ?? $0.url) }
        )

        var nextOrder = (container.tabs.map(\.order).max() ?? 0) + parsedFolders.reduce(0) { $0 + $1.items.count } + 10
        let faviconDir = FileManager.default.faviconDirectory

        for parsedFolder in parsedFolders {
            let folder: PinnedFolder
            if let existing = existingFoldersByName[parsedFolder.name.lowercased()] {
                folder = existing
            } else {
                folder = folderStore.createFolder(name: parsedFolder.name, in: container.id)
                if collapseImportedFolders {
                    folderStore.setExpanded(false, for: folder.id, in: container.id)
                }
                existingFoldersByName[parsedFolder.name.lowercased()] = folder
                foldersCreated += 1
            }

            for item in parsedFolder.items {
                let itemCanonical = LauncherSuggestionRanker.canonicalURLKey(for: item.url)

                // Never duplicate an existing favorite tab
                if existingFavURLs.contains(itemCanonical) {
                    continue
                }

                // Reuse existing pinned tab if same canonical URL
                if let existingPinned = existingPinnedByCanonicalURL[itemCanonical] {
                    if folderStore.folderID(for: existingPinned.id, in: container.id) != folder.id {
                        folderStore.moveTab(existingPinned.id, to: folder.id, in: container.id)
                        existingTabsGrouped += 1
                    }
                    continue
                }

                // Cache embedded Chrome icon if provided and not yet on disk
                var localIconURL: URL?
                if let iconData = item.iconData,
                   let cacheKey = FaviconService.cacheKey(for: item.url)
                {
                    let saveURL = FaviconService.faviconSaveURL(forDomain: cacheKey, in: faviconDir)
                    if !FileManager.default.fileExists(atPath: saveURL.path) {
                        try? iconData.write(to: saveURL, options: .atomic)
                    }
                    if FileManager.default.fileExists(atPath: saveURL.path) {
                        localIconURL = saveURL
                    }
                }

                let newTab = Tab(
                    url: item.url,
                    title: item.title,
                    favicon: nil,
                    container: container,
                    type: .pinned,
                    order: nextOrder,
                    isPrivate: false
                )
                newTab.savedURL = item.url
                newTab.faviconLocalFile = localIconURL
                nextOrder -= 1

                modelContext.insert(newTab)
                container.tabs.append(newTab)
                existingPinnedByCanonicalURL[itemCanonical] = newTab
                folderStore.moveTab(newTab.id, to: folder.id, in: container.id)
                tabsAdded += 1
            }
        }

        try? modelContext.save()
        return PinnedBookmarksImportSummary(
            foldersCreated: foldersCreated,
            tabsAdded: tabsAdded,
            existingTabsGrouped: existingTabsGrouped
        )
    }

    private static func unescapeHTML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
    }
}
