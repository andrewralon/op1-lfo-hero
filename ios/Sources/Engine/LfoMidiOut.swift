import CoreMIDI
import Foundation
import os

// The plug-in's own MIDI out, for the Audio Unit (Logic) and the VST3 (Ableton Live) alike: one set of rules for
// finding the device's port, sending to it and telling the app a plug-in is sending.
//
// Why a plug-in sends to the port itself rather than through its host: Live merges every MIDI channel into one
// when it routes MIDI between tracks, and Logic needs an External Instrument set by hand to the right port, which
// no plug-in can change (notes/RESEARCH.md). Sending directly keeps every channel, needs no routing, and follows
// whichever device is plugged in. Each message is timestamped to its own moment, so the timing does not depend on
// the host's buffer size (measured in notes/PLANS.md, E6-E9).
//
// Threads: `sender` is used by the render thread only, and never locks or allocates. Everything else runs on the
// main thread or on this object's own serial queue, where a 1 s timer looks for the ports again (a host may give a
// plug-in no run loop, so CoreMIDI's change notification cannot be relied on).

/// The process's CoreMIDI client, made on a thread of its own that does nothing but run its run loop.
///
/// CoreMIDI keeps a process's list of ports current through the run loop of the thread that made the process's
/// first client: a port that appears later is listed only once that run loop has run. Logic's extension process
/// keeps its main thread in AppKit's event loop, where that never happens, so a client made there (or on a queue)
/// never saw a device plugged in after the plug-in loaded: "no tp-7 port found" until the cable was replugged
/// *and* Logic restarted. Measured with a host whose main thread never runs its run loop: a client made on the
/// main thread, on a queue, with a notify proc or with a block all missed a new port; one made on its own run-loop
/// thread saw it, but only if it was the process's first client (notes/RESEARCH.md, "the plug-in's port list").
/// So every CoreMIDI call in this file goes through `shared` first. In a host that made its own client first (Live)
/// the host's run loop keeps the list current, as it must for the host's own menus.
nonisolated enum LfoMidiClient {
    static let shared: MIDIClientRef = {
        let made = UnsafeMutablePointer<MIDIClientRef>.allocate(capacity: 1)   // never freed: one per process
        made.pointee = 0
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            MIDIClientCreate("op1 lfo hero" as CFString, nil, nil, made)
            ready.signal()
            // A port of its own keeps `run` waiting rather than returning at once when nothing else is scheduled.
            RunLoop.current.add(Port(), forMode: .default)
            while true { _ = RunLoop.current.run(mode: .default, before: .distantFuture) }
        }
        thread.name = "op1 lfo hero midi"
        thread.qualityOfService = .utility
        thread.start()
        ready.wait()
        return made.pointee
    }()
}

/// What the render thread uses to send: plain pointers, shared with the `LfoMidiOut` that owns them.
struct LfoMidiSender {
    /// Per device: the destination to send to (0 = none found). Written by the scan, read by the render thread
    /// (an aligned UInt32: a racy read sees the old or the new value, either of which is fine).
    let dest: UnsafeMutablePointer<MIDIEndpointRef>
    /// [0] host time of the last send, [1] host time the host was last seen playing, [2] messages sent,
    /// [3] the device the render thread last sent for, [4] how far the host's time was from now on the last buffer
    /// (signed ticks, as bits), [5] buffers whose host time was replaced by now, [6] buffers.
    let stats: UnsafeMutablePointer<UInt64>
    static let statCount = 8
    let port: MIDIPortRef
    fileprivate let packets: UnsafeMutableRawPointer
    fileprivate static let packetBytes = 65_536
    /// Host-time ticks per nanosecond.
    let ticksPerNs: Double
    /// `LfoParamAddress.deviceCount`, copied: the render path may only call code in this file (`@_noLocks` refuses
    /// another file's statics in a Debug build).
    let devices: Int

