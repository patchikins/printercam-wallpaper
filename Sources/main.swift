// PrinterCam Wallpaper — shows a Bambu Lab P1/A1 printer's live camera as the macOS desktop background.
import AppKit
import Network
import Security

// MARK: - Logging (~/Library/Logs/PrinterCamWallpaper.log)
let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/PrinterCamWallpaper.log")
func plog(_ s: String) {
    let line = "\(Date()) \(s)\n"
    if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
    else { try? Data(line.utf8).write(to: logURL) }
}

let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).map { "v\($0)" } ?? ""

// MARK: - Settings
enum Settings {
    static let d = UserDefaults.standard
    static var host: String { get { d.string(forKey: "host") ?? "192.168.1.102" } set { d.set(newValue, forKey: "host") } }
    static var fill: Bool { get { d.object(forKey: "fill") as? Bool ?? true } set { d.set(newValue, forKey: "fill") } }
    static var accessCode: String {
        get { ProcessInfo.processInfo.environment["PCW_CODE"] ?? Keychain.read() ?? "" }
        set { Keychain.write(newValue) }
    }
}
enum Keychain {
    static let service = "PrinterCamWallpaper", account = "bambu-access-code"
    static func read() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func write(_ v: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        var add = base; add[kSecValueData as String] = Data(v.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Bambu P1/A1 camera stream (TLS on port 6000, 16-byte header + JPEG frames)
final class BambuCamera {
    var onFrame: ((NSImage) -> Void)?
    var onStatus: ((String) -> Void)?
    private var conn: NWConnection?
    private let q = DispatchQueue(label: "bambu.cam")
    private var running = false
    private var buffer = Data()
    private var lastFrame = Date()
    private var frames = 0

    func start() { q.async { self.running = true; self.gotAnyFrame = false; self.connect(); self.hint() } }
    func stop() { q.async { self.running = false; self.conn?.cancel(); self.conn = nil } }

    private func connect() {
        guard running else { return }
        let code = Settings.accessCode
        guard !code.isEmpty else { onStatus?("Set the printer access code in the menu bar"); plog("no access code"); return }
        plog("connecting to \(Settings.host):6000")
        onStatus?("Connecting to printer at \(Settings.host)…")
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, done in done(true) }, q) // printer uses a self-signed cert
        let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        let c = NWConnection(host: NWEndpoint.Host(Settings.host), port: 6000, using: params)
        conn = c; buffer = Data()
        c.stateUpdateHandler = { [weak self] st in
            guard let self else { return }
            plog("state: \(st)")
            switch st {
            case .ready:
                self.onStatus?("Connected"); self.sendAuth(code); self.lastFrame = Date(); self.readLoop(); self.watchdog()
            case .failed(let e), .waiting(let e):
                self.onStatus?("Printer offline (\(e.localizedDescription)) — retrying"); self.retry()
            case .cancelled: break
            default: break
            }
        }
        c.start(queue: q)
    }
    private func retry() {
        conn?.cancel(); conn = nil
        q.asyncAfter(deadline: .now() + 5) { [weak self] in self?.connect() }
    }
    private var gotAnyFrame = false
    private func hint() {
        q.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.running, !self.gotAnyFrame else { return }
            self.onStatus?("No picture yet. Check: 1) this Mac is on the same Wi-Fi as the printer  2) System Settings > Privacy & Security > Local Network > PrinterCam Wallpaper is ON  3) the access code is right (menu bar printer icon > Printer settings)")
            plog("no frames after 12s")
        }
    }
    private func watchdog() {
        q.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.running, self.conn != nil else { return }
            if Date().timeIntervalSince(self.lastFrame) > 15 { self.onStatus?("No frames — reconnecting"); self.retry() } else { self.watchdog() }
        }
    }
    private func sendAuth(_ code: String) {
        var p = Data()
        func u32(_ v: UInt32) { var le = v.littleEndian; p.append(Data(bytes: &le, count: 4)) }
        u32(0x40); u32(0x3000); u32(0); u32(0)
        func padded(_ s: String) { var b = Data(s.utf8.prefix(32)); b.append(Data(count: 32 - b.count)); p.append(b) }
        padded("bblp"); padded(code)
        conn?.send(content: p, completion: .contentProcessed { _ in })
    }
    private func readLoop() {
        conn?.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            guard let self else { return }
            if let data { if self.frames == 0 { plog("recv \(data.count) bytes") }; self.buffer.append(data); self.parse() }
            if err != nil || done {
                plog("stream ended err=\(String(describing: err)) frames=\(self.frames)")
                self.onStatus?(self.frames == 0 ? "The printer closed the connection — check the access code (menu bar printer icon > Printer settings)" : "Stream ended — reconnecting")
                self.retry(); return }
            self.readLoop()
        }
    }
    private func parse() {
        while buffer.count >= 16 {
            let size = Int(buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian })
            guard size > 0, size < 8_000_000 else { buffer.removeAll(); return }
            guard buffer.count >= 16 + size else { return }
            let jpeg = buffer.subdata(in: 16..<(16 + size))
            buffer.removeSubrange(0..<(16 + size))
            lastFrame = Date()
            frames += 1; gotAnyFrame = true
            if frames <= 3 || frames % 50 == 0 { plog("frame \(frames) bytes \(jpeg.count)") }
            if let img = NSImage(data: jpeg) { onFrame?(img) } else { plog("frame decode failed") }
        }
    }
}

