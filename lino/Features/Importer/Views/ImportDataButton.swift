import SwiftData
import SwiftUI

struct ImportDataButton: View {
    @Environment(\.openWindow) private var openWindow

    private func openImportSheet() {
        SettingsNavigationState.shared.preferredImportContainerID = nil
        SettingsNavigationState.shared.shouldPresentBrowserImportSheet = true
        UserDefaults.standard.set(
            SettingsTab.general.rawValue,
            forKey: SettingsContentView.selectedTabDefaultsKey
        )
        openWindow(id: "settings")
    }

    private func importPasswordsCSV() {
        PasswordCSVTransferHelper.importCSVWithToast()
    }

    private func importFrom(source: ImportBrowserSource) {
        Task { @MainActor in
            let importer = BrowserImporterService.shared
            do {
                let payload: BrowserImportPayload
                do {
                    payload = try await Task.detached(priority: .userInitiated) {
                        try BrowserImporterService.shared.loadPayload(for: source)
                    }.value
                } catch BrowserImporterError.permissionDenied where source == .safari {
                    guard let selectedURL = importer.requestSafariBookmarkAccess() else { return }
                    payload = try await Task.detached(priority: .userInitiated) {
                        try BrowserImporterService.shared.loadPayload(for: .safari, customFileURL: selectedURL)
                    }.value
                }

                guard payload.totalItemCount > 0 else {
                    ToastManager.shared.show(
                        L10n.format("No importable data found in %@.", source.displayName),
                        icon: .system("info.circle")
                    )
                    return
                }

                let container = try ModelConfiguration.createLinoContainer(isPrivate: false)
                let context = ModelContext(container)
                let summary = try await importer.applyImport(
                    payloads: [payload],
                    destination: .separateSpaces,
                    in: context
                )
                ToastManager.shared.show(
                    L10n.format("Imported %lld items from %@", summary.totalImportedCount, source.shortName),
                    icon: .system("checkmark.circle.fill")
                )
            } catch {
                ToastManager.shared.show(error.localizedDescription, icon: .system("exclamationmark.triangle"))
            }
        }
    }

    private func importHTMLFile() {
        Task { @MainActor in
            let importer = BrowserImporterService.shared
            guard let fileURL = importer.requestHTMLBookmarkFile() else { return }
            do {
                let items = try await Task.detached(priority: .userInitiated) {
                    try BrowserImporterService.shared.loadItems(fromFile: fileURL)
                }.value
                guard !items.isEmpty else {
                    ToastManager.shared.show(
                        L10n.string("No bookmarks found in the selected file."),
                        icon: .system("info.circle")
                    )
                    return
                }
                let payload = BrowserImportPayload(
                    source: .safari,
                    spaces: [
                        ImportedSpaceBundle(
                            name: fileURL.deletingPathExtension().lastPathComponent,
                            emoji: "🔖",
                            items: items
                        )
                    ]
                )
                let container = try ModelConfiguration.createLinoContainer(isPrivate: false)
                let context = ModelContext(container)
                let summary = try await importer.applyImport(
                    payloads: [payload],
                    destination: .separateSpaces,
                    in: context
                )
                ToastManager.shared.show(
                    L10n.format("Imported %lld items", summary.importedItemsCount),
                    icon: .system("checkmark.circle.fill")
                )
            } catch {
                ToastManager.shared.show(error.localizedDescription, icon: .system("exclamationmark.triangle"))
            }
        }
    }

    var body: some View {
        Menu(L10n.string("Import Data")) {
            Button(L10n.string("Import Browser Data...")) {
                openImportSheet()
            }
            Divider()
            ForEach(ImportBrowserSource.allCases) { source in
                Button {
                    importFrom(source: source)
                } label: {
                    Label {
                        Text(source.displayName)
                    } icon: {
                        if let icon = source.appIcon {
                            Image(nsImage: icon)
                        } else {
                            Image(systemName: source.symbolName)
                        }
                    }
                }
            }
            Divider()
            Button(L10n.string("HTML Bookmarks...")) { importHTMLFile() }
            Button(L10n.string("Passwords (CSV)...")) { importPasswordsCSV() }
        }
    }
}
