import AppKit
import SwiftData
import SwiftUI

struct BrowserImportSheet: View {
    let preferredContainerID: UUID?

    @Query private var rawContainers: [TabContainer]
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @EnvironmentObject private var toastManager: ToastManager
    @ObservedObject private var settings = SettingsStore.shared

    @State private var detectionStatuses: [ImportBrowserSource: BrowserDetectionStatus] = [:]
    @State private var selectedSources: Set<ImportBrowserSource> = []
    @State private var safariCustomFileURL: URL?
    @State private var destinationOption: ImportDestinationOption = .separateSpaces
    @State private var mergedSpaceName: String = L10n.string("Imported")
    @State private var selectedExistingContainerID: UUID?
    @State private var isDetecting = false
    @State private var isImporting = false
    @State private var importProgress: Double = 0
    @State private var statusBanner: String?
    @State private var errorMessage: String?

    init(preferredContainerID: UUID? = nil) {
        self.preferredContainerID = preferredContainerID
    }

    private var containers: [TabContainer] {
        settings.sortedContainers(rawContainers)
    }

    private var effectiveExistingContainerID: UUID? {
        if let selectedExistingContainerID, containers.contains(where: { $0.id == selectedExistingContainerID }) {
            return selectedExistingContainerID
        }
        if let preferredContainerID, containers.contains(where: { $0.id == preferredContainerID }) {
            return preferredContainerID
        }
        return containers.first?.id
    }

    private var selectedExistingContainer: TabContainer? {
        guard let id = effectiveExistingContainerID else { return nil }
        return containers.first(where: { $0.id == id })
    }

    private var canImportSelectedBrowsers: Bool {
        !selectedSources.isEmpty && !isDetecting && !isImporting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.string("Import Browser Data"))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(theme.foreground)
                Text(L10n.string("Bring bookmarks, history, and Spaces from other browsers into Lino"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.mutedForeground)
            }

