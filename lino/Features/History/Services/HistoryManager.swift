import Foundation
import os.log
import SwiftData

private let logger = Logger(subsystem: "com.linobrowser.lino", category: "HistoryManager")

struct HistoryMatch: Sendable, Hashable {
    let id: UUID
    let url: URL
    let urlString: String
    let title: String
    let searchableURL: String
    let searchableTitle: String
    let normalizedHost: String
    let normalizedPath: String
    let isRootURL: Bool
    let hasQuery: Bool
    let hasHanTitle: Bool
    let isRedirectOrJunk: Bool
    let isSearchResultsPage: Bool
    private let faviconURLString: String
    private let faviconLocalFilePath: String?
    let lastAccessedAt: Date
    let visitCount: Int

    var faviconURL: URL {
        URL(string: faviconURLString) ?? url
    }

    var faviconLocalFile: URL? {
        faviconLocalFilePath.map { URL(fileURLWithPath: $0) }
    }

    nonisolated init(
        id: UUID = UUID(),
        url: URL,
        title: String,
        faviconURL: URL,
        faviconLocalFile: URL? = nil,
        lastAccessedAt: Date,
        visitCount: Int = 1
    ) {
        self.id = id
        self.url = url
        let rawURL = url.absoluteString
        self.urlString = rawURL
        self.title = title
        let lowerURL = rawURL.lowercased()
        self.searchableURL = lowerURL
        self.searchableTitle = title.lowercased()
        let host = LauncherSuggestionRanker.strippedHost(for: url)
        self.normalizedHost = host
        let lowerPath = url.path.lowercased()
        self.normalizedPath = lowerPath
        let queryPresent = !(url.query ?? "").isEmpty
        self.hasQuery = queryPresent
        self.isRootURL = (lowerPath.isEmpty || lowerPath == "/") && !queryPresent
        self.hasHanTitle = PinyinSearchIndex.containsHanCharacter(title)
        self.isRedirectOrJunk = LauncherSuggestionRanker.isRedirectOrJunkURL(
            host: host,
            path: lowerPath,
            searchableURL: lowerURL
        )
        self.isSearchResultsPage = !self.isRootURL && LauncherSuggestionRanker.isSearchResultsPage(
            host: host,
            path: lowerPath,
            searchableURL: lowerURL
        )
        self.faviconURLString = faviconURL.absoluteString
        self.faviconLocalFilePath = faviconLocalFile?.path
        self.lastAccessedAt = lastAccessedAt
        self.visitCount = visitCount
    }

    init(_ history: History) {
        self.id = history.id
        self.url = history.url
        self.urlString = history.urlString
        self.title = history.title
        let lowerURL = history.urlString.lowercased()
        self.searchableURL = lowerURL
        self.searchableTitle = history.title.lowercased()
        let host = LauncherSuggestionRanker.strippedHost(for: history.url)
        self.normalizedHost = host
        let lowerPath = history.url.path.lowercased()
        self.normalizedPath = lowerPath
        let queryPresent = !(history.url.query ?? "").isEmpty
        self.hasQuery = queryPresent
        self.isRootURL = (lowerPath.isEmpty || lowerPath == "/") && !queryPresent
        self.hasHanTitle = PinyinSearchIndex.containsHanCharacter(history.title)
        self.isRedirectOrJunk = LauncherSuggestionRanker.isRedirectOrJunkURL(
            host: host,
            path: lowerPath,
            searchableURL: lowerURL
        )
        self.isSearchResultsPage = !self.isRootURL && LauncherSuggestionRanker.isSearchResultsPage(
            host: host,
            path: lowerPath,
            searchableURL: lowerURL
        )
        self.faviconURLString = history.faviconURL.absoluteString
        self.faviconLocalFilePath = history.faviconLocalFile?.path
        self.lastAccessedAt = history.lastAccessedAt
        self.visitCount = history.visitCount
    }
}

