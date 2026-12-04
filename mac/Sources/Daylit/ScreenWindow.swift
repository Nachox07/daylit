// The Screens window and the picture-in-picture window (macOS only). The Screens window makes and removes
// virtual screens (VirtualScreens.swift) and opens any screen in its own resizable, floating window. The
// live view is ScreenCaptureKit: it needs the Screen Recording permission, so it is asked for only when the
// user opens a window, after saying why. A window's stream runs only while the window is open; closing it
// stops the capture. Nothing is recorded, saved or sent anywhere.
import AppKit
import CoreGraphics
import CoreMedia
import DaylitCore
import ScreenCaptureKit
import SwiftUI

// MARK: picture in picture

/// The open picture windows. Empty means no capture is running.
@MainActor enum PictureWindows {
    private(set) static var open: [PictureWindow] = []

    static func show(displayID: CGDirectDisplayID, name: String) {
        if let w = open.first(where: { $0.displayID == displayID }) { w.front(); return }   // one window per screen
        guard ScreenRecordingAccess.ensure() else { return }
        let w = PictureWindow(displayID: displayID, name: name)
        open.append(w)
        w.start()
    }

    static func closeAll(showing id: CGDirectDisplayID) {
        for w in open where w.displayID == id { w.window.close() }
    }

    fileprivate static func closed(_ w: PictureWindow) { open.removeAll { $0 === w }; refreshFilters() }

    /// Every stream leaves out every Daylit window (each preview and the Screens window), so a window on the
    /// screen it shows never repeats itself. The list is fixed per filter, so it is refreshed when a window
    /// opens or closes.
    static func refreshFilters(except skip: PictureWindow? = nil) {
        for w in open where w !== skip { Task { await w.refreshFilter() } }
    }

    /// The Daylit windows that are on screen now and should not be captured.
    fileprivate static var ownWindowIDs: Set<CGWindowID> {
        Set((open.map(\.window) + [ScreensWindow.window].compactMap { $0 }).filter(\.isVisible).map { CGWindowID($0.windowNumber) })
    }
}

/// The Screen Recording permission, asked only when a window is opened and only after explaining it.
@MainActor enum ScreenRecordingAccess {
    /// True when capture is allowed now. Otherwise explains, asks macOS once and returns false: the user opens the window again after allowing it.
    static func ensure() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Daylit needs to record your screen to show it in a window"
        a.informativeText = "macOS calls this Screen Recording permission. Daylit captures a screen only while its window is open, never saves or sends it, and stops when you close the window. After you allow it in System Settings → Privacy & Security → Screen Recording, open the window again (macOS may ask you to quit and reopen Daylit first)."
        a.addButton(withTitle: "Continue")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return false }
        return CGRequestScreenCaptureAccess()
    }
}

/// Receives frames on a background queue and puts the newest on the layer (on the main thread). Not isolated: ScreenCaptureKit calls it from its own queue.
private final class FrameSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let layer: CALayer
    var onStop: (@Sendable (Error) -> Void)?
    init(layer: CALayer) { self.layer = layer }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer),
              let surface = CVPixelBufferGetIOSurface(pixels)?.takeUnretainedValue() else { return }
        nonisolated(unsafe) let s = surface
        DispatchQueue.main.async { [layer] in layer.contents = s }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { onStop?(error) }
}

@MainActor final class PictureWindow: NSObject, NSWindowDelegate {
    let displayID: CGDirectDisplayID
    let window: NSWindow
    private let sink: FrameSink
    private var stream: SCStream?
    private var stopped = false

