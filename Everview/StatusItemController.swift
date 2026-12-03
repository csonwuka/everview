import AppKit
import SwiftUI

/// The menu bar icon and the popover panel under it.
///
/// SwiftUI's built-in `MenuBarExtra` can't highlight its icon while open, so this small AppKit class
/// does the job instead: an `NSStatusItem` (the icon) plus a borderless panel that hosts the SwiftUI
/// `PopoverView`. Clicking the icon toggles the panel; clicking anywhere else or pressing Esc closes it.
@MainActor
final class StatusItemController: NSObject, NSWindowDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let panel: PopoverPanel
    private let hosting: NSHostingController<AnyView>
    private let app: AppState
    private var outsideClickMonitor: Any?
    private var observers: [NSObjectProtocol] = []

    /// True while the panel is open (the icon is drawn blue instead of as a template).
    private var isOpen = false
    /// Redraws the icon ~30 times a second while the sunrise animation runs.
    private var animationTimer: Timer?
    /// When work has finished: the moment the current loop ends and the animation can stop.
    private var animationStopsAt: Date?

    /// Gap between the menu bar and the top of the panel.
    private let gap: CGFloat = 4

    init(app: AppState) {
        self.app = app
        hosting = NSHostingController(rootView: AnyView(PopoverView().environment(app)))
        // Let the panel grow and shrink with the SwiftUI content (e.g. when the lock screen field appears).
        hosting.sizingOptions = [.preferredContentSize]

        panel = PopoverPanel(
            contentRect: NSRect(x: 0, y: 0, width: Layout.popoverWidth, height: Layout.fullHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        super.init()

        panel.contentViewController = hosting
        panel.level = .popUpMenu
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.hide() }

        // Rounded corners like the design.
        hosting.view.wantsLayer = true
        hosting.view.layer?.cornerRadius = 12
        hosting.view.layer?.masksToBounds = true

        if let button = statusItem.button {
            button.image = icon(sink: 0) // template image: adapts to light/dark menu bars
            button.setAccessibilityLabel("Everview")
            button.target = self
            button.action = #selector(togglePanel)
            // React on mouse *down*, like system menu bar items.
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }

        // Close when the user switches to another app.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        })

        observeBusy()
    }

    // MARK: - Show / hide

    @objc private func togglePanel() {
        panel.isVisible ? hide() : show()
    }

    func show() {
        position()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        position()
        setHighlighted(true)

        // Clicks in other apps (or on the desktop) close the panel. Clicks inside Everview's own
        // windows, like the folder picker, don't reach this monitor, so they keep it open.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        setHighlighted(false)
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }

    /// Point size of the menu bar icon (system icons are roughly 18–22 pt).
    private static let iconSize = NSSize(width: 20, height: 20)
    /// Colour of the icon while the panel is open: macOS's system blue (slightly brighter in dark mode).
    private static var activeColor: NSColor { .systemBlue }

    /// The "active" look of the menu bar icon while the panel is open: the icon turns blue.
    /// When the panel closes it goes back to the normal template icon (white on a dark menu bar).
    private func setHighlighted(_ highlighted: Bool) {
        isOpen = highlighted
        // The button resets its own state when the mouse click finishes, so apply ours just after.
        DispatchQueue.main.async { [weak self] in
            guard let self, let button = self.statusItem.button else { return }
            button.image = self.icon(sink: self.currentSink)
            button.highlight(highlighted)
        }
    }

    /// Draws the menu bar icon with the sun `sink` (0 = up, 1 = set). See `SunriseGlyph`.
    private func icon(sink: CGFloat) -> NSImage {
        let open = isOpen
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let image = NSImage(size: Self.iconSize, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // Template images are drawn in black; macOS then recolours them to suit the menu bar.
            let color = open ? Self.activeColor.cgColor : NSColor.black.cgColor
            SunriseGlyph.draw(in: context, rect: rect, viewBox: SunriseGlyph.menuBarViewBox, sink: sink,
                              sunColor: color, lineColor: color, lineWidth: 2.6, reduceMotion: reduceMotion)
            return true
        }
        image.isTemplate = !open
        return image
    }

    // MARK: - Sunrise animation

    private var currentSink: CGFloat {
        animationTimer == nil ? 0 : SunriseGlyph.sink(at: Date())
    }

    /// Watches `app.isBusy` and starts or winds down the animation when it changes.
    private func observeBusy() {
        withObservationTracking {
            _ = app.isBusy
        } onChange: { [weak self] in
            // onChange fires before the new value is stored, so read it on the next turn.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateAnimation(busy: self.app.isBusy)
                self.observeBusy() // tracking is one-shot; re-arm it
            }
        }
        updateAnimation(busy: app.isBusy)
    }

    private func updateAnimation(busy: Bool) {
        if busy {
            animationStopsAt = nil
            guard animationTimer == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.animationTick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            animationTimer = timer
        } else if animationTimer != nil, animationStopsAt == nil {
            // Let the sun come back up before stopping.
            animationStopsAt = Date().addingTimeInterval(SunriseGlyph.timeToLoopEnd())
        }
    }

    private func animationTick() {
        if let stop = animationStopsAt, Date() >= stop {
            animationTimer?.invalidate()
            animationTimer = nil
            animationStopsAt = nil
        }
        statusItem.button?.image = icon(sink: currentSink)
    }

    /// Centres the panel under the icon, keeping it on screen and its top edge pinned under the menu bar.
    private func position() {
        guard let button = statusItem.button, let buttonWindow = button.window else { return }
        let iconFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let size = panel.frame.size
        var x = iconFrame.midX - size.width / 2
        if let visible = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame {
            x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        }
        let origin = NSPoint(x: x.rounded(), y: (iconFrame.minY - gap - size.height).rounded())
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }

    // MARK: - NSWindowDelegate

    func windowDidResize(_ notification: Notification) {
        // Windows grow from the bottom-left corner; move it so the top stays under the menu bar.
        position()
        panel.invalidateShadow()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        setHighlighted(true)
    }
}

/// A borderless panel that can still take keyboard input (for the description fields).
final class PopoverPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }

    /// Esc, when nothing inside the popover handled it (Settings uses Esc for "back" first).
    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}
