import Combine
import CoreMIDI
import Foundation
#if os(iOS)
import UIKit
#endif

/// CoreMIDI USB MIDI transport. Auto-detects any known TE device plugged in via USB-C.
/// Sends raw MIDI bytes (no BLE timestamp wrapper). Calls the same onClock/onStart/onStop/onCC
/// callbacks as BLEMidi so MidiRouter can treat both transports uniformly.
final class USBMidi: NSObject, ObservableObject {

    enum State: Equatable {
        case disconnected
        case found([String])     // MIDI destinations exist but none matched a known device
        case connected(String)

        var label: String {
            switch self {
            case .disconnected:        return "no USB MIDI"
            case .found(let names):    return names.prefix(2).joined(separator: " | ")
            case .connected(let name): return "\(name) (usb)"
            }
        }

        var isConnected: Bool {
            if case .connected = self { return true }
            return false
        }
    }

    // Virtual/network MIDI endpoints that are never real hardware — filter from found list.
    private static let virtualEndpointNames = ["network session", "bluetooth", "iac driver"]

    @Published var state: State = .disconnected
    @Published var discovered: [String] = []   // all named, non-virtual destinations
    /// Profile id matched from the connected endpoint's name, nil when nothing matched.
    @Published var matchedProfileId: String?

    var onClock: (() -> Void)?
    var onStart: (() -> Void)?
    var onContinue: (() -> Void)?
    var onStop:  (() -> Void)?
    var onCC:    ((Int, Int, Int) -> Void)?

    private var client     = MIDIClientRef()
    private var outPort    = MIDIPortRef()
    private var inPort     = MIDIPortRef()
    private var destRef    = MIDIEndpointRef()
    private var srcRef     = MIDIEndpointRef()
    private var midiThread:      Thread?
    private var midiRunLoop:     RunLoop?
    private var manualTarget:    String?  // user-picked device; prevents auto-reconnect override
    private var suppressAutoScan = false  // set on explicit disconnect; cleared when hardware appears
    private var foregroundObserver: Any?

