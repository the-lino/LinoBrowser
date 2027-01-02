import AppKit
import SwiftUI

struct SearchEngineSettingsView: View {
    @Environment(\.theme) private var theme
    @ObservedObject private var settings = SettingsStore.shared
    @StateObject private var searchEngineService = SearchEngineService()

    @State private var showingAddForm = false
    @State private var newEngineName = ""
    @State private var newEngineURL = ""
    @State private var newEngineAliases = ""
    @State private var newEngineIsAI = false

    private var isValidURL: Bool {
        newEngineURL
            .contains("{query}")
            && URL(string: newEngineURL.replacingOccurrences(of: "{query}", with: "test")) != nil
    }

    private func cleanLabel(_ key: String) -> String {
        L10n.string(key).trimmingCharacters(in: CharacterSet(charactersIn: ":："))
    }

    var body: some View {
        let conventionalEngines = searchEngineService.builtInSearchEngines.filter { !$0.isAIChat }
        let aiEngines = searchEngineService.builtInSearchEngines.filter(\.isAIChat)
        let hasCustomEngines = !settings.customSearchEngines.isEmpty

        SettingsSection {
            if showingAddForm {
                SettingsCard(header: "Add New Search Engine") {
                    VStack(alignment: .leading, spacing: 10) {
                        LinoInput(
                            text: $newEngineName,
                            placeholder: "Search Engine Name",
                            label: cleanLabel("Name:"),
                            size: .sm
                        )

                        LinoInput(
                            text: $newEngineURL,
                            placeholder: "https://example.com/search?q={query}",
                            label: cleanLabel("URL:"),
                            error: (!newEngineURL.isEmpty && !isValidURL)
                                ? "URL must contain {query} and be a valid URL"
                                : nil,
                            size: .sm
                        )

                        LinoInput(
                            text: $newEngineAliases,
                            placeholder: "e.g., ddg, duck",
                            label: cleanLabel("Aliases:"),
                            size: .sm
                        )

                        SettingsToggleRow(title: "AI Chat Engine", isOn: $newEngineIsAI)

                        HStack(spacing: 8) {
                            Spacer()
                            LinoButton(label: "Cancel", variant: .secondary, size: .sm) {
                                cancelForm()
                            }
                            LinoButton(
                                label: "Save",
                                variant: .default,
                                size: .sm,
                                isDisabled: newEngineName.isEmpty || !isValidURL
                            ) {
                                saveSearchEngine()
                            }
                        }
                        .padding(.top, 4)
                    }
                }
            }

            if !conventionalEngines.isEmpty {
                SettingsCard(showDivider: !aiEngines.isEmpty || hasCustomEngines) {
                    HStack(alignment: .center, spacing: 12) {
                        Text(L10n.string("Conventional Search Engines"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.foreground)

                        Spacer()

                        LinoButton(
                            label: showingAddForm ? "Cancel" : "Add Custom Engine",
                            variant: .secondary,
                            size: .sm,
                            leadingIcon: showingAddForm ? nil : "plus",
                            height: 28
                        ) {
                            if showingAddForm {
                                cancelForm()
                            } else {
                                showingAddForm = true
                            }
                        }
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(conventionalEngines.enumerated()), id: \.element.name) { index, engine in
                            if index > 0 {
                                SettingsListDivider(leadingInset: 28)
                            }
                            BuiltInSearchEngineRow(
                                engine: engine,
                                isDefault: settings.globalDefaultSearchEngine == engine.name
                                    || (settings.globalDefaultSearchEngine == nil && engine.name == "Google"),
                                onSetAsDefault: {
                                    if engine.name == "Google" {
                                        settings.globalDefaultSearchEngine = nil
                                    } else {
                                        settings.globalDefaultSearchEngine = engine.name
                                    }
                                }
                            )
                        }
                    }
                }
            }

            if !aiEngines.isEmpty {
                SettingsCard(header: "AI Search Engines", showDivider: hasCustomEngines) {
                    VStack(spacing: 0) {
                        ForEach(Array(aiEngines.enumerated()), id: \.element.name) { index, engine in
                            if index > 0 {
                                SettingsListDivider(leadingInset: 28)
                            }
                            BuiltInSearchEngineRow(
                                engine: engine,
                                isDefault: settings.globalDefaultSearchEngine == engine.name,
                                onSetAsDefault: {
                                    settings.globalDefaultSearchEngine = engine.name
                                }
                            )
                        }
                    }
                }
            }

            if hasCustomEngines {
                SettingsCard(header: "Custom Search Engines", showDivider: false) {
                    VStack(spacing: 0) {
                        ForEach(Array(settings.customSearchEngines.enumerated()), id: \.element.id) { index, engine in
                            if index > 0 {
                                SettingsListDivider(leadingInset: 28)
                            }
                            CustomSearchEngineRow(
                                engine: engine,
                                onDelete: {
                                    if settings.globalDefaultSearchEngine == engine.name {
                                        settings.globalDefaultSearchEngine = nil
                                    }
                                    settings.removeCustomSearchEngine(withId: engine.id)
                                },
                                onSetAsDefault: {
                                    settings.globalDefaultSearchEngine = engine.name
                                },
                                isDefault: settings.globalDefaultSearchEngine == engine.name,
                                settings: settings
                            )
                        }
                    }
                }
            }
        }
    }