    init(displayID: CGDirectDisplayID, name: String) {
        self.displayID = displayID
        let pixels = CGDisplayCopyDisplayMode(displayID).map { (Int($0.pixelWidth), Int($0.pixelHeight)) } ?? (16, 9)
        let aspect = CGFloat(pixels.0) / CGFloat(max(1, pixels.1))
        let view = NSView()
        view.wantsLayer = true
        view.layer = CALayer()
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.layer?.contentsGravity = .resizeAspect
        sink = FrameSink(layer: view.layer!)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 480 / aspect),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "\(name) — Daylit"
        w.contentView = view
        w.contentAspectRatio = NSSize(width: aspect, height: 1)
        w.minSize = NSSize(width: 160, height: 160 / aspect)
        w.level = .floating   // a picture in picture stays above the other windows
        w.collectionBehavior = [.fullScreenAuxiliary]
        w.isReleasedWhenClosed = false
        window = w
        super.init()
        w.delegate = self
        sink.onStop = { [weak self] _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.window.close() } } }
        w.center()
        AppMenu.opened(w)
        w.makeKeyAndOrderFront(nil)
    }

    func front() { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }

    func start() {
        Task { @MainActor in
            do {
                let (filter, display) = try await Self.filter(for: displayID)
                let cfg = SCStreamConfiguration()
                let mode = CGDisplayCopyDisplayMode(displayID)
                let size = VirtualScreen.captureSize(sourceWidth: mode.map { Int($0.pixelWidth) } ?? display.width, sourceHeight: mode.map { Int($0.pixelHeight) } ?? display.height)
                cfg.width = size.width; cfg.height = size.height
                cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                cfg.queueDepth = 3
                cfg.showsCursor = true
                cfg.pixelFormat = kCVPixelFormatType_32BGRA
                let s = SCStream(filter: filter, configuration: cfg, delegate: sink)
                try s.addStreamOutput(sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "app.daylit.mac.picture"))
                guard !stopped else { return }   // the window was closed while macOS was answering
                stream = s
                try await s.startCapture()
                if stopped { try? await s.stopCapture() }
                PictureWindows.refreshFilters(except: self)   // the other previews now leave this window out too
            } catch {
                guard !stopped else { return }
                Log.write("screen: window for display \(displayID) could not start: \(error.localizedDescription)")
                window.close()
                let a = NSAlert()
                a.messageText = "The screen could not be shown in a window"
                a.informativeText = "\(error.localizedDescription)\n\nIf you just allowed Screen Recording, quit and reopen Daylit."
                NSApp.activate(ignoringOtherApps: true)
                a.runModal()
            }
        }
    }

    /// A filter for `displayID` that leaves out all Daylit windows. A window shown a moment ago may not be in
    /// ScreenCaptureKit's snapshot yet, so the snapshot is asked again for up to a second until every Daylit
    /// window is in it; capture never starts with the list silently missing a window. Gives up quietly after that
    /// (a window that is not capturable has nothing to exclude).
    private static func filter(for displayID: CGDirectDisplayID) async throws -> (SCContentFilter, SCDisplay) {
        let wanted = PictureWindows.ownWindowIDs
        var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var tries = 0
        while !wanted.isSubset(of: Set(content.windows.map(\.windowID))) && tries < 10 {
            tries += 1
            try await Task.sleep(nanoseconds: 100_000_000)
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
        if !wanted.isSubset(of: Set(content.windows.map(\.windowID))) { Log.write("screen: a Daylit window is not in the capture snapshot after 1 s; it may show in the picture") }
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CaptureError.noDisplay }
        let pid = ProcessInfo.processInfo.processIdentifier
        let own = content.windows.filter { $0.owningApplication?.processID == pid && wanted.contains($0.windowID) }
        return (SCContentFilter(display: display, excludingWindows: own), display)
    }

    func refreshFilter() async {
        guard let s = stream, !stopped else { return }
        do {
            let (f, _) = try await Self.filter(for: displayID)
            guard !stopped else { return }
            try await s.updateContentFilter(f)
        } catch { Log.write("screen: could not refresh what window \(displayID) leaves out: \(error.localizedDescription)") }
    }

    private enum CaptureError: LocalizedError {
        case noDisplay
        var errorDescription: String? { "macOS does not list that screen for capture (it may have just been removed)." }
    }

    func windowWillClose(_ n: Notification) {
        stopped = true
        sink.onStop = nil
        if let s = stream { stream = nil; Task { try? await s.stopCapture() } }
        PictureWindows.closed(self)
    }
}

// MARK: the Screens window

@MainActor enum ScreensWindow {
    static var window: NSWindow?
    /// Kept so it can be removed when the window closes: a block observer stays registered until it is.
    private static var closeObserver: NSObjectProtocol?
    static func show() {
        StatusController.shared?.close()
        if let w = window { AppMenu.opened(w); w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Daylit — Screens"; w.isReleasedWhenClosed = false
        w.contentViewController = NSHostingController(rootView: ScreensView())
        w.center(); window = w; AppMenu.opened(w)
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            Task { @MainActor in
                window = nil
                if let t = closeObserver { NotificationCenter.default.removeObserver(t) }
                closeObserver = nil
                PictureWindows.refreshFilters()
            }
        }
        NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil)
        PictureWindows.refreshFilters()   // the open previews leave this window out too
    }
}

