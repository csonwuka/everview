import AppKit
import Observation

/// Fires on a wall-clock schedule that survives sleep and relaunches.
///
/// Rather than one long Timer (which drifts or never fires across sleep), it stores the next fire
/// date and checks it every 20 seconds and on wake.
@MainActor
@Observable
final class Scheduler {
    private(set) var nextFire: Date?
    private(set) var isPaused: Bool
    private var remainingWhenPaused: TimeInterval?
    private var interval: TimeInterval = 86_400

    @ObservationIgnored var onFire: () -> Void = {}
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        nextFire = defaults.object(forKey: "nextFire") as? Date
        isPaused = defaults.bool(forKey: "paused")
        remainingWhenPaused = defaults.object(forKey: "remainingWhenPaused") as? TimeInterval
    }

    func start(interval: TimeInterval) {
        self.interval = interval
        if nextFire == nil, !isPaused { nextFire = Date().addingTimeInterval(interval) }

        timer?.invalidate()
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        persist()
        check()
    }

    /// Restarts the countdown, e.g. after a manual "next" or an interval change.
    func reschedule(interval: TimeInterval? = nil) {
        if let interval { self.interval = interval }
        if isPaused {
            remainingWhenPaused = self.interval
        } else {
            nextFire = Date().addingTimeInterval(self.interval)
        }
        persist()
    }

    func pause() {
        guard !isPaused else { return }
        isPaused = true
        remainingWhenPaused = max(60, nextFire?.timeIntervalSinceNow ?? interval)
        nextFire = nil
        persist()
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        nextFire = Date().addingTimeInterval(remainingWhenPaused ?? interval)
        remainingWhenPaused = nil
        persist()
    }

    private func check() {
        guard !isPaused, let nextFire, Date() >= nextFire else { return }
        self.nextFire = Date().addingTimeInterval(interval)
        persist()
        onFire()
    }

    private func persist() {
        defaults.set(nextFire, forKey: "nextFire")
        defaults.set(isPaused, forKey: "paused")
        defaults.set(remainingWhenPaused, forKey: "remainingWhenPaused")
    }

    /// "42m", "3h 10m", "2d".
    static func shortDuration(until date: Date, now: Date = Date()) -> String {
        let minutes = max(1, Int((date.timeIntervalSince(now) / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 {
            let rest = minutes % 60
            return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
        }
        return "\(Int((Double(minutes) / 1440).rounded()))d"
    }
}