    private func clearForm() {
        newEngineName = ""
        newEngineURL = ""
        newEngineAliases = ""
        newEngineIsAI = false
    }

    private func cancelForm() {
        clearForm()
        showingAddForm = false
    }

    private func populateForm(with engine: CustomSearchEngine) {
        newEngineName = engine.name
        newEngineURL = engine.searchURL
        newEngineAliases = engine.aliases.joined(separator: ", ")
        showingAddForm = false
    }

    private func saveSearchEngine() {
        let aliasesList =
            newEngineAliases
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

        CustomSearchEngine.createWithFavicon(
            name: newEngineName,
            searchURL: newEngineURL,
            aliases: aliasesList,
            isAIChat: newEngineIsAI
        ) { [weak settings] engine in
            settings?.addCustomSearchEngine(engine)
        }

        clearForm()
        showingAddForm = false
    }
}

struct BuiltInSearchEngineRow: View {
    let engine: SearchEngine
    let isDefault: Bool
    let onSetAsDefault: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: onSetAsDefault) {
            HStack(spacing: 10) {
                if !engine.icon.isEmpty, NSImage(named: engine.icon) != nil {
                    Image(engine.icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 18, height: 18)
                } else {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(engine.color.opacity(0.88))
                        .frame(width: 18, height: 18)
                        .overlay(
                            Text(String(engine.name.first ?? "S"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                        )
                }

                Text(engine.name)
                    .font(.system(size: 13, weight: isDefault ? .medium : .regular))
                    .foregroundStyle(theme.foreground)

                Spacer()

                if isDefault {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.accent)
                } else if isHovered {
                    Text(L10n.string("Default"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.mutedForeground)
                }
            }
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? theme.foreground.opacity(0.035) : .clear)
                    .padding(.horizontal, -8)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

struct CustomSearchEngineRow: View {
    let engine: CustomSearchEngine
    let onDelete: () -> Void
    let onSetAsDefault: () -> Void
    let isDefault: Bool
    let settings: SettingsStore

    @Environment(\.theme) private var theme
    @State private var isHovered = false
    @State private var isEditing = false
    @State private var editName = ""
    @State private var editURL = ""
    @State private var editAliases = ""
    @State private var editIsAI = false

    private var isValidEditURL: Bool {
        editURL.contains("{query}")
            && URL(string: editURL.replacingOccurrences(of: "{query}", with: "test")) != nil
    }

    private func cleanLabel(_ key: String) -> String {
        L10n.string(key).trimmingCharacters(in: CharacterSet(charactersIn: ":："))
    }

    var body: some View {
        VStack(spacing: 0) {
            if isEditing {
                VStack(alignment: .leading, spacing: 10) {
                    LinoInput(
                        text: $editName,
                        placeholder: "Search Engine Name",
                        label: cleanLabel("Name:"),
                        size: .sm
                    )

                    LinoInput(
                        text: $editURL,
                        placeholder: "https://example.com/search?q={query}",
                        label: cleanLabel("URL:"),
                        error: (!editURL.isEmpty && !isValidEditURL)
                            ? "URL must contain {query} and be a valid URL"
                            : nil,
                        size: .sm
                    )

                    LinoInput(
                        text: $editAliases,
                        placeholder: "e.g., ddg, duck",
                        label: cleanLabel("Aliases:"),
                        size: .sm
                    )

                    SettingsToggleRow(title: "AI Chat Engine", isOn: $editIsAI)

                    HStack(spacing: 8) {
                        Spacer()
                        LinoButton(label: "Cancel", variant: .secondary, size: .sm) {
                            cancelEdit()
                        }
                        LinoButton(
                            label: "Update",
                            variant: .default,
                            size: .sm,
                            isDisabled: editName.isEmpty || !isValidEditURL
                        ) {
                            saveEdit()
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(.leading, 12)
                .padding(.vertical, 12)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(theme.foreground.opacity(0.10))
                        .frame(width: 1.5)
                }
            } else {
                HStack(spacing: 10) {
                    Button(action: onSetAsDefault) {
                        HStack(spacing: 10) {
                            if let favicon = engine.favicon {
                                Image(nsImage: favicon)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 18, height: 18)
                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            } else {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(theme.foreground.opacity(0.08))
                                    .frame(width: 18, height: 18)
                            }

                            Text(engine.name)
                                .font(.system(size: 13, weight: isDefault ? .medium : .regular))
                                .foregroundStyle(theme.foreground)

                            if engine.isAIChat {
                                Text("AI")
                                    .font(.system(size: 11))
                                    .foregroundStyle(theme.mutedForeground)
                            }

                            Spacer()

                            if isDefault {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: 6) {
                        SettingsInlineIconButton(systemName: "pencil", helpText: "Edit") {
                            startEdit()
                        }
                        SettingsInlineIconButton(systemName: "trash", helpText: "Delete", tint: theme.destructive.opacity(0.85)) {
                            onDelete()
                        }
                    }
                    .opacity(isHovered ? 1 : 0.85)
                }
                .frame(height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isHovered ? theme.foreground.opacity(0.035) : .clear)
                        .padding(.horizontal, -8)
                )
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
                .animation(.easeOut(duration: 0.12), value: isHovered)
            }
        }
        .onAppear {
            populateEditFields()
        }
    }

    private func startEdit() {
        populateEditFields()
        isEditing = true
    }

    private func cancelEdit() {
        isEditing = false
        populateEditFields()
    }

    private func populateEditFields() {
        editName = engine.name
        editURL = engine.searchURL
        editAliases = engine.aliases.joined(separator: ", ")
        editIsAI = engine.isAIChat
    }

    private func saveEdit() {
        let aliasesList =
            editAliases
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

        if editURL != engine.searchURL {
            CustomSearchEngine.createWithFavicon(
                id: engine.id,
                name: editName,
                searchURL: editURL,
                aliases: aliasesList,
                isAIChat: editIsAI
            ) { [weak settings] updatedEngine in
                settings?.updateCustomSearchEngine(updatedEngine)
            }
        } else {
            let updatedEngine = CustomSearchEngine(
                id: engine.id,
                name: editName,
                searchURL: editURL,
                aliases: aliasesList,
                faviconData: engine.faviconData,
                faviconBackgroundColorData: engine.faviconBackgroundColorData,
                isAIChat: editIsAI
            )
            settings.updateCustomSearchEngine(updatedEngine)
        }

        isEditing = false
    }
}