/// Off-main-actor SwiftData store so history writes, searches, and cleanup never stall UI responsiveness.
@ModelActor
actor HistoryStoreActor {
    private static let recentCacheLimit = 5000
    private static let maxCachedSpaces = 4
    private static let maxStoredHistoryAgeSeconds: TimeInterval = 180 * 24 * 60 * 60
    private static let dbFallbackMinMatches = 8
    private static let dbFallbackMinQueryLength = 3
    private static let backfillBatchSize = 250
    private static let coalescedSaveDelayNs: UInt64 = 800_000_000
    private var recentCacheByContainer: [UUID: (items: [HistoryMatch], mayHaveMoreInDB: Bool)] = [:]
    private var recentCacheOrder: [UUID] = []
    private var hasCompletedLegacyBackfill = false
    private var hasUnsavedChanges = false
    private var coalescedSaveTask: Task<Void, Never>?

    private func touchCachedSpace(_ containerID: UUID) {
        if let idx = recentCacheOrder.firstIndex(of: containerID) {
            recentCacheOrder.remove(at: idx)
        }
        recentCacheOrder.append(containerID)
        while recentCacheOrder.count > Self.maxCachedSpaces {
            let evicted = recentCacheOrder.removeFirst()
            recentCacheByContainer.removeValue(forKey: evicted)
        }
    }

    func upsertVisit(
        title: String,
        url: URL,
        faviconURL: URL,
        faviconLocalFile: URL?,
        containerID: UUID,
        now: Date
    ) -> HistoryMatch {
        let signpost = PerformanceSignposts.signposter.beginInterval("HistoryUpsert")
        defer { PerformanceSignposts.signposter.endInterval("HistoryUpsert", signpost) }
        let urlString = url.absoluteString
        let targetID: UUID? = containerID
        var descriptor: FetchDescriptor<History>
        if hasCompletedLegacyBackfill {
            descriptor = FetchDescriptor<History>(
                predicate: #Predicate { history in
                    history.containerID == targetID && history.urlString == urlString
                },
                sortBy: [.init(\.lastAccessedAt, order: .reverse)]
            )
        } else {
            descriptor = FetchDescriptor<History>(
                predicate: #Predicate { history in
                    history.urlString == urlString && (history.containerID == targetID || history.container?.id == containerID)
                },
                sortBy: [.init(\.lastAccessedAt, order: .reverse)]
            )
        }
        descriptor.fetchLimit = 1

        if let existing = try? modelContext.fetch(descriptor).first {
            existing.visitCount += 1
            existing.lastAccessedAt = now
            if existing.containerID == nil {
                existing.containerID = containerID
            }
            if !title.isEmpty, existing.title != title {
                existing.title = title
            }
            if FaviconService.isLikelyDirectIconURL(faviconURL), existing.faviconURL != faviconURL {
                existing.faviconURL = faviconURL
            }
            if let faviconLocalFile, existing.faviconLocalFile != faviconLocalFile {
                existing.faviconLocalFile = faviconLocalFile
            }
            scheduleCoalescedSave()
            let match = HistoryMatch(existing)
            mergeIntoActorCache(match, containerID: containerID)
            return match
        }

        // Write `containerID` without attaching `container` so SwiftData never faults/dirties `TabContainer.history`.
        let entry = History(
            url: url,
            title: title,
            faviconURL: faviconURL,
            faviconLocalFile: faviconLocalFile,
            createdAt: now,
            lastAccessedAt: now,
            visitCount: 1,
            containerID: containerID,
            container: nil
        )
        modelContext.insert(entry)
        scheduleCoalescedSave()
        let match = HistoryMatch(entry)
        mergeIntoActorCache(match, containerID: containerID)
        return match
    }

    private func scheduleCoalescedSave() {
        hasUnsavedChanges = true
        guard coalescedSaveTask == nil else { return }
        coalescedSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.coalescedSaveDelayNs)
            await self?.flushPendingSaves()
        }
    }

    func flushPendingSaves() {
        coalescedSaveTask?.cancel()
        coalescedSaveTask = nil
        guard hasUnsavedChanges else { return }
        hasUnsavedChanges = false
        try? modelContext.save()
    }

    private func mergeIntoActorCache(_ match: HistoryMatch, containerID: UUID) {
        guard var entry = recentCacheByContainer[containerID] else { return }
        // Fast path: updating the most-recent visit (e.g. title or favicon refresh) avoids shifting 5,000 entries.
        if let first = entry.items.first, first.id == match.id || first.urlString == match.urlString {
            entry.items[0] = match
            recentCacheByContainer[containerID] = entry
            return
        }
        if let existingIdx = entry.items.firstIndex(where: { $0.id == match.id || $0.urlString == match.urlString }) {
            entry.items.remove(at: existingIdx)
        }
        entry.items.insert(match, at: 0)
        if entry.items.count > Self.recentCacheLimit {
            entry.items.removeLast(entry.items.count - Self.recentCacheLimit)
            entry.mayHaveMoreInDB = true
        }
        recentCacheByContainer[containerID] = entry
    }

    func invalidateCache(for containerID: UUID) {
        recentCacheByContainer[containerID] = (items: [], mayHaveMoreInDB: false)
        touchCachedSpace(containerID)
    }

    /// Shift-left prewarm: populates the in-memory recent-history cache and Han pinyin index
    /// off the main actor before the user ever opens the Launcher or URL bar.
    func prewarmCache(for containerID: UUID, waitForPinyin: Bool = false) async {
        if recentCacheByContainer[containerID] != nil {
            touchCachedSpace(containerID)
            return
        }
        let loaded = fetchRecent(for: containerID, limit: Self.recentCacheLimit)
        recentCacheByContainer[containerID] = (
            items: loaded,
            mayHaveMoreInDB: loaded.count >= Self.recentCacheLimit
        )
        touchCachedSpace(containerID)
        let titlesToWarm = loaded.compactMap { $0.hasHanTitle ? $0.title : nil }
        guard !titlesToWarm.isEmpty else { return }
        if waitForPinyin {
            PinyinSearchIndex.prewarmBatch(titlesToWarm)
        } else {
            Task.detached(priority: .utility) {
                let batchSize = 64
                var idx = 0
                while idx < titlesToWarm.count {
                    let end = min(idx + batchSize, titlesToWarm.count)
                    PinyinSearchIndex.prewarmBatch(titlesToWarm[idx..<end])
                    idx = end
                    await Task.yield()
                }
            }
        }
    }

    func searchMatches(_ trimmedText: String, containerID: UUID, limit: Int) -> [HistoryMatch] {
        let signpost = PerformanceSignposts.signposter.beginInterval("HistorySearch")
        defer { PerformanceSignposts.signposter.endInterval("HistorySearch", signpost) }
        if recentCacheByContainer[containerID] == nil {
            let loaded = fetchRecent(for: containerID, limit: Self.recentCacheLimit)
            recentCacheByContainer[containerID] = (
                items: loaded,
                mayHaveMoreInDB: loaded.count >= Self.recentCacheLimit
            )
            touchCachedSpace(containerID)
            let titlesToWarm = loaded.compactMap { $0.hasHanTitle ? $0.title : nil }
            if !titlesToWarm.isEmpty {
                Task.detached(priority: .utility) {
                    let batchSize = 64
                    var idx = 0
                    while idx < titlesToWarm.count {
                        let end = min(idx + batchSize, titlesToWarm.count)
                        PinyinSearchIndex.prewarmBatch(titlesToWarm[idx..<end])
                        idx = end
                        await Task.yield()
                    }
                }
            }
        } else {
            touchCachedSpace(containerID)
        }
        guard let cached = recentCacheByContainer[containerID] else {
            return search(trimmedText, containerID: containerID, limit: limit)
        }
        if trimmedText.isEmpty {
            return Array(cached.items.prefix(limit))
        }
        let now = Date()
        var candidates = LauncherSuggestionRanker.matchHistory(
            cached.items,
            query: trimmedText
        )
        // Only fall back to full-table SQLite `localizedStandardContains` scans when the 5,000-row
        // hot cache has very few hits and the user typed a specific >=3-char query.
        if cached.mayHaveMoreInDB,
           trimmedText.count >= Self.dbFallbackMinQueryLength,
           candidates.count < min(limit, Self.dbFallbackMinMatches)
        {
            let dbMatches = search(trimmedText, containerID: containerID, limit: min(max(limit, 16), 24))
            var seenIDs = Set(candidates.map(\.id))
            for item in dbMatches where seenIDs.insert(item.id).inserted {
                candidates.append(item)
            }
        }
        return LauncherSuggestionRanker.rankAndDeduplicateHistory(
            candidates,
            query: trimmedText,
            limit: limit,
            now: now
        )
    }

    func fetchRecent(for containerID: UUID, limit: Int = HistoryStoreActor.recentCacheLimit) -> [HistoryMatch] {
        let targetID: UUID? = containerID
        var descriptor: FetchDescriptor<History>
        if hasCompletedLegacyBackfill {
            descriptor = FetchDescriptor<History>(
                predicate: #Predicate { $0.containerID == targetID },
                sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)]
            )
        } else {
            descriptor = FetchDescriptor<History>(
                predicate: #Predicate { $0.containerID == targetID || $0.container?.id == containerID },
                sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)]
            )
        }
        descriptor.fetchLimit = limit
        return ((try? modelContext.fetch(descriptor)) ?? []).map(HistoryMatch.init)
    }

    func search(_ trimmedText: String, containerID: UUID, limit: Int) -> [HistoryMatch] {
        let targetID: UUID? = containerID
        var descriptor: FetchDescriptor<History>
        if trimmedText.isEmpty {
            if hasCompletedLegacyBackfill {
                descriptor = FetchDescriptor<History>(
                    predicate: #Predicate { $0.containerID == targetID },
                    sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)]
                )
            } else {
                descriptor = FetchDescriptor<History>(
                    predicate: #Predicate { $0.containerID == targetID || $0.container?.id == containerID },
                    sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)]
                )
            }
        } else if hasCompletedLegacyBackfill {
            descriptor = FetchDescriptor<History>(
                predicate: #Predicate { history in
                    history.containerID == targetID && (
                        history.urlString.localizedStandardContains(trimmedText) ||
                            history.title.localizedStandardContains(trimmedText)
                    )
                },
                sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)]
            )
        } else {
            descriptor = FetchDescriptor<History>(
                predicate: #Predicate { history in
                    (history.containerID == targetID || history.container?.id == containerID) && (
                        history.urlString.localizedStandardContains(trimmedText) ||
                            history.title.localizedStandardContains(trimmedText)
                    )
                },
                sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)]
            )
        }
        descriptor.fetchLimit = limit

        do {
            return try modelContext.fetch(descriptor).map(HistoryMatch.init)
        } catch {
            logger.error("Error fetching history: \(String(describing: error), privacy: .public)")
            return []
        }
    }

    func clearHistoryInBatches(for containerID: UUID, batchSize: Int = 400) async -> Bool {
        flushPendingSaves()
        let targetID: UUID? = containerID
        do {
            while !Task.isCancelled {
                var descriptor = FetchDescriptor<History>(
                    predicate: #Predicate { $0.containerID == targetID || $0.container?.id == containerID }
                )
                descriptor.fetchLimit = batchSize
                let batch = try modelContext.fetch(descriptor)
                guard !batch.isEmpty else { return true }

                for history in batch {
                    modelContext.delete(history)
                }
                try modelContext.save()
                await Task.yield()
            }
            return false
        } catch {
            logger.error("Failed to clear history for container \(containerID): \(error.localizedDescription)")
            return false
        }
    }

    /// Backfills `containerID` and clears legacy `TabContainer.history` relationship links in batches.
    func backfillContainerIDsIfNeeded() async {
        while !Task.isCancelled {
            var descriptor = FetchDescriptor<History>(
                predicate: #Predicate { $0.containerID == nil && $0.container != nil }
            )
            descriptor.fetchLimit = Self.backfillBatchSize
            guard let batch = try? modelContext.fetch(descriptor), !batch.isEmpty else {
                if !Task.isCancelled {
                    hasCompletedLegacyBackfill = true
                }
                return
            }

            for history in batch {
                history.containerID = history.container?.id
                history.container = nil
            }
            try? modelContext.save()
            await Task.yield()
        }
    }

    /// Prunes ancient history entries older than `cutoffDate` in small batches so multi-year
    /// installations never let `LinoData.sqlite` grow unboundedly.
    func pruneOldHistory(before cutoffDate: Date, maxDeletions: Int = 1000) async {
        flushPendingSaves()
        var remaining = maxDeletions
        while remaining > 0, !Task.isCancelled {
            var descriptor = FetchDescriptor<History>(
                predicate: #Predicate { $0.lastAccessedAt < cutoffDate },
                sortBy: [SortDescriptor(\.lastAccessedAt, order: .forward)]
            )
            descriptor.fetchLimit = min(200, remaining)
            guard let batch = try? modelContext.fetch(descriptor), !batch.isEmpty else {
                return
            }
            for item in batch {
                modelContext.delete(item)
            }
            try? modelContext.save()
            remaining -= batch.count
            await Task.yield()
        }
    }

    /// Purges SwiftData persistent history transactions older than `cutoffDate` so `ACHANGE`/`ATRANSACTION`
    /// never grow unboundedly on long-lived installations.
    @discardableResult
    func purgePersistentHistory(before cutoffDate: Date) -> Bool {
        let signpost = PerformanceSignposts.signposter.beginInterval("HistoryPurge")
        defer { PerformanceSignposts.signposter.endInterval("HistoryPurge", signpost) }
        flushPendingSaves()
        let descriptor = HistoryDescriptor<DefaultHistoryTransaction>(
            predicate: #Predicate { $0.timestamp < cutoffDate }
        )
        do {
            try modelContext.deleteHistory(descriptor)
            return true
        } catch {
            logger.error("Failed to purge persistent history: \(error.localizedDescription)")
            return false
        }
    }
}

