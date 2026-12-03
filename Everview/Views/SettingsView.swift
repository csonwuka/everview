import ServiceManagement
import SwiftUI

/// Settings, shown inside the popover in place of the home view (General and Storage sections).
struct SettingsView: View {
    @Environment(AppState.self) private var app
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var storage: (count: Int, bytes: Int64) = (0, 0)
    @State private var confirmingClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 14)

            sectionTitle("General")
            row("Open at login") {
                Toggle("Open at login", isOn: $openAtLogin)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(Color.evAccent)
                    .labelsHidden()
                    .onChange(of: openAtLogin) { _, enabled in setOpenAtLogin(enabled) }
            }
            if let loginError { ErrorText(message: loginError).padding(.bottom, 6) }
            divider
            row("Displays") {
                picker(selection: Binding(get: { app.settings.displayMode }, set: {
                    app.settings.displayMode = $0
                    Task { await app.next() }
                })) {
                    ForEach(DisplayMode.allCases) { Text($0.label).tag($0) }
                }
            }
            divider
            row("Fit") {
                picker(selection: Binding(get: { app.settings.fit }, set: {
                    app.settings.fit = $0
                    app.applyCurrentWallpaper(force: true)
                })) {
                    ForEach(WallpaperFit.allCases) { Text($0.label).tag($0) }
                }
            }

            sectionTitle("Storage").padding(.top, 16)
            row("Save to") {
                HStack(spacing: 8) {
                    Text(abbreviated(app.settings.saveDirectory))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.evSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(app.settings.saveDirectory.path)
                    smallButton("Change", action: chooseFolder)
                }
            }
            divider
            row("Keep") {
                picker(selection: Binding(get: { app.settings.keepCount }, set: {
                    app.setKeepCount($0)
                    refreshStorage()
                })) {
                    ForEach(AppSettings.keepChoices, id: \.self) { count in
                        Text(count == 0 ? "All" : "Last \(count)").tag(count)
                    }
                }
            }
            divider
            downloadsRow

            Spacer(minLength: 12)
            PopoverFooter()
        }
        .frame(height: Layout.fullHeight - Layout.padding * 2)
        .onAppear(perform: refreshStorage)
        .onExitCommand { goBack() } // Esc
    }

    // MARK: - Pieces

    private var header: some View {
        HStack(spacing: 6) {
            Button(action: goBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.evText)
                    .frame(width: 26, height: 26)
                    .background(Color.evFill, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Back")
            .accessibilityLabel("Back")

            Text("Settings")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color.evText)
            Spacer()
        }
    }

    /// "Clear" asks for confirmation inline, because dialogs don't attach well to a menu bar panel.
    @ViewBuilder
    private var downloadsRow: some View {
        if confirmingClear {
            row("Delete \(storage.count) photos?") {
                HStack(spacing: 6) {
                    smallButton("Cancel") { confirmingClear = false }
                    Button {
                        app.clearDownloads()
                        confirmingClear = false
                        refreshStorage()
                    } label: {
                        Text("Delete")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(Color(hex: 0x9A4B3C), in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } else {
            row("Downloaded photos") {
                HStack(spacing: 10) {
                    Text("\(storage.count) · \(ByteCountFormatter.string(fromByteCount: storage.bytes, countStyle: .file))")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.evSecondary)
                    Button("Clear") { confirmingClear = true }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.evAccent)
                        .font(.system(size: 12, weight: .medium))
                        .disabled(storage.count == 0)
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11))
            .foregroundStyle(Color.evSecondary)
            .padding(.bottom, 2)
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Color.evText)
                .layoutPriority(1)
            Spacer(minLength: 4)
            content()
        }
        .frame(minHeight: 38)
    }

    private func picker<Value: Hashable, Content: View>(
        selection: Binding<Value>, @ViewBuilder content: () -> Content
    ) -> some View {
        Picker("", selection: selection, content: content)
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Color.evText)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Color.evFill, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var divider: some View {
        Divider().overlay(Color.evStroke)
    }

    // MARK: - Actions

    private func goBack() {
        confirmingClear = false
        app.route = .home
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginError = nil
        } catch {
            loginError = "Couldn't change login item: \(error.localizedDescription)"
            openAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = app.settings.saveDirectory
        panel.prompt = "Choose"
        // The popover floats at pop-up-menu level; put the folder picker above it.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        if panel.runModal() == .OK, let url = panel.url {
            app.changeSaveDirectory(to: url)
            refreshStorage()
        }
    }

    private func refreshStorage() {
        let result = app.store.storedSize()
        storage = (result.count, result.bytes)
    }

    private func abbreviated(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}
