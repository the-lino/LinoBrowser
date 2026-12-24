import SwiftUI

struct URLBarExtensionsButton: View {
    let spaceID: UUID
    let isPrivate: Bool
    let foregroundColor: Color

    @ObservedObject private var store = WebExtensionStore.shared

    private var enabledExtensions: [WebExtensionRecord] {
        _ = store.versionToken
        return store.enabledExtensions(for: spaceID, isPrivate: isPrivate)
    }

    var body: some View {
        if #available(macOS 15.4, *), !enabledExtensions.isEmpty {
            Menu {
                ForEach(enabledExtensions) { ext in
                    Button {
                        Task { @MainActor in
                            await WebExtensionManager.shared.openPopup(for: ext, isPrivate: isPrivate)
                        }
                    } label: {
                        Label(ext.name, systemImage: "puzzlepiece.extension")
                    }

                    Button {
                        Task { @MainActor in
                            await WebExtensionManager.shared.openOptionsPage(for: ext, isPrivate: isPrivate)
                        }
                    } label: {
                        Label("\(ext.name) — Options", systemImage: "slider.horizontal.3")
                    }

                    if ext.id != enabledExtensions.last?.id {
                        Divider()
                    }
                }
            } label: {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(foregroundColor)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Extensions")
        }
    }
}