            browsersSection
            destinationSection
            fileImportSection
            feedbackSection
            footerSection
        }
        .padding(22)
        .frame(width: 540)
        .background(theme.background)
        .onAppear {
            if let preferredContainerID, containers.contains(where: { $0.id == preferredContainerID }) {
                destinationOption = .existingSpace
                selectedExistingContainerID = preferredContainerID
            } else {
                selectedExistingContainerID = containers.first?.id
            }
            scanBrowsers()
        }
    }

    private var browsersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.string("Installed Browsers"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.mutedForeground)
                Spacer()
                if isDetecting {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(L10n.string("Scanning browsers..."))
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.mutedForeground)
                    }
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(ImportBrowserSource.allCases) { source in
                    let status = detectionStatuses[source] ?? .notInstalled
                    let needsAuth = source == .safari && status == .needsPermission && safariCustomFileURL == nil
                    BrowserImportSourceCard(
                        source: source,
                        status: status,
                        isSelected: selectedSources.contains(source),
                        needsAuth: needsAuth,
                        isDisabled: (!status.isImportable && !needsAuth) || isImporting
                    ) {
                        toggleSource(source)
                    }
                }
            }
        }
    }

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.string("Import destination"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.mutedForeground)

            destinationPicker

            if destinationOption == .mergedNewSpace {
                HStack(spacing: 8) {
                    Text(L10n.string("Space name"))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedForeground)
                    LinoInput(text: $mergedSpaceName, placeholder: L10n.string("Imported"), size: .sm, height: 30)
                }
            } else if destinationOption == .existingSpace, let target = selectedExistingContainer {
                existingSpaceRow(target: target)
            }
        }
    }

    private var destinationPicker: some View {
        HStack(spacing: 2) {
            ForEach(ImportDestinationOption.allCases) { option in
                let isSelected = destinationOption == option
                let isOptionDisabled = option == .existingSpace && containers.isEmpty
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        destinationOption = option
                    }
                } label: {
                    Text(L10n.string(option.titleKey))
                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(
                            isOptionDisabled
                                ? theme.mutedForeground.opacity(0.45)
                                : (isSelected ? theme.foreground : theme.mutedForeground)
                        )
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSelected ? theme.background : .clear)
                                .shadow(color: isSelected ? Color.black.opacity(0.08) : .clear, radius: 1.5, y: 0.5)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(isSelected ? theme.foreground.opacity(0.08) : .clear, lineWidth: 0.5)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isOptionDisabled || isImporting)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(theme.mutedBackground.opacity(0.75)))
    }

    private func existingSpaceRow(target: TabContainer) -> some View {
        HStack(spacing: 8) {
            Text(L10n.string("Target Space"))
                .font(.system(size: 12))
                .foregroundStyle(theme.mutedForeground)
            Spacer()
            Menu {
                ForEach(containers) { container in
                    Button {
                        selectedExistingContainerID = container.id
                    } label: {
                        if container.id == target.id {
                            Label("\(container.emoji) \(container.name)", systemImage: "checkmark")
                        } else {
                            Text("\(container.emoji) \(container.name)")
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text("\(target.emoji) \(target.name)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.foreground)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(theme.mutedForeground)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.mutedBackground.opacity(0.8))
                )
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .disabled(isImporting)
        }
    }

    private var fileImportSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(theme.foreground.opacity(0.08)).frame(height: 1)
            HStack(spacing: 8) {
                Text(L10n.string("Or import from file"))
                    .font(.system(size: 12))
                    .foregroundStyle(theme.mutedForeground)
                Spacer()
                LinoButton(
                    label: "HTML Bookmarks...",
                    variant: .secondary,
                    size: .sm,
                    isDisabled: isImporting,
                    leadingIcon: "doc.text",
                    height: 28,
                    action: importHTMLFile
                )
                LinoButton(
                    label: "Passwords (CSV)...",
                    variant: .secondary,
                    size: .sm,
                    isDisabled: isImporting,
                    leadingIcon: "key.horizontal",
                    height: 28,
                    action: importPasswordsCSV
                )
            }
        }
    }

    @ViewBuilder
    private var feedbackSection: some View {
        if isImporting {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: importProgress).tint(theme.accent)
                Text(L10n.string("Importing browser data..."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.mutedForeground)
            }
        } else if let errorMessage {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12))
                Text(errorMessage).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(theme.destructive)
        } else if let statusBanner {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(.green)
                Text(statusBanner)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footerSection: some View {
        HStack {
            LinoButton(
                label: statusBanner != nil ? "Done" : "Cancel",
                variant: .secondary,
                size: .sm,
                isDisabled: isImporting,
                keyboardShortcut: "esc"
            ) {
                dismiss()
            }
            Spacer()
            LinoButton(
                label: "Import Selected",
                variant: .default,
                size: .sm,
                isDisabled: !canImportSelectedBrowsers,
                action: importSelectedBrowsers
            )
        }
    }

    private func scanBrowsers() {
        isDetecting = true
        Task.detached(priority: .userInitiated) {
            let importer = BrowserImporterService.shared
            var results: [ImportBrowserSource: BrowserDetectionStatus] = [:]
            for source in ImportBrowserSource.allCases {
                results[source] = importer.detectStatus(for: source)
            }
            await MainActor.run {
                detectionStatuses = results
                isDetecting = false
                if selectedSources.isEmpty {
                    for source in ImportBrowserSource.allCases {
                        if case let .available(bookmarks, history, _) = results[source], bookmarks > 0 || history > 0 {
                            selectedSources.insert(source)
                        }
                    }
                }
            }
        }
    }

    private func toggleSource(_ source: ImportBrowserSource) {
        let status = detectionStatuses[source] ?? .notInstalled
        if source == .safari, case .needsPermission = status, safariCustomFileURL == nil {
            authorizeSafariBookmarks()
            return
        }
        guard status.isImportable else { return }
        if selectedSources.contains(source) {
            selectedSources.remove(source)
        } else {
            selectedSources.insert(source)
        }
        errorMessage = nil
    }

    private func authorizeSafariBookmarks() {
        let importer = BrowserImporterService.shared
        guard let url = importer.requestSafariBookmarkAccess() else { return }
        do {
            let payload = try importer.loadPayload(for: .safari, customFileURL: url)
            safariCustomFileURL = url
            if payload.totalItemCount == 0 {
                detectionStatuses[.safari] = .empty
                selectedSources.remove(.safari)
            } else {
                detectionStatuses[.safari] = .available(
                    bookmarks: payload.bookmarkCount,
                    history: payload.historyCount,
                    spaceCount: nil
                )
                selectedSources.insert(.safari)
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importSelectedBrowsers() {
        let orderedSources = ImportBrowserSource.allCases.filter { selectedSources.contains($0) }
        guard !orderedSources.isEmpty else { return }
        let destination = Self.resolveDestination(
            option: destinationOption,
            mergedName: mergedSpaceName,
            existingContainerID: effectiveExistingContainerID
        )
        let safariURL = safariCustomFileURL
        runImportTask {
            let payloads = try await Task.detached(priority: .userInitiated) {
                try Self.loadPayloads(for: orderedSources, safariCustomFileURL: safariURL)
            }.value
            guard !payloads.isEmpty else {
                throw BrowserImporterError.invalidFormat(
                    L10n.string("No importable data was found in the selected browsers.")
                )
            }
            return try await BrowserImporterService.shared.applyImport(
                payloads: payloads,
                destination: destination,
                in: modelContext
            ) { importProgress = 0.1 + $0 * 0.9 }
        }
    }

    private func importHTMLFile() {
        let importer = BrowserImporterService.shared
        guard let fileURL = importer.requestHTMLBookmarkFile() else { return }
        let destination = Self.resolveDestination(
            option: destinationOption,
            mergedName: mergedSpaceName,
            existingContainerID: effectiveExistingContainerID
        )
        runImportTask {
            let items = try await Task.detached(priority: .userInitiated) {
                try BrowserImporterService.shared.loadItems(fromFile: fileURL)
            }.value
            guard !items.isEmpty else {
                throw BrowserImporterError.invalidFormat(L10n.string("No bookmarks found in the selected file."))
            }
            let payload = Self.htmlPayload(fileURL: fileURL, items: items)
            return try await importer.applyImport(
                payloads: [payload],
                destination: destination,
                in: modelContext
            ) { importProgress = 0.15 + $0 * 0.85 }
        }
    }

    private func runImportTask(_ work: @escaping @MainActor () async throws -> BrowserImportSummary) {
        isImporting = true
        importProgress = 0.05
        errorMessage = nil
        statusBanner = nil
        Task { @MainActor in
            do {
                let summary = try await work()
                let message = Self.formattedImportSummary(summary)
                isImporting = false
                importProgress = 1
                statusBanner = message
                toastManager.show(message, icon: .system("checkmark.circle.fill"))
            } catch {
                isImporting = false
                importProgress = 0
                errorMessage = error.localizedDescription
            }
        }
    }

    private func importPasswordsCSV() {
        errorMessage = nil
        PasswordCSVTransferHelper.importCSV(into: effectiveExistingContainerID) { result in
            switch result {
            case let .success(summary):
                let message = L10n.format(
                    "Passwords imported: added %lld, updated %lld, skipped %lld.",
                    summary.addedCount,
                    summary.updatedCount,
                    summary.skippedCount
                )
                statusBanner = message
                toastManager.show(message, icon: .system("checkmark.circle.fill"))
            case let .failure(error):
                errorMessage = error.localizedDescription
            }
        }
    }

    private static func loadPayloads(
        for sources: [ImportBrowserSource],
        safariCustomFileURL: URL?
    ) throws -> [BrowserImportPayload] {
        let importer = BrowserImporterService.shared
        var loaded: [BrowserImportPayload] = []
        for source in sources {
            if source == .safari, let customURL = safariCustomFileURL {
                let payload = try importer.loadPayload(for: .safari, customFileURL: customURL)
                if payload.totalItemCount > 0 { loaded.append(payload) }
                continue
            }
            do {
                let payload = try importer.loadPayload(for: source)
                if payload.totalItemCount > 0 { loaded.append(payload) }
            } catch BrowserImporterError.permissionDenied where source == .safari {
                continue
            }
        }
        return loaded
    }

    static func resolveDestination(
        option: ImportDestinationOption,
        mergedName: String,
        existingContainerID: UUID?
    ) -> ImportDestinationMode {
        switch option {
        case .separateSpaces:
            return .separateSpaces
        case .mergedNewSpace:
            return .mergedNewSpace(name: mergedName, emoji: "📦")
        case .existingSpace:
            return existingContainerID.map { .existingSpace(containerID: $0) } ?? .separateSpaces
        }
    }

    static func htmlPayload(fileURL: URL, items: [ImportedBookmarkItem]) -> BrowserImportPayload {
        let rawName = fileURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let spaceName = rawName.isEmpty ? L10n.string("Imported") : rawName
        return BrowserImportPayload(
            source: .safari,
            spaces: [ImportedSpaceBundle(name: spaceName, emoji: "🔖", items: items)]
        )
    }

    static func formattedImportSummary(_ summary: BrowserImportSummary) -> String {
        if summary.importedItemsCount > 0, summary.importedHistoryCount > 0 {
            return L10n.format(
                "Imported %lld bookmarks · %lld history",
                summary.importedItemsCount,
                summary.importedHistoryCount
            )
        }
        if summary.importedHistoryCount > 0 {
            return L10n.format("Imported %lld history items", summary.importedHistoryCount)
        }
        if summary.createdSpacesCount > 0 {
            return L10n.format(
                "Imported %lld items into %lld Space(s)",
                summary.importedItemsCount,
                summary.createdSpacesCount
            )
        }
        return L10n.format("Imported %lld items", summary.importedItemsCount)
    }
}

private struct BrowserImportSourceCard: View {
    let source: ImportBrowserSource
    let status: BrowserDetectionStatus
    let isSelected: Bool
    let needsAuth: Bool
    let isDisabled: Bool
    let action: () -> Void

    @Environment(\.theme) private var theme

    private var statusText: String {
        switch status {
        case let .available(bookmarks, history, _):
            if bookmarks > 0, history > 0 {
                return L10n.format("%lld bookmarks · %lld history", bookmarks, history)
            }
            if history > 0 { return L10n.format("%lld history found", history) }
            return L10n.format("%lld bookmarks found", bookmarks)
        case .needsPermission: return L10n.string("Authorize")
        case .notInstalled: return L10n.string("Not detected")
        case .empty: return L10n.string("No data found")
        }
    }

    var body: some View {
        let isActive = status.isImportable || needsAuth
        Button(action: action) {
            HStack(spacing: 10) {
                BrowserSourceIcon(
                    source: source,
                    size: 20,
                    fallbackForeground: status.isImportable ? theme.foreground : theme.mutedForeground
                )
                .opacity(isActive ? 1.0 : 0.5)

                VStack(alignment: .leading, spacing: 2) {
                    Text(source.displayName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isActive ? theme.foreground : theme.mutedForeground)
                        .lineLimit(1)
                    Text(statusText)
                        .font(.system(size: 11))
                        .foregroundStyle(needsAuth ? theme.accent : theme.mutedForeground)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if !needsAuth {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15))
                        .foregroundStyle(isSelected ? theme.accent : theme.border)
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? theme.mutedBackground.opacity(0.9) : theme.mutedBackground.opacity(0.45))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isSelected ? theme.accent : theme.border.opacity(0.7), lineWidth: isSelected ? 1.5 : 0.75)
            )
            .opacity(isActive ? 1.0 : 0.55)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}
