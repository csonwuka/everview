import SwiftUI

/// Root of the menu bar popover.
///
/// It works like a tiny app with two pages: home (which itself has three states from the design)
/// and settings. `app.route` decides which page is showing; settings slides in from the right.
struct PopoverView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        ZStack {
            switch app.route {
            case .home:
                home
                    .transition(.move(edge: .leading).combined(with: .opacity))
            case .settings:
                SettingsView()
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(Layout.padding)
        .frame(width: Layout.popoverWidth)
        .background(Color.evBackground)
        .clipped()
        .environment(\.colorScheme, .light) // the design is light-only
        .animation(.easeInOut(duration: 0.25), value: app.route)
        .animation(.easeInOut(duration: 0.2), value: app.screen)
    }

    @ViewBuilder
    private var home: some View {
        switch app.screen {
        case .firstRun:
            FirstRunView()
        case .finding(let progress):
            FindingView(progress: progress)
        case .rotating:
            RotatingView()
        }
    }
}
