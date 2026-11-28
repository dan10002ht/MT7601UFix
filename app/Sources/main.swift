// MT Wi-Fi: a menu-bar Wi-Fi menu for the MediaTek MT7601U (RT2870USBWirelessDriver) that looks like macOS's own.
import AppKit
import Security

// MARK: - Log (~/Library/Logs/MTWiFiMenu.log, never contains passwords)

let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/MTWiFiMenu.log")
func log(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let line = "\(f.string(from: Date())) \(s)\n"
    if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
    else { try? Data(line.utf8).write(to: logURL) }
}

// MARK: - Model

struct Network: Hashable {
    let ssid: String
    let rssi: Int
    let channel: Int
    let secure: Bool
    let auth: Int32   // NDIS auth mode for rt_connect
    let enc: Int32    // NDIS encryption mode
    let supported: Bool

    var bars: Int { rssi >= -60 ? 3 : rssi >= -72 ? 2 : 1 }

    init(_ b: rt_bss) {
        var raw = b
        ssid = withUnsafeBytes(of: &raw.ssid) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
        rssi = Int(b.rssi)
        channel = Int(b.channel)
        secure = b.secure != 0
        if !secure {
            auth = 0; enc = 1; supported = true
        } else if b.rsn != 0 && b.rsnPSK != 0 {
            auth = 7; enc = b.rsnCCMP != 0 ? 6 : 4; supported = true
        } else if b.wpa != 0 && b.wpaPSK != 0 {
            auth = 4; enc = 4; supported = true
        } else {
            auth = 0; enc = 0; supported = false   // WEP, WPA3-only, Enterprise
        }
    }
}

enum Keychain {
    static let service = "io.github.dan10002ht.MTWiFiMenu"
    static func get(_ ssid: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: ssid, kSecReturnData as String: true]
        var r: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ ssid: String, _ pw: String) {
        delete(ssid)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: ssid, kSecAttrLabel as String: "Wi-Fi \(ssid)",
                                kSecValueData as String: Data(pw.utf8)]
        SecItemAdd(q as CFDictionary, nil)
    }
    static func delete(_ ssid: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: ssid]
        SecItemDelete(q as CFDictionary)
    }
}

final class Store {
    private let d = UserDefaults.standard
    var enabled: Bool { get { d.object(forKey: "enabled") as? Bool ?? true } set { d.set(newValue, forKey: "enabled") } }
    var known: [String] { get { d.stringArray(forKey: "known") ?? [] } set { d.set(newValue, forKey: "known") } }
    var lastSSID: String? { get { d.string(forKey: "last") } set { d.set(newValue, forKey: "last") } }
    func remember(_ ssid: String) { var k = known.filter { $0 != ssid }; k.insert(ssid, at: 0); known = k; lastSSID = ssid }
    func forget(_ ssid: String) { known = known.filter { $0 != ssid }; if lastSSID == ssid { lastSSID = nil }; Keychain.delete(ssid) }
}

// MARK: - Menu row views (custom so they look like the macOS Wi-Fi menu)

final class HoverRow: NSView {
    var onClick: (() -> Void)?
    var highlightable = true
    override func draw(_ dirtyRect: NSRect) {
        if highlightable, enclosingMenuItem?.isHighlighted == true {
            NSColor.labelColor.withAlphaComponent(0.1).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: 5, yRadius: 5).fill()
        }
    }
    override func mouseUp(with event: NSEvent) {
        guard let item = enclosingMenuItem, let menu = item.menu else { return }
        menu.cancelTracking()
        let action = onClick
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { action?() }
    }
}

func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular, variable: Double? = nil) -> NSImage? {
    let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
    let img = variable != nil
        ? NSImage(systemSymbolName: name, variableValue: variable!, accessibilityDescription: nil)
        : NSImage(systemSymbolName: name, accessibilityDescription: nil)
    return img?.withSymbolConfiguration(cfg)
}

