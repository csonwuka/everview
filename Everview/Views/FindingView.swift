import SwiftUI

/// "Finding…" — while a new description's photos are being searched and downloaded.
struct FindingView: View {
    @Environment(AppState.self) private var app
    var progress: Double

    var body: some View {
        VStack(spacing: 14) {
            PopoverHeader(status: "Finding…", statusColor: .evAccent)

            PhotoPreview(photo: nil)

            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    Text(app.wallpaper.themeDescription)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fieldBackground()
                    Button { app.cancelFinding() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.evText)
                            .frame(width: 34, height: 34)
                            .background(Color.evFill, in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Cancel")
                }

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.evFill)
                        Capsule().fill(Color.evAccent).frame(width: proxy.size.width * progress)
                    }
                }
                .frame(height: 3)
                .animation(.easeInOut(duration: 0.4), value: progress)
            }

            VStack(spacing: 6) {
                SectionLabel("Next")
                UpcomingStrip(photos: [])
            }

            Spacer(minLength: 0)
            PopoverFooter()
        }
        .frame(height: Layout.fullHeight - Layout.padding * 2)
    }
}