    /// Render thread: the host time to send this buffer at. The host's own (`given`, when it says it is valid) unless
    /// it is more than 10 s from `now`: a host time that far off is not the buffer's (a pre-rendering host is ahead
    /// by milliseconds, not seconds), and taking it would schedule every message out of reach. Records how far off
    /// it was, for the log.
    @_noLocks
    func hostTime(_ given: UInt64, valid: Bool, now: UInt64) -> UInt64 {
        stats[6] &+= 1
        guard valid else { stats[4] = 0; stats[5] &+= 1; return now }
        let lead = Int64(bitPattern: given &- now)
        stats[4] = UInt64(bitPattern: lead)
        let limit = Int64(10.0e9 * ticksPerNs)
        if lead > limit || lead < -limit { stats[5] &+= 1; return now }
        return given
    }

    /// Render thread. Sends `out[0..<count]` to `device`'s port, each message at the host time of its own sample:
    /// `hostTime` is the host time of sample `bufferStart`. Messages are in time order (as `LfoRenderCore.out` is).
    @_noLocks
    func send(_ out: UnsafePointer<LfoOutEvent>, count: Int, device: Int, bufferStart: Int64, sampleRate: Double,
              hostTime: UInt64, playing: Bool) {
        if device >= 0 && device < devices { stats[3] = UInt64(device) }
        if playing { stats[1] = hostTime }
        guard count > 0, device >= 0, device < devices, sampleRate > 0 else { return }
        let to = dest[device]
        guard to != 0 else { return }
        let list = packets.assumingMemoryBound(to: MIDIPacketList.self)
        var packet = _unsafePerformance { MIDIPacketListInit(list) }
        var i = 0
        while i < count {
            let e = out[i]
            let offset = Double(max(0, e.sampleTime - bufferStart)) / sampleRate * 1.0e9 * ticksPerNs
            let when = hostTime &+ UInt64(offset)
            // Room for this one (a packet is its timestamp, length and bytes, 4-byte aligned): else send what there is
            // and start a new list. Checked here because `MIDIPacketListAdd` cannot say it is full in Swift.
            // `packet` is the last packet written (a message at the same moment is merged into it): count its bytes
            // too, its length being the UInt16 after its 8-byte timestamp (MIDIPacket is packed to 4 bytes).
            let current = UnsafeRawPointer(packet)
            let used = (current - UnsafeRawPointer(packets)) + 10 + Int(current.load(fromByteOffset: 8, as: UInt16.self))
            if used + 64 > Self.packetBytes {
                _ = _unsafePerformance { MIDISend(port, to, list) }
                packet = _unsafePerformance { MIDIPacketListInit(list) }
            }
            var bytes = (e.status, e.data1, e.data2)
            let length = Int(e.length)
            packet = withUnsafePointer(to: &bytes) { p in
                p.withMemoryRebound(to: UInt8.self, capacity: 3) { b in
                    _unsafePerformance { MIDIPacketListAdd(list, Self.packetBytes, packet, when, length, b) }
                }
            }
            i += 1
        }
        _ = _unsafePerformance { MIDISend(port, to, list) }
        stats[0] = hostTime
        stats[2] &+= UInt64(count)
    }

    /// Render thread: records a buffer sent through the host instead (the iPad plug-in), so "a plug-in is sending"
    /// still works there.
    @_noLocks
    func noteHostSend(count: Int, device: Int, hostTime: UInt64, playing: Bool) {
        if device >= 0 && device < devices { stats[3] = UInt64(device) }
        if playing { stats[1] = hostTime }
        if count > 0 { stats[0] = hostTime; stats[2] &+= UInt64(count) }
    }
}

final class LfoMidiOut {
    /// Whether the plug-in sends to the device's port itself (else it hands its MIDI to the host). True on both
    /// platforms: measured in Logic Pro for iPad on 2026-12-04, an iPad extension may send CoreMIDI to a USB device,
    /// so the iPad plug-in works as the Mac's (External Instrument destination none, "auto" follows the device). The
    /// through-host path is kept for a host or platform where direct sending turns out not to work.
    static let sendsDirectly = true