struct ScreensView: View {
    @ObservedObject private var screens = VirtualScreens.shared
    @State private var width = "1920"
    @State private var height = "1080"
    @State private var refresh = "60"
    @State private var hiDPI = false
    @State private var error: String?
    @State private var making = false
    /// Screens that can be shown in a window; refreshed when the arrangement changes (only while this window is open).
    @State private var displays: [(id: CGDirectDisplayID, name: String)] = ScreensView.currentDisplays()

    static func currentDisplays() -> [(id: CGDirectDisplayID, name: String)] {
        NSScreen.screens.compactMap { s in
            (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map { ($0, s.localizedName) }
        }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Size") {
                    HStack(spacing: 6) {
                        TextField("Width", text: $width).labelsHidden().multilineTextAlignment(.trailing).frame(width: 64)
                        Text("×")
                        TextField("Height", text: $height).labelsHidden().multilineTextAlignment(.trailing).frame(width: 64)
                        Text("points").foregroundStyle(.secondary)
                        Menu("Preset") {
                            ForEach(VirtualScreen.presets, id: \.label) { p in
                                Button(p.label) { width = String(p.size.width); height = String(p.size.height) }
                            }
                        }.fixedSize()
                    }
                }
                LabeledContent("Refresh rate") {
                    HStack(spacing: 6) {
                        TextField("Refresh rate", text: $refresh).labelsHidden().multilineTextAlignment(.trailing).frame(width: 64)
                        Text("Hz").foregroundStyle(.secondary)
                    }
                }
                Toggle("HiDPI (twice the pixels, sharp text)", isOn: $hiDPI)
                HStack {
                    if let error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                    Spacer()
                    Button("Add Virtual Screen") { add() }.disabled(making || screens.entries.count >= VirtualScreen.maxScreens)
                }
            } header: { Text("New virtual screen") } footer: {
                Text("For screen sharing, recordings or a Mac with no monitor. Virtual screens disappear when Daylit quits, and Daylit does not bring them back. On a Mac with no monitor attached, macOS may keep a screen online after it is removed until the Mac restarts.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !screens.entries.isEmpty {
                Section("Virtual screens") {
                    ForEach(screens.entries) { e in
                        LabeledContent(e.name) {
                            HStack {
                                Text(e.spec.summary).foregroundStyle(.secondary)
                                Button("Remove") { if case .failure(let err) = screens.remove(number: e.id) { error = err.message } else { error = nil } }
                            }
                        }
                    }
                }
            }
            Section {
                ForEach(displays, id: \.id) { d in
                    LabeledContent(d.name) {
                        Button(PictureWindows.open.contains { $0.displayID == d.id } ? "Show Window" : "Open in Window") {
                            PictureWindows.show(displayID: d.id, name: d.name)
                        }
                    }
                }
            } header: { Text("Show a screen in a window") } footer: {
                Text("A resizable window that stays on top and shows the screen live. macOS asks for the Screen Recording permission the first time; Daylit captures only while a window is open.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 470)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displays = Self.currentDisplays()
        }
        .onReceive(screens.$entries) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { displays = Self.currentDisplays() }
        }
    }

    private func add() {
        let t = { (s: String) in s.trimmingCharacters(in: .whitespaces) }
        guard let w = Int(t(width)), let h = Int(t(height)) else { error = "Width and height must be whole numbers."; return }
        guard let r = Double(t(refresh).replacingOccurrences(of: ",", with: ".")) else { error = "The refresh rate must be a number."; return }
        let spec = VirtualScreen.Spec(width: w, height: h, refresh: r, hiDPI: hiDPI)
        if let p = VirtualScreen.problem(spec) { error = p; return }
        error = nil; making = true
        Task { @MainActor in
            // No monitor plugged in: say so first (Nacho's call), and add only when the user chooses Add Anyway.
            var force = false
            if !screens.hasPhysicalDisplay {
                NSApp.activate(ignoringOtherApps: true)
                let a = NSAlert()
                a.messageText = "No monitor is plugged in"
                a.informativeText = VirtualScreen.noMonitorWarning
                a.addButton(withTitle: "Add Anyway")
                a.addButton(withTitle: "Cancel")
                guard a.runModal() == .alertFirstButtonReturn else { making = false; return }
                force = true
            }
            if case .failure(let e) = await screens.add(spec, force: force) { error = e.message }
            making = false
        }
    }
}