    override init() {
        super.init()
        // CoreMIDI only keeps delivering setup-changed/object-added/object-removed
        // notifications (and refreshing the destination/source cache that
        // MIDIGetNumberOfDestinations() etc. read from) to a thread with an
        // actively-pumping run loop. A throwaway DispatchQueue.global() worker thread
        // exits the instant its block returns, so hot-plug/unplug events silently
        // stop being delivered forever once that thread is gone — the cache then
        // stays frozen at whatever it was when the client was created. Run all
        // CoreMIDI setup on a dedicated thread whose run loop we keep alive for the
        // life of the app instead.
        let thread = Thread { [weak self] in
            guard let self else { return }
            self.midiRunLoop = RunLoop.current
            // Start the run loop BEFORE creating the MIDI client. On iPad Pro (USB 4),
            // MIDIClientCreateWithBlock blocks while MIDIServer is processing the OP-1's
            // USB Audio Class 2.0 driver. If the run loop hasn't started yet that stall
            // also prevents any notifications from ever being delivered — classic deadlock.
            // Scheduling setupMIDI() via perform lets the run loop start first.
            RunLoop.current.add(Port(), forMode: .default)
            RunLoop.current.perform { [weak self] in self?.setupMIDI() }
            RunLoop.current.run()
        }
        thread.name = "USBMidi.CoreMIDI"
        thread.start()
        midiThread = thread

        // Retry scans in case iOS hasn't fully enumerated the USB device yet.
        // Run on global queue — scanForDevices() dispatches state changes to main internally.
        let q = DispatchQueue.global(qos: .userInteractive)
        q.asyncAfter(deadline: .now() + 1.0) { self.scanForDevices() }
        q.asyncAfter(deadline: .now() + 1.5) { self.scanForDevices() }

        // iOS only: on the Mac the app is never suspended and CoreMIDI's notifications arrive.
        #if os(iOS)
        // Rescan when app foregrounds — catches any plug/unplug that happened while
        // backgrounded without relying on notifications that iOS may not deliver in background.
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            guard let self, !self.suppressAutoScan else { return }
            self.midiRunLoop?.perform { self.recreateClient() }
        }
        #endif
    }

    // Tears down and recreates the CoreMIDI client/ports from scratch, forcing a fresh
    // enumeration from MIDIServer. Must run on midiRunLoop's thread so the new client's
    // notifications stay tied to the persistent run loop.
    private func recreateClient() {
        if inPort != 0  { MIDIPortDispose(inPort);  inPort  = MIDIPortRef() }
        if outPort != 0 { MIDIPortDispose(outPort); outPort = MIDIPortRef() }
        if client != 0  { MIDIClientDispose(client); client = MIDIClientRef() }
        destRef = 0
        srcRef = 0
        setupMIDI()
    }

    private func setupMIDI() {
        MIDIClientCreateWithBlock("LFOHeroUSB" as CFString, &client) { [weak self] notifPtr in
            guard let self else { return }
            let id = notifPtr.pointee.messageID
            guard id == .msgSetupChanged || id == .msgObjectAdded || id == .msgObjectRemoved else { return }

            if id == .msgObjectAdded {
                suppressAutoScan = false
            }

            // msgSetupChanged / msgObjectRemoved — fall back to polling scans.
            let q = DispatchQueue.global(qos: .userInteractive)
            q.asyncAfter(deadline: .now() + 0.15) { self.scanForDevices() }
            q.asyncAfter(deadline: .now() + 0.50) { self.scanForDevices() }
        }
        MIDIOutputPortCreate(client, "LFOHeroOut" as CFString, &outPort)
        // MIDIInputPortCreateWithBlock is deprecated in iOS 14 but provides simple
        // MIDI 1.0 byte-stream access; avoids UMP parsing overhead for our use case.
        MIDIInputPortCreateWithBlock(client, "LFOHeroIn" as CFString, &inPort) { [weak self] pktList, _ in
            // Iterate via a pointer into the original packet list memory.
            // Copying MIDIPacket to the stack then calling MIDIPacketNext on &copy
            // crashes: MIDIPacketNext does pointer arithmetic from the copy's stack
            // address, not the list, producing an invalid pointer on the next .pointee.
            let raw = UnsafeMutableRawPointer(mutating: pktList)
                .advanced(by: MemoryLayout<MIDIPacketList>.offset(of: \.packet) ?? 8)
            var pkt = raw.assumingMemoryBound(to: MIDIPacket.self)
            for _ in 0..<Int(pktList.pointee.numPackets) {
                let n = Int(pkt.pointee.length)
                withUnsafeBytes(of: pkt.pointee.data) { self?.parseBytes(Array($0.prefix(n))) }
                pkt = MIDIPacketNext(pkt)
            }
        }
        // Dispatch the initial scan off the midiRunLoop thread. MIDIGetNumberOfDestinations()
        // is a blocking IPC call; running it on the midiRunLoop thread would prevent CoreMIDI
        // from delivering notifications until the scan returns.
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.3) { self.scanForDevices() }
    }

    // MARK: - Device discovery

    private func scanForDevices() {
        var allNamed: [String] = []
        var otherNames: [String] = []
        var matchDest: MIDIEndpointRef = 0
        var matchName: String?
        var matchProfile: DeviceProfile?

        for i in 0..<MIDIGetNumberOfDestinations() {
            let dest = MIDIGetDestination(i)
            guard let name = midiName(dest) else { continue }
            let lower = name.lowercased()
            guard !USBMidi.virtualEndpointNames.contains(where: { lower.contains($0) }) else { continue }
            allNamed.append(name)
            if let p = DeviceRegistry.profile(forEndpointName: name) {
                // Registry order breaks ties if a hub exposes more than one known device.
                if matchProfile == nil {
                    matchDest = dest; matchName = name; matchProfile = p
                }
            } else if USBMidi.isDeviceCandidate(dest) {
                otherNames.append(name)
            }
        }

        DispatchQueue.main.async { self.discovered = allNamed }

        // Don't auto-reconnect over a device the user explicitly picked.
        if let target = manualTarget {
            if allNamed.contains(target) { return }
            manualTarget = nil  // target disappeared — fall through to normal scan
        }

        if let name = matchName {
            let pid = matchProfile?.id
            if destRef != matchDest {
                destRef = matchDest
                DispatchQueue.main.async {
                    self.state = .connected(name)
                    self.matchedProfileId = pid
                }
            }
            connectSource()
            return
        }
        srcRef = 0
        if destRef != 0 { destRef = 0 }
        let names = otherNames
        DispatchQueue.main.async {
            self.state = names.isEmpty ? .disconnected : .found(names)
            self.matchedProfileId = nil
        }
    }

    func rescan() {
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in self?.scanForDevices() }
    }

    func connectTo(_ targetName: String) {
        midiRunLoop?.perform { [weak self] in self?.connectToImpl(targetName) }
    }

    private func connectToImpl(_ targetName: String) {
        for i in 0..<MIDIGetNumberOfDestinations() {
            let dest = MIDIGetDestination(i)
            guard let name = midiName(dest), name == targetName else { continue }
            manualTarget = targetName
            suppressAutoScan = false
            destRef = dest
            connectSource()
            DispatchQueue.main.async { self.state = .connected(targetName) }
            return
        }
    }

    func disconnect() {
        manualTarget = nil
        suppressAutoScan = true
        midiRunLoop?.perform { [weak self] in self?.disconnectImpl() }
    }

    private func disconnectImpl() {
        if srcRef != 0 { MIDIPortDisconnectSource(inPort, srcRef); srcRef = 0 }
        destRef = 0
        DispatchQueue.main.async { self.state = .disconnected }
    }

    private func connectSource() {
        // Primary: entity-based discovery.
        // Once we have the destination endpoint, ask CoreMIDI which entity owns it,
        // then connect ALL source endpoints in that entity. This catches dedicated
        // clock ports whose display name may not contain "op-1".
        if destRef != 0 {
            var entity = MIDIEntityRef()
            if MIDIEndpointGetEntity(destRef, &entity) == noErr {
                let count = MIDIEntityGetNumberOfSources(entity)
                if count > 0 {
                    if srcRef != 0 { MIDIPortDisconnectSource(inPort, srcRef); srcRef = 0 }
                    for i in 0..<count {
                        let src = MIDIEntityGetSource(entity, i)
                        guard src != 0 else { continue }
                        MIDIPortConnectSource(inPort, src, nil)
                        if srcRef == 0 { srcRef = src }
                    }
                    return
                }
            }
        }
        // Fallback: name-based search (original behavior).
        for i in 0..<MIDIGetNumberOfSources() {
            let src = MIDIGetSource(i)
            guard let name = midiName(src), isKnownDevice(name) else { continue }
            if srcRef != src {
                if srcRef != 0 { MIDIPortDisconnectSource(inPort, srcRef) }
                srcRef = src
                MIDIPortConnectSource(inPort, src, nil)
            }
            return
        }
    }

    /// Whether an endpoint that matched no profile is still worth naming in the status bar as
    /// "found". On the Mac, other apps' virtual ports (a DAW's, Akai's "Akai Network - MIDI") have
    /// no device behind them and are always there, so naming them reads as if a device were half
    /// connected. They stay in `discovered`, so the device picker still offers them. iOS keeps
    /// naming everything, as before.
    private static func isDeviceCandidate(_ ep: MIDIEndpointRef) -> Bool {
        #if os(macOS)
        var entity: MIDIEntityRef = 0
        return MIDIEndpointGetEntity(ep, &entity) == noErr && entity != 0
        #else
        return true
        #endif
    }

    private func midiName(_ ep: MIDIEndpointRef) -> String? {
        var prop: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(ep, kMIDIPropertyDisplayName, &prop) == noErr else { return nil }
        return prop?.takeRetainedValue() as String?
    }

    /// True when the endpoint name matches any device the app knows how to drive.
    private func isKnownDevice(_ name: String) -> Bool {
        DeviceRegistry.profile(forEndpointName: name) != nil
    }

    // MARK: - Send

    func send(_ bytes: [UInt8]) {
        guard destRef != 0, outPort != 0 else { return }
        var list = MIDIPacketList()
        var pkt  = MIDIPacketListInit(&list)
        pkt = MIDIPacketListAdd(&list, MemoryLayout<MIDIPacketList>.size, pkt, 0, bytes.count, bytes)
        MIDISend(outPort, destRef, &list)
    }

    // MARK: - Incoming MIDI parser (raw bytes, same logic as BLEMidi)

    private func parseBytes(_ bytes: [UInt8]) {
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            switch b {
            case 0xF8: onClock?(); i += 1
            case 0xFA: onStart?(); i += 1
            case 0xFB: onContinue?(); i += 1
            case 0xFC: onStop?();  i += 1
            default:
                guard b & 0x80 != 0 else { i += 1; continue }
                let ch = Int(b & 0x0F)
                switch b & 0xF0 {
                case 0xB0 where i + 2 < bytes.count:
                    onCC?(ch, Int(bytes[i + 1]), Int(bytes[i + 2])); i += 3
                case 0x80, 0x90, 0xA0, 0xE0:
                    i += i + 2 < bytes.count ? 3 : 1
                case 0xC0, 0xD0:
                    i += i + 1 < bytes.count ? 2 : 1
                default:
                    i += 1
                }
            }
        }
    }
}
