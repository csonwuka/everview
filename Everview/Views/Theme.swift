import EverviewCore
import SwiftUI

/// Design tokens from the Everview mockups.
extension Color {
    static let evBackground = Color(hex: 0xF6F5F2)
    static let evAccent = Color(hex: 0x5F6B57)
    static let evTan = Color(hex: 0xD4C4A8)
    static let evText = Color(hex: 0x3C3C3E)
    static let evSecondary = Color(hex: 0x6B6B6E)
    static let evFill = Color(hex: 0xEBEAE6)
    static let evPlaceholder = Color(hex: 0xE5E5E3)
    static let evStroke = Color(hex: 0xDCDBD7)

    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

enum Layout {
    static let popoverWidth: CGFloat = 320
    static let fullHeight: CGFloat = 560
    static let padding: CGFloat = 17
    static let radius: CGFloat = 10
}

// MARK: - Components

/// "☀ everview" with a status on the right.
struct PopoverHeader: View {
    @Environment(AppState.self) private var app
    var status: String
    var statusColor: Color = .evSecondary

    var body: some View {
        HStack(spacing: 8) {
            SunriseMark(animating: app.isBusy) // the sun sets and rises while photos are being found
            (Text("ever").foregroundColor(.evText) + Text("view").foregroundColor(.evAccent))
                .font(.system(size: 13, weight: .bold))
            Spacer()
            Text(status)
                .font(.system(size: 11))
                .foregroundStyle(statusColor)
        }
    }
}

struct SectionLabel: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Color.evSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Rounded, borderless text field on the light gray fill.
struct FieldBackground: ViewModifier {
    var height: CGFloat = 34

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(Color.evText)
            .padding(.horizontal, 10)
            .frame(height: height)
            .background(Color.evFill, in: RoundedRectangle(cornerRadius: 8))
    }
}

extension View {
    func fieldBackground(height: CGFloat = 34) -> some View { modifier(FieldBackground(height: height)) }
}

/// 30m · 1h · 3h · 6h · 12h · 1d · 1w
struct IntervalChips: View {
    var selection: RotationInterval
    var onSelect: (RotationInterval) -> Void

    var body: some View {
        HStack(spacing: 3) {
            ForEach(RotationInterval.allCases) { interval in
                let selected = interval == selection
                Button { onSelect(interval) } label: {
                    Text(interval.label)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundStyle(Color.evText)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(selected ? Color.evTan : Color.evFill, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// Wallpaper preview, or the photo placeholder from the mockups.
struct PhotoPreview: View {
    var photo: Photo?

    var body: some View {
        RoundedRectangle(cornerRadius: Layout.radius)
            .fill(Color.evPlaceholder)
            .overlay {
                if let photo {
                    AsyncImage(url: photo.previewURL) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            placeholderIcon
                        }
                    }
                } else {
                    placeholderIcon
                }
            }
            .frame(height: 160)
            .clipShape(RoundedRectangle(cornerRadius: Layout.radius))
    }

    private var placeholderIcon: some View {
        Image(systemName: "photo")
            .font(.system(size: 22, weight: .light))
            .foregroundStyle(Color.evSecondary.opacity(0.6))
    }
}

/// The "Next" strip: four thumbnails and a "+N" tile.
struct UpcomingStrip: View {
    var photos: [Photo]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<5, id: \.self) { index in
                tile(index)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(Color.evPlaceholder.opacity(index.isMultiple(of: 2) ? 1 : 0.7))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    @ViewBuilder
    private func tile(_ index: Int) -> some View {
        if index == 4, photos.count > 5 {
            Text("+\(photos.count - 4)")
                .font(.system(size: 11))
                .foregroundStyle(Color.evSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.evFill)
        } else if index < photos.count {
            AsyncImage(url: photos[index].thumbURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.clear
            }
        } else {
            Color.clear
        }
    }
}

/// Settings · Quit
struct PopoverFooter: View {
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(spacing: 8) {
            Divider().overlay(Color.evStroke)
            HStack(spacing: 6) {
                if app.route == .settings {
                    footerButton("Home", systemImage: "house") { app.route = .home }
                } else {
                    footerButton("Settings", systemImage: "gearshape") { app.route = .settings }
                }
                footerButton("Quit", systemImage: "power") {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private func footerButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12))
                .foregroundStyle(Color.evText)
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(Color.evFill, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ErrorText: View {
    var message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.system(size: 11))
            .foregroundStyle(Color(hex: 0x9A4B3C))
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}