func networkRow(_ n: Network, connected: Bool, connecting: Bool, onClick: @escaping () -> Void) -> NSMenuItem {
    let item = NSMenuItem()
    let row = HoverRow(frame: NSRect(x: 0, y: 0, width: 300, height: 34))
    row.onClick = onClick

    let circle = NSView(frame: NSRect(x: 14, y: 4, width: 26, height: 26))
    circle.wantsLayer = true
    circle.layer?.cornerRadius = 13
    circle.layer?.backgroundColor = connected ? NSColor.controlAccentColor.cgColor
                                              : NSColor.labelColor.withAlphaComponent(0.1).cgColor
    let glyph = NSImageView(frame: NSRect(x: 5, y: 5, width: 16, height: 16))
    glyph.image = symbol("wifi", size: 12, weight: .semibold, variable: Double(n.bars) / 3.0)
    glyph.contentTintColor = connected ? .white : .labelColor
    circle.addSubview(glyph)
    row.addSubview(circle)

    let name = NSTextField(labelWithString: n.ssid)
    name.font = .menuFont(ofSize: 13)
    name.textColor = n.supported ? .labelColor : .secondaryLabelColor
    name.lineBreakMode = .byTruncatingTail
    name.frame = NSRect(x: 48, y: 9, width: 200, height: 17)
    row.addSubview(name)

    if connecting {
        let spin = NSProgressIndicator(frame: NSRect(x: 270, y: 10, width: 14, height: 14))
        spin.style = .spinning; spin.controlSize = .small; spin.startAnimation(nil)
        row.addSubview(spin)
    } else if n.secure {
        let lock = NSImageView(frame: NSRect(x: 268, y: 9, width: 16, height: 16))
        lock.image = symbol("lock.fill", size: 11)
        lock.contentTintColor = .secondaryLabelColor
        row.addSubview(lock)
    }
    item.view = row
    if !n.supported { item.toolTip = "Unsupported security (WEP / WPA3 / Enterprise)" }
    return item
}

func headerItem(_ text: String) -> NSMenuItem {
    let item = NSMenuItem()
    let v = HoverRow(frame: NSRect(x: 0, y: 0, width: 300, height: 22))
    v.highlightable = false
    let l = NSTextField(labelWithString: text)
    l.font = .systemFont(ofSize: 11, weight: .semibold)
    l.textColor = .secondaryLabelColor
    l.frame = NSRect(x: 14, y: 3, width: 270, height: 15)
    v.addSubview(l)
    item.view = v
    return item
}