// MARK: - Desktop-level windows (one per screen, behind icons, on every Space)
final class WallpaperWindow: NSWindow {
    let imageView = NSImageView()
    let label = NSTextField(labelWithString: "")
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: true)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        ignoresMouseEvents = true; isOpaque = true; backgroundColor = .black; hasShadow = false
        let root = NSView(frame: screen.frame); root.wantsLayer = true; root.layer?.backgroundColor = NSColor.black.cgColor
        imageView.frame = root.bounds; imageView.autoresizingMask = [.width, .height]
        imageView.imageScaling = Settings.fill ? .scaleAxesIndependently : .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        root.addSubview(imageView)
        label.font = .systemFont(ofSize: 26, weight: .semibold); label.textColor = .white; label.alignment = .center
        label.maximumNumberOfLines = 6; label.lineBreakMode = .byWordWrapping; label.cell?.wraps = true
        let w = min(screen.frame.width - 120, 1000)
        label.frame = NSRect(x: (screen.frame.width - w) / 2, y: screen.frame.height / 2 - 110, width: w, height: 220)
        label.drawsBackground = true; label.backgroundColor = NSColor(white: 0.12, alpha: 1)
        label.stringValue = "🖨️ PrinterCam Wallpaper \(appVersion)\nConnecting to your printer…"
        root.addSubview(label)
        contentView = root
    }
    func snapshot(_ path: String) {
        guard let v = contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep); try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    func show(_ img: NSImage) {
        if Settings.fill {
            // aspect-fill: crop to the screen's aspect so the picture covers the whole desktop without stretching
            imageView.imageScaling = .scaleAxesIndependently
            imageView.image = img.aspectFilled(to: frame.size)
        } else { imageView.imageScaling = .scaleProportionallyUpOrDown; imageView.image = img }
        label.stringValue = ""; label.isHidden = true
        if let path = ProcessInfo.processInfo.environment["PCW_SNAPSHOT"], let v = contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            if let tiff = imageView.image?.tiffRepresentation { try? tiff.write(to: URL(fileURLWithPath: path + ".img.tiff")) }
        }
    }
}
extension NSImage {
    func aspectFilled(to target: NSSize) -> NSImage {
        let s = size; guard s.width > 0, s.height > 0 else { return self }
        let scale = max(target.width / s.width, target.height / s.height)
        let w = target.width / scale, h = target.height / scale
        let src = NSRect(x: (s.width - w) / 2, y: (s.height - h) / 2, width: w, height: h)
        let out = NSImage(size: target)
        out.lockFocus(); draw(in: NSRect(origin: .zero, size: target), from: src, operation: .copy, fraction: 1); out.unlockFocus()
        return out
    }
}

