import Foundation

/// How the app learns that the plug-in is sending to the same kind of device at the same time
/// (decision in notes/PLANS.md, A5). Two senders on one device fight: the same CCs from two LFOs,
/// and possibly two clocks. Nothing stops it; the app's status bar says so.
///
/// The plug-in runs in its host's extension process, sandboxed apart from the app, so the signal
/// is a Darwin notification: no payload and no App Group needed, and it works between sandboxed
/// processes on macOS and iOS. The device is part of the name. While its host is playing and it
/// has sent something, the plug-in posts once a second; the app counts a device as "plug-in
/// active" for `window` seconds after the last post.
enum PluginPresence {
    /// Seconds a post counts for: three missed posts in a row and the warning goes.
    static let window: TimeInterval = 3

    static func name(device id: String) -> String { "com.andrewralon.op1-lfo-hero.plugin-sending.\(id)" }

    /// Called by the plug-in, on its main thread (never from the render path).
    static func post(device id: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(name(device: id) as CFString),
                                             nil, nil, true)
    }

    /// The devices with a post in the last `window` seconds.
    static func active(lastSeen: [String: Date], now: Date) -> Set<String> {
        Set(lastSeen.filter { now.timeIntervalSince($0.value) < window }.keys)
    }
}

/// The app's side: listens for every device's plug-in notification and publishes which devices a
/// plug-in is sending to right now.
final class PluginPresenceMonitor {
    /// Called on the main thread whenever the set changes.
    var onChange: ((Set<String>) -> Void)?

    private var lastSeen: [String: Date] = [:]
    private var current: Set<String> = []
    private var timer: Timer?
    private let ids: [String]

    init(deviceIds: [String]) {
        ids = deviceIds
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let me = Unmanaged.passUnretained(self).toOpaque()
        for id in ids {
            CFNotificationCenterAddObserver(center, me, { _, observer, name, _, _ in
                guard let observer, let name else { return }
                let monitor = Unmanaged<PluginPresenceMonitor>.fromOpaque(observer).takeUnretainedValue()
                let full = name.rawValue as String
                DispatchQueue.main.async { monitor.seen(full) }
            }, PluginPresence.name(device: id) as CFString, nil, .deliverImmediately)
        }
        // Expiry: a plug-in that stopped (or a host that quit) stops posting, and nothing else
        // would say so.
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    deinit {
        timer?.invalidate()
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                                Unmanaged.passUnretained(self).toOpaque())
    }

    private func seen(_ notificationName: String) {
        guard let id = ids.first(where: { PluginPresence.name(device: $0) == notificationName }) else { return }
        lastSeen[id] = Date()
        refresh()
    }

    private func refresh() {
        let now = PluginPresence.active(lastSeen: lastSeen, now: Date())
        guard now != current else { return }
        current = now
        onChange?(now)
    }
}