@MainActor
class HistoryManager: ObservableObject {
    let modelContainer: ModelContainer
    let modelContext: ModelContext
    private let storeActor: HistoryStoreActor
    private var lastRecordedEntry: (containerId: UUID, urlString: String, title: String, time: Date)?
    private var pendingWriteCount = 0
    private var pendingWriteWaiters: [CheckedContinuation<Void, Never>] = []
    private var backfillTask: Task<Void, Never>?
    private var maintenanceTask: Task<Void, Never>?
    private static let lastPersistentHistoryPurgeKey = "maintenance.lastPersistentHistoryPurgeAt"

    init(modelContainer: ModelContainer, modelContext: ModelContext) {
        self.modelContainer = modelContainer
        self.modelContext = modelContext
        self.storeActor = HistoryStoreActor(modelContainer: modelContainer)
        self.backfillTask = Task.detached(priority: .utility) { [storeActor] in
            await storeActor.backfillContainerIDsIfNeeded()
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            self.maintenanceTask = Task.detached(priority: .background) { [storeActor] in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                while !Task.isCancelled {
                    let now = Date()
                    let lastRun = UserDefaults.standard.double(forKey: Self.lastPersistentHistoryPurgeKey)
                    if lastRun == 0 || now.timeIntervalSince1970 - lastRun >= 24 * 60 * 60 {
                        let historyCutoff = now.addingTimeInterval(-180 * 24 * 60 * 60)
                        await storeActor.pruneOldHistory(before: historyCutoff)
                        let txCutoff = now.addingTimeInterval(-24 * 60 * 60)
                        if await storeActor.purgePersistentHistory(before: txCutoff) {
                            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastPersistentHistoryPurgeKey)
                        }
                    }
                    // Keep purging every 24h during multi-day/week macOS uptime without quitting Lino.
                    try? await Task.sleep(nanoseconds: 24 * 60 * 60 * 1_000_000_000)
                }
            }
        }
    }

    deinit {
        backfillTask?.cancel()
        maintenanceTask?.cancel()
    }

    func record(
        title: String,
        url: URL,
        faviconURL: URL? = nil,
        faviconLocalFile: URL? = nil,
        container: TabContainer
    ) {
        let urlString = url.absoluteString
        let containerId = container.id
        let now = Date()

        if let last = lastRecordedEntry,
           last.containerId == containerId,
           last.urlString == urlString,
           last.title == title,
           now.timeIntervalSince(last.time) < 5.0
        {
            return
        }
        lastRecordedEntry = (containerId: containerId, urlString: urlString, title: title, time: now)

        let defaultFaviconURL = FaviconService.shared.faviconURL(for: url.host ?? "")
        let resolvedFaviconURL = faviconURL ?? defaultFaviconURL ?? url

        pendingWriteCount += 1
        let actor = storeActor
        Task.detached(priority: .utility) { [weak self] in
            _ = await actor.upsertVisit(
                title: title,
                url: url,
                faviconURL: resolvedFaviconURL,
                faviconLocalFile: faviconLocalFile,
                containerID: containerId,
                now: now
            )
            await MainActor.run {
                guard let self else { return }
                self.completePendingWrite()
            }
        }
    }

    /// Waits for queued background history writes and backfill to settle (and flushes coalesced SQLite saves).
    func waitForPendingOperations() async {
        await backfillTask?.value
        if pendingWriteCount > 0 {
            await withCheckedContinuation { continuation in
                pendingWriteWaiters.append(continuation)
            }
        }
        await storeActor.flushPendingSaves()
    }

    func flushPendingSaves() async {
        await storeActor.flushPendingSaves()
    }

    @discardableResult
    func purgePersistentHistory(before cutoffDate: Date) async -> Bool {
        await storeActor.purgePersistentHistory(before: cutoffDate)
    }

    func prewarmCache(for containerID: UUID) {
        let actor = storeActor
        Task.detached(priority: .utility) {
            await actor.prewarmCache(for: containerID, waitForPinyin: false)
        }
    }

    func prewarmCacheAndWait(for containerID: UUID) async {
        await storeActor.prewarmCache(for: containerID, waitForPinyin: true)
    }

    func searchMatches(_ text: String, activeContainerId: UUID, limit: Int = 50) async -> [HistoryMatch] {
        let trimmedText = text.trimmingCharacters(in: .whitespaces)
        if Task.isCancelled { return [] }
        return await storeActor.searchMatches(trimmedText, containerID: activeContainerId, limit: limit)
    }

    func search(_ text: String, activeContainerId: UUID, limit: Int = 50) -> [History] {
        let trimmedText = text.trimmingCharacters(in: .whitespaces)
        let targetID: UUID? = activeContainerId
        var descriptor: FetchDescriptor<History>
        if trimmedText.isEmpty {
            descriptor = FetchDescriptor<History>(
                predicate: #Predicate { $0.containerID == targetID || $0.container?.id == activeContainerId },
                sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)]
            )
        } else {
            descriptor = FetchDescriptor<History>(
                predicate: #Predicate { history in
                    (history.containerID == targetID || history.container?.id == activeContainerId) && (
                        history.urlString.localizedStandardContains(trimmedText) ||
                            history.title.localizedStandardContains(trimmedText)
                    )
                },
                sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)]
            )
        }
        descriptor.fetchLimit = limit

        do {
            return try modelContext.fetch(descriptor)
        } catch {
            logger.error("Error fetching history: \(String(describing: error), privacy: .public)")
            return []
        }
    }

    func clearContainerHistory(_ container: TabContainer) {
        let containerId = container.id
        Task { @MainActor in
            await clearHistoryInBatches(for: containerId)
        }
    }

    func clearHistoryInBatches(for containerId: UUID, batchSize: Int = 400) async {
        if lastRecordedEntry?.containerId == containerId {
            lastRecordedEntry = nil
        }
        await storeActor.invalidateCache(for: containerId)
        _ = await storeActor.clearHistoryInBatches(for: containerId, batchSize: batchSize)
    }

    static func clearHistory(
        for containerId: UUID,
        modelContainer: ModelContainer,
        batchSize: Int = 400
    ) async -> Bool {
        let actor = HistoryStoreActor(modelContainer: modelContainer)
        return await actor.clearHistoryInBatches(for: containerId, batchSize: batchSize)
    }

    private func completePendingWrite() {
        pendingWriteCount = max(0, pendingWriteCount - 1)
        if pendingWriteCount == 0, !pendingWriteWaiters.isEmpty {
            let waiters = pendingWriteWaiters
            pendingWriteWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
        }
    }
}