// MARK: - App / menu bar
final class AppDelegate: NSObject, NSApplicationDelegate {
    var status: NSStatusItem!
    var windows: [WallpaperWindow] = []
    let cam = BambuCamera()
    var statusLine = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
    var toggleItem = NSMenuItem(title: "Pause", action: #selector(toggle), keyEquivalent: "p")
    var fillItem = NSMenuItem(title: "Fill screen (crop)", action: #selector(toggleFill), keyEquivalent: "f")
    var running = true

    func applicationDidFinishLaunching(_ n: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = NSImage(systemSymbolName: "printer.fill", accessibilityDescription: "Printer cam")
        let m = NSMenu()
        statusLine.isEnabled = false; m.addItem(statusLine); m.addItem(.separator())
        toggleItem.target = self; m.addItem(toggleItem)
        fillItem.target = self; fillItem.state = Settings.fill ? .on : .off; m.addItem(fillItem)
        let set = NSMenuItem(title: "Printer settings…", action: #selector(settings), keyEquivalent: ","); set.target = self; m.addItem(set)
        let lg = NSMenuItem(title: "Open log", action: #selector(openLog), keyEquivalent: ""); lg.target = self; m.addItem(lg)
        m.addItem(.separator())
        let q = NSMenuItem(title: "Quit PrinterCam Wallpaper", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); m.addItem(q)
        status.menu = m
        buildWindows()
        NotificationCenter.default.addObserver(self, selector: #selector(buildWindows), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        cam.onFrame = { [weak self] img in DispatchQueue.main.async { self?.windows.forEach { $0.show(img) }; self?.statusLine.title = "Live — \(Settings.host)" } }
        cam.onStatus = { [weak self] s in DispatchQueue.main.async {
            self?.statusLine.title = String(s.prefix(70)); if let sp = ProcessInfo.processInfo.environment["PCW_STATUS_SNAPSHOT"] { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.windows.first?.snapshot(sp) } }
            let shown = s == "Connected" ? "Connected — waiting for the first picture…" : s
            self?.windows.forEach { if $0.imageView.image == nil || s != "Connected" { $0.label.isHidden = false; $0.label.stringValue = "🖨️ PrinterCam Wallpaper \(appVersion)\n\(shown)" } } } }
        if Settings.accessCode.isEmpty { settings() } else { cam.start() }
    }
    @objc func buildWindows() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.map { let w = WallpaperWindow(screen: $0); w.orderBack(nil); return w }
    }
    @objc func toggle() {
        running.toggle()
        if running { cam.start(); windows.forEach { $0.orderBack(nil) }; toggleItem.title = "Pause" }
        else { cam.stop(); windows.forEach { $0.orderOut(nil) }; toggleItem.title = "Resume"; statusLine.title = "Paused (normal wallpaper showing)" }
    }
    @objc func openLog() { NSWorkspace.shared.open(logURL) }
    @objc func toggleFill() { Settings.fill.toggle(); fillItem.state = Settings.fill ? .on : .off }
    @objc func settings() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert(); a.messageText = "Bambu printer settings"
        a.informativeText = "Printer IP address and the 8-character LAN access code (on the printer screen: Settings → WLAN/Network)."
        let ip = NSTextField(frame: NSRect(x: 0, y: 30, width: 260, height: 24)); ip.stringValue = Settings.host; ip.placeholderString = "192.168.1.102"
        let code = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); code.stringValue = Settings.accessCode; code.placeholderString = "Access code"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 56)); box.addSubview(ip); box.addSubview(code)
        a.accessoryView = box; a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn {
            Settings.host = ip.stringValue.trimmingCharacters(in: .whitespaces)
            Settings.accessCode = code.stringValue.trimmingCharacters(in: .whitespaces)
            cam.stop(); if running { cam.start() }
        }
    }
}
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