    let sender: LfoMidiSender
    /// Called on this object's queue whenever the set of devices with a port changes: bit d = device d.
    private let onFound: (UInt32) -> Void
    private let queue = DispatchQueue(label: "op1 lfo hero midi out")
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()
    private var choice = ""            // under `lock`; "" = each device's own port, found by name
    private var mask: UInt32 = 0       // on `queue`
    private var reported = false       // on `queue`: whether `onFound` has been called yet

    init(onFound: @escaping (UInt32) -> Void) {
        self.onFound = onFound
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        var port: MIDIPortRef = 0
        let client = LfoMidiClient.shared   // first, before any other CoreMIDI call: see `LfoMidiClient`
        if Self.sendsDirectly { MIDIOutputPortCreate(client, "out" as CFString, &port) }
        let dest = UnsafeMutablePointer<MIDIEndpointRef>.allocate(capacity: LfoParamAddress.deviceCount)
        dest.initialize(repeating: 0, count: LfoParamAddress.deviceCount)
        let stats = UnsafeMutablePointer<UInt64>.allocate(capacity: LfoMidiSender.statCount)
        stats.initialize(repeating: 0, count: LfoMidiSender.statCount)
        let packets = UnsafeMutableRawPointer.allocate(byteCount: LfoMidiSender.packetBytes, alignment: 8)
        sender = LfoMidiSender(dest: dest, stats: stats, port: port, packets: packets,
                               ticksPerNs: Double(timebase.denom) / Double(timebase.numer),
                               devices: LfoParamAddress.deviceCount)
    }

    deinit {
        // Not `stop()`: the last reference can go inside a tick, on the queue, where waiting for the queue would
        // deadlock. A tick holds its own reference, so none is in flight here.
        timer?.cancel()
        if sender.port != 0 { MIDIPortDispose(sender.port) }
        sender.dest.deallocate()
        sender.stats.deallocate()
        sender.packets.deallocate()
    }

