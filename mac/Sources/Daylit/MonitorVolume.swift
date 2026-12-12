// A monitor's speaker volume over DDC (VCP 0x62), macOS side: finds out which monitors report a volume, sets it from
// the panel slider and the volume keys. The rules (percent scale, the key step, when to offer it) are in
// DaylitCore/Volume.swift; windows/App.cs does the same on Windows.
//
// m1ddc cannot read a monitor's capabilities, so the only evidence a monitor has a volume is a read that works:
// volume is offered after one, and never for a monitor that did not answer. The read is tried at most
// `maxProbes` times per monitor per launch (a display change or wake tries again), so a monitor without speakers
// is not asked over and over. Every DDC call runs on the model's serial DDC queue, never on the main thread.
import AppKit
import DaylitCore

@MainActor enum VolumeState {
    static var attempts: [String: Int] = [:]   // monitor UUID -> reads tried since launch
    static var want: [String: Int] = [:]       // the newest value waiting to be sent
    static var busy: Set<String> = []          // monitors with a write under way
    static var probing: Set<String> = []       // monitors with a read under way: probes never overlap
    static var applied: [String: Int] = [:]    // what the monitor last reported or took
    static var toldAt: [String: Date] = [:]    // monitor UUID -> when its failed write was last shown
    static let maxProbes = 3
    /// Discovery reads, one at a time, behind everything the user does (writes stay on the model's DDC queue).
    static let probeQ = DispatchQueue(label: "ddc.volume-probe", qos: .utility)
}

extension Daylit {
    /// Asks each monitor that has no volume yet whether it answers a volume read.
    func probeVolume() {
        guard DDC.available else { return }
        // A monitor that is gone gets a fresh budget when it comes back (a monitor that failed three times while another computer
        // had its input is tried again after a reconnect or wake).
        let here = Set(mons.map(\.uuid))
        for k in VolumeState.attempts.keys where !here.contains(k) { VolumeState.attempts[k] = nil }
        for m in mons where m.volume == nil && !VolumeState.probing.contains(m.uuid) && (VolumeState.attempts[m.uuid] ?? 0) < VolumeState.maxProbes {
            VolumeState.attempts[m.uuid, default: 0] += 1
            VolumeState.probing.insert(m.uuid)
            let uuid = m.uuid, label = m.label
            VolumeState.probeQ.async {   // not the brightness queue: a silent monitor's 10 s timeout must not hold other screens' writes
                let r = DDC.getVolume(uuid)
                Task { @MainActor in
                    VolumeState.probing.remove(uuid)
                    // After the read the monitor may be gone or a reload may have rebuilt the list: look it up again by its UUID.
                    guard let i = self.mons.firstIndex(where: { $0.uuid == uuid }), self.mons[i].volume == nil, let r else { return }
                    self.mons[i].volume = r.percent
                    self.mons[i].volumeMax = r.max
                    VolumeState.applied[uuid] = r.percent
                    Log.write("volume: \(label) reports its volume (\(r.percent)%)")
                    self.syncVolumeHotkeys()
                }
            }
        }
    }

    /// The volume keys are registered only while some monitor has a volume.
    func syncVolumeHotkeys() {
        let any = mons.contains { $0.volume != nil }
        HotKeys.shared.want(7, any)
        HotKeys.shared.want(8, any)
    }

    /// Sets the monitor's volume (slider or keys). The slider shows the new value at once; the write goes out on the DDC
    /// queue, one at a time per monitor and always the newest value. A refused write puts the slider back to what the
    /// monitor last had, unless a newer value is already waiting.
    func setVolume(_ id: CGDirectDisplayID, to percent: Int) {
        guard let i = mons.firstIndex(where: { $0.id == id }), mons[i].volume != nil else { return }
        let v = min(100, max(0, percent))
        mons[i].volume = v
        VolumeState.want[mons[i].uuid] = v
        pumpVolume(mons[i].uuid)
    }

    private func pumpVolume(_ uuid: String) {
        guard !VolumeState.busy.contains(uuid), let v = VolumeState.want[uuid],
              let m = mons.first(where: { $0.uuid == uuid }) else { return }
        VolumeState.busy.insert(uuid)
        VolumeState.want[uuid] = nil
        let max = m.volumeMax, label = m.label
        ddcQ.async {
            let ok = DDC.setVolume(uuid, percent: v, max: max)
            Task { @MainActor in
                VolumeState.busy.remove(uuid)
                if ok { VolumeState.applied[uuid] = v }
                else {
                    Log.write("volume: \(label) did not take \(v)%")
                    // Not again on top of a message still being read (a held key fails on every press).
                    let text = ActionFeedback.volumeFailed(monitor: label)
                    if ActionFeedback.canTellAgain(secondsSinceLast: VolumeState.toldAt[uuid].map { Date().timeIntervalSince($0) }, text: text) {
                        VolumeState.toldAt[uuid] = Date()
                        HUD.message(text)
                    }
                    if VolumeState.want[uuid] == nil, let i = self.mons.firstIndex(where: { $0.uuid == uuid }), let a = VolumeState.applied[uuid] { self.mons[i].volume = a }
                }
                self.pumpVolume(uuid)
            }
        }
    }

    /// The volume keys: the monitor with the active window, else the first that has a volume.
    func volumeHotkey(up: Bool) {
        let focused = Focus.screenID().flatMap { s in mons.first { $0.id == s && $0.volume != nil } }
        guard let m = focused ?? mons.first(where: { $0.volume != nil }), let cur = m.volume else { return }
        let v = VolumeRule.pressed(current: cur, up: up)
        setVolume(m.id, to: v)
        HUD.show("Volume · \(m.label)", Double(v), on: m.id)
    }
}
