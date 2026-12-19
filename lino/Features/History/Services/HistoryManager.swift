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
    let faviconURL: URL
    let faviconLocalFile: URL?
    let lastAccessedAt: Date
    let visitCount: Int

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
        self.searchableURL = rawURL.lowercased()
        self.searchableTitle = title.lowercased()
        self.faviconURL = faviconURL
        self.faviconLocalFile = faviconLocalFile
        self.lastAccessedAt = lastAccessedAt
        self.visitCount = visitCount
    }

    init(_ history: History) {
        self.id = history.id
        self.url = history.url
        self.urlString = history.urlString
        self.title = history.title
        self.searchableURL = history.urlString.lowercased()
        self.searchableTitle = history.title.lowercased()
        self.faviconURL = history.faviconURL
        self.faviconLocalFile = history.faviconLocalFile
        self.lastAccessedAt = history.lastAccessedAt
        self.visitCount = history.visitCount
    }
}

/// Off-main-actor SwiftData store so history writes, searches, and cleanup never stall UI responsiveness.
@ModelActor
actor HistoryStoreActor {
    private static let recentCacheLimit = 5000
    private static let backfillBatchSize = 250
    private var recentCacheByContainer: [UUID: (items: [HistoryMatch], mayHaveMoreInDB: Bool)] = [:]

    func upsertVisit(
        title: String,
        url: URL,
        faviconURL: URL,
        faviconLocalFile: URL?,
        containerID: UUID,
        now: Date
    ) -> HistoryMatch {
        let urlString = url.absoluteString
        let targetID: UUID? = containerID
        var descriptor = FetchDescriptor<History>(
            predicate: #Predicate { history in
                history.urlString == urlString && (history.containerID == targetID || history.container?.id == containerID)
            },
            sortBy: [.init(\.lastAccessedAt, order: .reverse)]
        )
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
            try? modelContext.save()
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
        try? modelContext.save()
        let match = HistoryMatch(entry)
        mergeIntoActorCache(match, containerID: containerID)
        return match
    }

    private func mergeIntoActorCache(_ match: HistoryMatch, containerID: UUID) {
        guard var entry = recentCacheByContainer[containerID] else { return }
        entry.items.removeAll { $0.id == match.id || $0.urlString == match.urlString }
        entry.items.insert(match, at: 0)
        if entry.items.count > Self.recentCacheLimit {
            entry.items.removeLast(entry.items.count - Self.recentCacheLimit)
            entry.mayHaveMoreInDB = true
        }
        recentCacheByContainer[containerID] = entry
    }

    func invalidateCache(for containerID: UUID) {
        recentCacheByContainer[containerID] = (items: [], mayHaveMoreInDB: false)
    }

    func searchMatches(_ trimmedText: String, containerID: UUID, limit: Int) -> [HistoryMatch] {
        if recentCacheByContainer[containerID] == nil {
            let loaded = fetchRecent(for: containerID, limit: Self.recentCacheLimit)
            recentCacheByContainer[containerID] = (
                items: loaded,
                mayHaveMoreInDB: loaded.count >= Self.recentCacheLimit
            )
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
        if cached.mayHaveMoreInDB, candidates.count < limit {
            let dbMatches = search(trimmedText, containerID: containerID, limit: max(limit * 3, 24))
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
        var descriptor = FetchDescriptor<History>(
            predicate: #Predicate { $0.containerID == targetID || $0.container?.id == containerID },
            sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        return ((try? modelContext.fetch(descriptor)) ?? []).map(HistoryMatch.init)
    }

    func search(_ trimmedText: String, containerID: UUID, limit: Int) -> [HistoryMatch] {
        let targetID: UUID? = containerID
        var descriptor: FetchDescriptor<History>
        if trimmedText.isEmpty {
            descriptor = FetchDescriptor<History>(
                predicate: #Predicate { $0.containerID == targetID || $0.container?.id == containerID },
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

    init(modelContainer: ModelContainer, modelContext: ModelContext) {
        self.modelContainer = modelContainer
        self.modelContext = modelContext
        self.storeActor = HistoryStoreActor(modelContainer: modelContainer)
        self.backfillTask = Task.detached(priority: .utility) { [storeActor] in
            await storeActor.backfillContainerIDsIfNeeded()
        }
    }

    deinit {
        backfillTask?.cancel()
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

    /// Waits for queued background history writes and backfill to settle (primarily for tests).
    func waitForPendingOperations() async {
        await backfillTask?.value
        if pendingWriteCount == 0 { return }
        await withCheckedContinuation { continuation in
            pendingWriteWaiters.append(continuation)
        }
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
        await storeActor.invalidateCache(for: containerId)
        _ = await Self.clearHistory(for: containerId, modelContainer: modelContainer, batchSize: batchSize)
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
