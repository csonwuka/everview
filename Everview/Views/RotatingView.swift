import EverviewCore
import SwiftUI

/// Main state: current wallpaper, controls, theme, interval, queue and lock screen.
struct RotatingView: View {
    @Environment(AppState.self) private var app
    @State private var description = ""
    @State private var lockDescription = ""

    var body: some View {
        VStack(spacing: 14) {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                PopoverHeader(status: status(now: context.date))
            }

            VStack(spacing: 8) {
                PhotoPreview(photo: app.wallpaper.current)
                HStack(spacing: 4) {
                    credit
                    Spacer()
                    controlButton("chevron.left", help: "Previous") { Task { await app.previous() } }
                        .disabled(!app.wallpaper.canGoBack)
                    controlButton(app.scheduler.isPaused ? "play.fill" : "pause.fill",
                                  help: app.scheduler.isPaused ? "Resume" : "Pause") { app.togglePause() }
                    controlButton("chevron.right", help: "Next") { Task { await app.next() } }
                }
            }

            themeField

            VStack(spacing: 6) {
                SectionLabel("Every")
                IntervalChips(selection: app.settings.interval) { app.setInterval($0) }
            }

            VStack(spacing: 6) {
                SectionLabel("Next")
                UpcomingStrip(photos: app.wallpaper.upcoming)
            }

            lockScreenSection

            PopoverFooter()
                .padding(.top, 2)
        }
        .onAppear {
            description = app.wallpaper.themeDescription
            lockDescription = app.lockScreen.themeDescription
        }
        .onChange(of: app.wallpaper.themeDescription) { _, new in description = new }
    }

    // MARK: - Pieces

    private func status(now: Date) -> String {
        if app.scheduler.isPaused { return "Paused" }
        guard let next = app.scheduler.nextFire else { return "" }
        return "Next in \(Scheduler.shortDuration(until: next, now: now))"
    }

    @ViewBuilder
    private var credit: some View {
        if let photo = app.wallpaper.current {
            HStack(spacing: 0) {
                if let url = photo.photographerURL {
                    Link(photo.photographer, destination: url)
                } else {
                    Text(photo.photographer)
                }
                Text(" · ")
                if let url = photo.pageURL {
                    Link(photo.source, destination: url)
                } else {
                    Text(photo.source)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(Color.evSecondary)
            .tint(Color.evSecondary)
            .lineLimit(1)
        }
    }

    private func controlButton(_ systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.evText)
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var themeField: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                TextField("Describe a view", text: $description)
                    .onSubmit(changeTheme)
                    .fieldBackground()
                Button(action: changeTheme) {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.evAccent, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Find photos for this description")
            }
            if let error = app.errorMessage { ErrorText(message: error) }
        }
    }

    private var lockScreenSection: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Lock screen")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.evText)
                Text("Beta")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.evAccent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .overlay(Capsule().stroke(Color.evAccent.opacity(0.5)))
                    .help("macOS has no official way to set a separate lock screen picture. Everview swaps the wallpaper while your Mac is locked.")
                Spacer()
                Toggle("Lock screen", isOn: Binding(
                    get: { app.settings.lockScreenEnabled },
                    set: { app.setLockScreenEnabled($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(Color.evAccent)
                .labelsHidden()
            }

            if app.settings.lockScreenEnabled {
                HStack(spacing: 6) {
                    TextField("cabin in fresh snow", text: $lockDescription)
                        .onSubmit(changeLockTheme)
                        .fieldBackground()
                        .overlay(alignment: .trailing) {
                            if app.lockScreen.isFinding {
                                ProgressView().controlSize(.small).padding(.trailing, 8)
                            }
                        }
                    if let photo = app.lockScreen.current {
                        AsyncImage(url: photo.thumbURL) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.evPlaceholder
                        }
                        .frame(width: 48, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .help("Photo by \(photo.photographer) · \(photo.source)")
                    }
                }
                if let error = app.lockErrorMessage { ErrorText(message: error) }
            }
        }
    }

    private func changeTheme() {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != app.wallpaper.themeDescription else { return }
        Task { await app.start(text) }
    }

    private func changeLockTheme() {
        let text = lockDescription
        Task { await app.setLockDescription(text) }
    }
}
