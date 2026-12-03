import EverviewCore
import SwiftUI

/// "Describe a view." — shown until the first theme is set.
struct FirstRunView: View {
    @Environment(AppState.self) private var app
    @State private var description = ""
    @FocusState private var fieldFocused: Bool

    private let suggestions = ["forests", "dunes", "architecture", "ocean"]

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 10) {
                Image("Mark").resizable().scaledToFit().frame(width: 40, height: 40)
                Text("Describe a view.")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color.evText)
                Text("We'll find it and keep it fresh.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.evSecondary)
            }
            Spacer()

            VStack(spacing: 12) {
                TextField("misty mountain lakes at dawn", text: $description)
                    .focused($fieldFocused)
                    .onSubmit(start)
                    .fieldBackground(height: 38)

                HStack(spacing: 4) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button { description = suggestion } label: {
                            Text(suggestion)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.evText)
                                .padding(.horizontal, 10)
                                .frame(height: 26)
                                .overlay(Capsule().stroke(Color.evStroke))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }

                VStack(spacing: 6) {
                    SectionLabel("Every")
                    IntervalChips(selection: app.settings.interval) { app.setInterval($0) }
                }
                .padding(.top, 14)

                if let error = app.errorMessage { ErrorText(message: error) }

                Button(action: start) {
                    Text("Start")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(Color.evAccent, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(trimmed.isEmpty ? 0.5 : 1)
                .disabled(trimmed.isEmpty)
                .padding(.top, 8)
            }
        }
        .frame(height: Layout.fullHeight - Layout.padding * 2)
        .onAppear { fieldFocused = true }
    }

    private var trimmed: String { description.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func start() {
        guard !trimmed.isEmpty else { return }
        let text = trimmed
        Task { await app.start(text) }
    }
}