    /// Looks for the ports now, then once a second. Safe to call again.
    func start() {
        queue.sync { scan() }
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func stop() {
        timer?.cancel()
        timer = nil
        queue.sync { }   // a scan in flight finishes before anything is torn down
    }

    /// The port chosen in the panel: "" = each device's own port, found by its name ("auto").
    var portChoice: String {
        get { lock.lock(); defer { lock.unlock() }; return choice }
        set {
            lock.lock(); choice = newValue; lock.unlock()
            queue.async { [weak self] in self?.scan() }
        }
    }

    /// Bit d is set when device d has a port (with a chosen port: every bit, when that port is there).
    var foundMask: UInt32 { queue.sync { mask } }

    /// Bit d is set when some name matches device d (`DeviceProfile.matches`, the app's own auto-detect test).
    static func foundMask(destinationNames: [String]) -> UInt32 {
        var mask: UInt32 = 0
        for d in 0..<LfoParamAddress.deviceCount where destinationNames.contains(where: {
            LfoParamTable.devices[d].matches(endpointName: $0)
        }) { mask |= UInt32(1) << UInt32(d) }
        return mask
    }

    /// The panel's port menu: every online destination's name.
    static func portNames() -> [String] { destinations().map(\.name) }

    /// What the footer says when something is wrong with where the MIDI goes, else nil. `device` is the engine's
    /// device in use, `auto` whether the device menu is on "auto".
    func problem(device: Int, auto: Bool) -> String? {
        guard Self.sendsDirectly else { return nil }
        let found = device >= 0 && device < LfoParamAddress.deviceCount && sender.dest[device] != 0
        if found { return nil }
        let chosen = portChoice
        if !chosen.isEmpty { return "no \(chosen) port found" }
        if auto { return "no device found" }
        let devices = LfoParamTable.devices
        let token = devices.indices.contains(device) ? devices[device].nameTokens.first ?? "device" : "device"
        return "no \(token) port found"
    }

    // MARK: Queue

    private func tick() {
        scan()
        postPresence()
        logHostTime()
    }

    private static let log = Logger(subsystem: "com.andrewralon.op1-lfo-hero", category: "midi out")
    private var logged = (buffers: UInt64(0), replaced: UInt64(0), at: Date.distantPast)   // on `queue`

    /// Every 5 s while rendering: how far the host's time is from now, and how often it was replaced. Hosts differ in
    /// what they put there, and a wrong one makes messages arrive late or never (`log stream --predicate
    /// 'subsystem == "com.andrewralon.op1-lfo-hero"'`).
    private func logHostTime() {
        let s = sender.stats
        let buffers = s[6], replaced = s[5]
        guard buffers != logged.buffers, Date().timeIntervalSince(logged.at) >= 5 else { return }
        let leadMs = Double(Int64(bitPattern: s[4])) / sender.ticksPerNs / 1.0e6
        Self.log.notice("host time \(leadMs, format: .fixed(precision: 2)) ms from now; replaced \(replaced - self.logged.replaced) of \(buffers - self.logged.buffers) buffers; \(s[2]) messages sent")
        logged = (buffers, replaced, Date())
    }

    /// Finds each device's destination again: unplugged and replugged, or switched on after the host started.
    private func scan() {
        let chosen = portChoice
        let all = Self.destinations()
        let picked = chosen.isEmpty ? nil : all.first { $0.name == chosen }?.ref
        var next: UInt32 = 0
        for d in 0..<LfoParamAddress.deviceCount {
            let ref: MIDIEndpointRef
            if chosen.isEmpty {
                let profile = LfoParamTable.devices[d]
                ref = all.first { profile.matches(endpointName: $0.name) }?.ref ?? 0
            } else {
                ref = picked ?? 0   // one instance drives one device: the chosen port serves whichever it is
            }
            if Self.sendsDirectly { sender.dest[d] = ref }
            if ref != 0 { next |= 1 << UInt32(d) }
        }
        if next != mask || !reported {
            mask = next
            reported = true
            onFound(next)
        }
    }

    /// "A plug-in is sending" for the device this instance drives (the app warns about two senders on one device):
    /// while the host is playing and something has been sent, or while something was sent in the last 3 s (a
    /// free-running LFO with the host stopped). A slow LFO can hold one value for longer than a second, so it is
    /// not "sent in the last second".
    private func postPresence() {
        let s = sender.stats
        let d = Int(s[3])
        guard d >= 0, d < LfoParamAddress.deviceCount, s[2] > 0 else { return }
        if Self.sendsDirectly && sender.dest[d] == 0 { return }
        let now = mach_absolute_time()
        let ticks = { (seconds: Double) in UInt64(seconds * 1.0e9 * self.sender.ticksPerNs) }
        let playing = s[1] != 0 && now &- s[1] < ticks(1.5)
        let recent = s[0] != 0 && now &- s[0] < ticks(3.0)
        if playing || recent { PluginPresence.post(device: LfoParamTable.devices[d].id) }
    }

    private static func destinations() -> [(ref: MIDIEndpointRef, name: String)] {
        _ = LfoMidiClient.shared   // the panel's menu can ask before any instance exists
        var out: [(ref: MIDIEndpointRef, name: String)] = []
        for i in 0..<MIDIGetNumberOfDestinations() {
            let e = MIDIGetDestination(i)
            var offline: Int32 = 0
            MIDIObjectGetIntegerProperty(e, kMIDIPropertyOffline, &offline)
            var name: Unmanaged<CFString>?
            // Skip offline endpoints: unplugging leaves stale same-named ones behind.
            guard offline == 0, MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &name) == noErr,
                  let n = name?.takeRetainedValue() as String?, !n.isEmpty else { continue }
            out.append((e, n))
        }
        return out
    }
}