// MARK: - App

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = NSMenu()
    let store = Store()
    let q = DispatchQueue(label: "rtwifi")   // all driver calls are serialized here

    var networks: [Network] = []
    var present = false
    var connected = false
    var currentSSID = ""
    var currentRSSI = -100
    var connecting: String?
    var connectStarted = Date.distantPast
    var lastScan = Date.distantPast
    var lastAutoTry = Date.distantPast
    var scanning = false
    var menuOpen = false

    func applicationDidFinishLaunching(_ n: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        status.menu = menu
        status.button?.imagePosition = .imageOnly
        importWifiUtilityProfile()
        refreshIcon()
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.poll() }
        poll()
    }

    // One-time import of the network saved by Wifi-Utility (~/Library/Preferences/ActiveProfileSetting.plist).
    func importWifiUtilityProfile() {
        guard !UserDefaults.standard.bool(forKey: "importedWifiUtility") else { return }
        UserDefaults.standard.set(true, forKey: "importedWifiUtility")
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/ActiveProfileSetting.plist")
        guard let data = try? Data(contentsOf: url),
              let arr = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else { return }
        for p in arr {
            guard let ssid = p["SSID"] as? String, !ssid.isEmpty else { continue }
            if let pw = p["WPAPSK"] as? String, pw.utf8.count >= 8, Keychain.get(ssid) == nil { Keychain.set(ssid, pw) }
            if !store.known.contains(ssid) { store.known = store.known + [ssid] }
        }
    }

    // MARK: polling / auto-join

    func poll() {
        q.async { [self] in
            let p = rt_available() != 0
            var c = false, ssid = "", rssi: Int32 = -100
            if p {
                c = rt_connected() != 0
                if c {
                    var buf = [CChar](repeating: 0, count: 33)
                    if rt_current_ssid(&buf, 33) == 0 { ssid = String(cString: buf) }
                    _ = rt_current_rssi(&rssi)
                }
            }
            DispatchQueue.main.async { [self] in
                if c != connected || ssid != currentSSID { log("link \(c ? "up" : "down") ssid=\(ssid)") }
                present = p; connected = c; currentSSID = ssid; currentRSSI = Int(rssi)
                if c, let t = connecting, t == ssid { connecting = nil; store.remember(ssid); log("connected to \(ssid)") }
                if let _ = connecting, Date().timeIntervalSince(connectStarted) > 25 { connecting = nil }
                refreshIcon()
                if menuOpen { rebuildMenu() }
                autoJoin()
            }
        }
    }

    func autoJoin() {
        guard present, store.enabled, !connected, connecting == nil else { return }
        if Date().timeIntervalSince(lastScan) > 20 { scan(); return }
        guard Date().timeIntervalSince(lastAutoTry) > 15 else { return }
        let known = store.known
        let candidates = networks.filter { known.contains($0.ssid) && $0.supported }
            .sorted { (known.firstIndex(of: $0.ssid) ?? 99, -$0.rssi) < (known.firstIndex(of: $1.ssid) ?? 99, -$1.rssi) }
        guard let n = candidates.first else { return }
        if n.secure, Keychain.get(n.ssid) == nil { return }
        lastAutoTry = Date()
        join(n, password: n.secure ? Keychain.get(n.ssid) : nil)
    }

    func scan(then: (() -> Void)? = nil) {
        guard present, !scanning else { then?(); return }
        scanning = true
        lastScan = Date()
        q.async { [self] in
            _ = rt_scan()
            Thread.sleep(forTimeInterval: 3.5)
            var buf = [rt_bss](repeating: rt_bss(), count: 64)
            let k = Int(rt_list(&buf, 64))
            var best: [String: Network] = [:]
            for i in 0..<max(k, 0) {
                let n = Network(buf[i])
                if let o = best[n.ssid], o.rssi >= n.rssi { continue }
                best[n.ssid] = n
            }
            DispatchQueue.main.async { [self] in
                networks = best.values.sorted { $0.rssi > $1.rssi }
                scanning = false
                if menuOpen { rebuildMenu() }
                then?()
            }
        }
    }

    // MARK: actions

    func join(_ n: Network, password: String?) {
        connecting = n.ssid
        connectStarted = Date()
        refreshIcon()
        q.async { [self] in
            if rt_connected() != 0 { _ = rt_disconnect(); Thread.sleep(forTimeInterval: 0.5) }
            let r = rt_connect(n.ssid, password, n.auth, n.enc)
            log("join \(n.ssid) auth=\(n.auth) enc=\(n.enc) withPassword=\(password != nil) -> \(r)")
            DispatchQueue.main.async { [self] in
                if r != 0 { connecting = nil; alert("Could not join “\(n.ssid)”", "The driver returned error 0x\(String(UInt32(bitPattern: r), radix: 16)).") }
                watchJoin(n, password: password)
            }
        }
    }

    // If a newly typed password never leads to a connection, ask again instead of failing silently.
    func watchJoin(_ n: Network, password: String?) {
        let started = connectStarted
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [self] in
            guard connectStarted == started else { return }          // a newer attempt is running
            if connected && currentSSID == n.ssid { log("joined \(n.ssid)"); return }
            log("join \(n.ssid) timed out (connected=\(connected) current=\(currentSSID))")
            connecting = nil
            refreshIcon()
            if n.secure, password != nil, !store.known.contains(n.ssid) {
                Keychain.delete(n.ssid)
                askPassword(n, retry: true)
            }
        }
    }

    func clicked(_ n: Network) {
        log("click \(n.ssid) secure=\(n.secure) auth=\(n.auth) enc=\(n.enc) supported=\(n.supported) rssi=\(n.rssi)")
        guard n.supported else {
            alert("“\(n.ssid)” uses unsupported security", "This adapter's driver supports open, WPA-Personal and WPA2-Personal networks only.")
            return
        }
        if connected && currentSSID == n.ssid { return }
        store.enabled = true
        if !n.secure { join(n, password: nil); return }
        if let pw = Keychain.get(n.ssid) { join(n, password: pw) } else { askPassword(n, retry: false) }
    }

    func askPassword(_ n: Network, retry: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.icon = symbol("wifi", size: 40, weight: .medium)
        a.messageText = retry ? "Could not join “\(n.ssid)”. Check the password." : "The Wi-Fi network “\(n.ssid)” requires a WPA2 password."
        a.informativeText = "Enter the password. It is stored in your login keychain."
        let box = NSStackView(frame: NSRect(x: 0, y: 0, width: 260, height: 52))
        box.orientation = .vertical; box.alignment = .leading; box.spacing = 6
        let secure = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        let plain = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        plain.isHidden = true
        secure.placeholderString = "Password"; plain.placeholderString = "Password"
        let show = NSButton(checkboxWithTitle: "Show password", target: nil, action: nil)
        final class Toggle: NSObject {
            let s: NSSecureTextField, p: NSTextField
            init(_ s: NSSecureTextField, _ p: NSTextField) { self.s = s; self.p = p }
            @objc func flip(_ b: NSButton) {
                if b.state == .on { p.stringValue = s.stringValue; s.isHidden = true; p.isHidden = false }
                else { s.stringValue = p.stringValue; p.isHidden = true; s.isHidden = false }
            }
        }
        let t = Toggle(secure, plain)
        show.target = t; show.action = #selector(Toggle.flip(_:))
        box.addArrangedSubview(secure); box.addArrangedSubview(plain); box.addArrangedSubview(show)
        for f in [secure, plain] { f.widthAnchor.constraint(equalToConstant: 260).isActive = true }
        a.accessoryView = box
        a.addButton(withTitle: "Join")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = secure
        log("password prompt for \(n.ssid) retry=\(retry)")
        let resp = a.runModal()
        let pw = show.state == .on ? plain.stringValue : secure.stringValue
        withExtendedLifetime(t) {}
        guard resp == .alertFirstButtonReturn else { log("password prompt cancelled"); return }
        guard pw.utf8.count >= 8 && pw.utf8.count <= 63 else {
            alert("Invalid password", "WPA passwords are 8–63 characters.")
            return
        }
        Keychain.set(n.ssid, pw)
        join(n, password: pw)
    }

    @objc func toggleEnabled(_ s: NSSwitch) {
        store.enabled = s.state == .on
        if !store.enabled {
            connecting = nil
            q.async { _ = rt_disconnect() }
        } else {
            lastScan = .distantPast; lastAutoTry = .distantPast
        }
        poll()
    }

    @objc func disconnect() { store.enabled = false; q.async { _ = rt_disconnect() }; poll() }
    @objc func forgetCurrent() {
        let s = currentSSID
        guard !s.isEmpty else { return }
        store.forget(s)
        q.async { _ = rt_disconnect() }
        poll()
    }
    @objc func openNetworkSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension")!)
    }
    @objc func quit() { NSApp.terminate(nil) }

    func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert(); a.messageText = title; a.informativeText = text; a.runModal()
    }

    // MARK: UI

    func refreshIcon() {
        let img: NSImage?
        if !present || !store.enabled {
            img = symbol("wifi.slash", size: 14, weight: .medium)
        } else if connected {
            let bars = currentRSSI >= -60 ? 3 : currentRSSI >= -72 ? 2 : 1
            img = symbol("wifi", size: 14, weight: .medium, variable: Double(bars) / 3.0)
        } else {
            img = symbol("wifi", size: 14, weight: .medium, variable: 0)
        }
        img?.isTemplate = true
        status.button?.image = img
        status.button?.appearsDisabled = connecting == nil && !connected && present && store.enabled
    }

    func menuNeedsUpdate(_ m: NSMenu) { rebuildMenu() }
    func menuWillOpen(_ m: NSMenu) {
        menuOpen = true
        if Date().timeIntervalSince(lastScan) > 8 { scan() }
    }
    func menuDidClose(_ m: NSMenu) { menuOpen = false }

    func rebuildMenu() {
        menu.removeAllItems()

        // "Wi-Fi" title + switch
        let top = NSMenuItem()
        let tv = HoverRow(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        tv.highlightable = false
        let title = NSTextField(labelWithString: "Wi-Fi")
        title.font = .systemFont(ofSize: 13, weight: .bold)
        title.frame = NSRect(x: 14, y: 6, width: 150, height: 18)
        tv.addSubview(title)
        let sw = NSSwitch(frame: NSRect(x: 250, y: 4, width: 38, height: 22))
        sw.controlSize = .mini
        sw.state = store.enabled && present ? .on : .off
        sw.isEnabled = present
        sw.target = self; sw.action = #selector(toggleEnabled(_:))
        tv.addSubview(sw)
        top.view = tv
        menu.addItem(top)

        guard present else {
            menu.addItem(headerItem("No Wi-Fi adapter connected (MT7601U)"))
            addFooter()
            return
        }
        guard store.enabled else { addFooter(); return }

        menu.addItem(.separator())
        let known = store.known
        let cur = networks.first { $0.ssid == currentSSID }
        let knownNets = networks.filter { known.contains($0.ssid) && $0.ssid != currentSSID }
        let others = networks.filter { !known.contains($0.ssid) && $0.ssid != currentSSID }

        if connected, !currentSSID.isEmpty {
            menu.addItem(headerItem("Known Network"))
            let n = cur ?? Network(currentFallback())
            menu.addItem(networkRow(n, connected: true, connecting: false) {})
        }
        if !knownNets.isEmpty {
            if !(connected && !currentSSID.isEmpty) { menu.addItem(headerItem("Known Networks")) }
            for n in knownNets {
                menu.addItem(networkRow(n, connected: false, connecting: connecting == n.ssid) { [weak self] in self?.clicked(n) })
            }
        }
        menu.addItem(headerItem(scanning && networks.isEmpty ? "Searching…" : "Other Networks"))
        for n in others {
            menu.addItem(networkRow(n, connected: false, connecting: connecting == n.ssid) { [weak self] in self?.clicked(n) })
        }
        addFooter()
    }

    func currentFallback() -> rt_bss {
        var b = rt_bss()
        withUnsafeMutableBytes(of: &b.ssid) { dst in
            let u = Array(currentSSID.utf8.prefix(32))
            for (i, c) in u.enumerated() { dst[i] = c }
        }
        b.rssi = Int32(currentRSSI); b.secure = 1; b.rsn = 1; b.rsnPSK = 1; b.rsnCCMP = 1
        return b
    }

    func addFooter() {
        menu.addItem(.separator())
        if connected {
            let d = NSMenuItem(title: "Disconnect from “\(currentSSID)”", action: #selector(disconnect), keyEquivalent: "")
            d.target = self; menu.addItem(d)
            let f = NSMenuItem(title: "Forget This Network", action: #selector(forgetCurrent), keyEquivalent: "")
            f.target = self; menu.addItem(f)
            menu.addItem(.separator())
        }
        let s = NSMenuItem(title: "Network Settings…", action: #selector(openNetworkSettings), keyEquivalent: "")
        s.target = self; menu.addItem(s)
        let qi = NSMenuItem(title: "Quit MT Wi-Fi", action: #selector(quit), keyEquivalent: "")
        qi.target = self; menu.addItem(qi)
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
