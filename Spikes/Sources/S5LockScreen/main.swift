// SPDX-License-Identifier: GPL-3.0-or-later
//
// M0-S5 — Kilit ekranı üstü pencere (docs/spikes/S5.md).
//
// Yöntem: SkyLight'ta yüksek mutlak seviyeli özel bir "space" oluşturup test penceresini o alana taşımak.
// Tüm private çağrılar dlopen/dlsym ile dinamik; sembol yoksa "unsupported" raporlanır, çökme yok.
// Kullanım: S5LockScreen.app --args [--level 400] [--duration 180] [--keep-on-unlock] [--out dosya.json]

import AppKit
import SpikeSupport

// MARK: - SkyLight köprüsü (yalnız dlsym)

typealias SpaceID = UInt64
typealias FnMainConnection = @convention(c) () -> Int32
typealias FnSpaceCreate = @convention(c) (Int32, Int32, CFDictionary?) -> SpaceID
typealias FnSpaceSetLevel = @convention(c) (Int32, SpaceID, Int32) -> Void
typealias FnShowSpaces = @convention(c) (Int32, CFArray) -> Void
typealias FnSpaceAddWindows = @convention(c) (Int32, SpaceID, CFArray, Int32) -> Void
typealias FnSpaceDestroy = @convention(c) (Int32, SpaceID) -> Void
typealias FnCopySpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

struct SkyLight {
    let mainConnection: FnMainConnection
    let spaceCreate: FnSpaceCreate
    let spaceSetLevel: FnSpaceSetLevel
    let showSpaces: FnShowSpaces
    let hideSpaces: FnShowSpaces
    let addWindows: FnSpaceAddWindows
    let spaceDestroy: FnSpaceDestroy
    let copySpacesForWindows: FnCopySpacesForWindows?

    /// Eksik sembol adları (varsa yükleme başarısız sayılır).
    static func load() -> (SkyLight?, missing: [String]) {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else {
            return (nil, ["dlopen SkyLight"])
        }
        var missing: [String] = []
        func sym<T>(_ name: String, _: T.Type) -> T? {
            guard let p = dlsym(handle, name) else { missing.append(name); return nil }
            return unsafeBitCast(p, to: T.self)
        }
        let a = sym("SLSMainConnectionID", FnMainConnection.self)
        let b = sym("SLSSpaceCreate", FnSpaceCreate.self)
        let c = sym("SLSSpaceSetAbsoluteLevel", FnSpaceSetLevel.self)
        let d = sym("SLSShowSpaces", FnShowSpaces.self)
        let e = sym("SLSHideSpaces", FnShowSpaces.self)
        let f = sym("SLSSpaceAddWindowsAndRemoveFromSpaces", FnSpaceAddWindows.self)
        let g = sym("SLSSpaceDestroy", FnSpaceDestroy.self)
        let h = sym("SLSCopySpacesForWindows", FnCopySpacesForWindows.self)
        guard let a, let b, let c, let d, let e, let f, let g else { return (nil, missing) }
        return (SkyLight(mainConnection: a, spaceCreate: b, spaceSetLevel: c, showSpaces: d, hideSpaces: e,
                         addWindows: f, spaceDestroy: g, copySpacesForWindows: h), missing)
    }
}

// MARK: - Sonuç

struct Event: Codable {
    var t: Double
    var kind: String
    var detail: String?
}

struct Result: Codable {
    var spike = "M0-S5"
    var environment = EnvironmentInfo.current()
    var level: Int
    var hideOnUnlock: Bool
    var symbolsMissing: [String]
    var connection: Int32?
    var spaceID: UInt64?
    var selfTestWindowInSpace: Bool?
    var lockCycles: Int
    var framesWhileLocked: Int
    var framesWhileUnlocked: Int
    var lockedSeconds: Double
    var events: [Event]
}

// MARK: - Uygulama

let arguments = Arguments()
let level = arguments.int("--level", default: 400)
let duration = arguments.double("--duration", default: 180)
let hideOnUnlock = !arguments.flag("--keep-on-unlock")

@MainActor
final class Controller: NSObject, NSApplicationDelegate {
    var panel: NSPanel!
    var label: NSTextField!
    var bar: NSView!
    var sky: SkyLight?
    var missing: [String] = []
    var connection: Int32?
    var space: SpaceID?
    var selfTest: Bool?
    var events: [Event] = []
    var locked = false
    var lockStart = 0.0
    var lockedSeconds = 0.0
    var lockCycles = 0
    var framesLocked = 0
    var framesUnlocked = 0
    var link: CADisplayLink?
    let start = now()

    func record(_ kind: String, _ detail: String? = nil) {
        events.append(Event(t: now() - start, kind: kind, detail: detail))
        log("\(kind)\(detail.map { ": \($0)" } ?? "")")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let size = CGSize(width: 560, height: 180)
        let frame = CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.minY + screen.frame.height * 0.22,
                           width: size.width, height: size.height)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.12, alpha: 0.85)
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

        let content = NSView(frame: CGRect(origin: .zero, size: size))
        label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 34, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.frame = CGRect(x: 0, y: 70, width: size.width, height: 60)
        content.addSubview(label)
        let caption = NSTextField(labelWithString: "Lirevo S5 — kilit ekranı testi")
        caption.font = .systemFont(ofSize: 15)
        caption.textColor = NSColor(white: 1, alpha: 0.7)
        caption.alignment = .center
        caption.frame = CGRect(x: 0, y: 130, width: size.width, height: 24)
        content.addSubview(caption)
        // Kare kare kayan çubuk: kilitliyken çizimin sürüp sürmediğini gözle görmek için.
        bar = NSView(frame: CGRect(x: 0, y: 30, width: 60, height: 10))
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(srgbRed: 1, green: 0.62, blue: 0.25, alpha: 1).cgColor
        content.addSubview(bar)
        panel.contentView = content
        panel.orderFrontRegardless()

        installSpace()

        link = content.displayLink(target: self, selector: #selector(tick(_:)))
        link?.add(to: .main, forMode: .common)

        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(screenLocked), name: .init("com.apple.screenIsLocked"), object: nil)
        center.addObserver(self, selector: #selector(screenUnlocked), name: .init("com.apple.screenIsUnlocked"), object: nil)
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(screensSlept), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(screensWoke), name: NSWorkspace.screensDidWakeNotification, object: nil)

        record("başladı", "seviye \(level), kilit açılınca gizle: \(hideOnUnlock), süre \(Int(duration)) sn")
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [self] in
            MainActor.assumeIsolated { finish() }
        }
        signal(SIGINT, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.finish() } }
        source.resume()
        sigint = source
    }
    var sigint: DispatchSourceSignal?

    func installSpace() {
        let (loaded, missing) = SkyLight.load()
        self.missing = missing
        guard let sky = loaded else {
            record("desteklenmiyor", "eksik semboller: \(missing.joined(separator: ", "))")
            return
        }
        self.sky = sky
        let cid = sky.mainConnection()
        connection = cid
        let sid = sky.spaceCreate(cid, 1, nil)
        space = sid
        record("alan oluşturuldu", "bağlantı \(cid), alan \(sid)")
        guard sid != 0 else { record("hata", "SLSSpaceCreate 0 döndü"); return }
        // Bu çağrılar void döndürür; başarı yalnız öz-test ve gözlemle anlaşılır.
        sky.spaceSetLevel(cid, sid, Int32(level))
        sky.showSpaces(cid, [NSNumber(value: sid)] as CFArray)
        sky.addWindows(cid, sid, [NSNumber(value: panel.windowNumber)] as CFArray, 7)
        record("pencere alana taşındı", "pencere \(panel.windowNumber)")
        // Öz-test: pencere gerçekten bu alanda mı?
        if let copy = sky.copySpacesForWindows,
           let spaces = copy(cid, 0x7, [NSNumber(value: panel.windowNumber)] as CFArray)?.takeRetainedValue() as? [NSNumber] {
            selfTest = spaces.contains { $0.uint64Value == sid }
            record("öz-test", "pencerenin alanları \(spaces.map(\.uint64Value)), sonuç \(selfTest! ? "geçti" : "KALDI")")
        } else {
            record("öz-test", "SLSCopySpacesForWindows yok veya boş")
        }
    }

    @objc func tick(_ link: CADisplayLink) {
        let t = now() - start
        let date = Date()
        label.stringValue = date.formatted(date: .omitted, time: .standard) + String(format: "  %.0f sn", t)
        let w = panel.frame.width - 60
        bar.frame.origin.x = (sin(t * 2) * 0.5 + 0.5) * w
        if locked { framesLocked += 1 } else { framesUnlocked += 1 }
    }

    @objc func screenLocked() {
        locked = true
        lockStart = now()
        lockCycles += 1
        record("kilitlendi", "döngü \(lockCycles)")
        if hideOnUnlock { panel.orderFrontRegardless() }
    }

    @objc func screenUnlocked() {
        if locked { lockedSeconds += now() - lockStart }
        locked = false
        record("kilit açıldı", String(format: "kilitli kare: %d", framesLocked))
        if hideOnUnlock { panel.orderOut(nil) }
    }

    @objc func screensSlept() { record("ekran uyudu") }
    @objc func screensWoke() { record("ekran uyandı") }

    var finished = false
    func finish() {
        guard !finished else { return }
        finished = true
        if locked { lockedSeconds += now() - lockStart }
        link?.invalidate()
        panel.orderOut(nil)
        if let sky, let cid = connection, let sid = space, sid != 0 {
            sky.hideSpaces(cid, [NSNumber(value: sid)] as CFArray)
            sky.spaceDestroy(cid, sid)
            record("alan kaldırıldı")
        }
        let result = Result(
            level: level, hideOnUnlock: hideOnUnlock, symbolsMissing: missing, connection: connection, spaceID: space,
            selfTestWindowInSpace: selfTest, lockCycles: lockCycles,
            framesWhileLocked: framesLocked, framesWhileUnlocked: framesUnlocked, lockedSeconds: lockedSeconds,
            events: events)
        Report.write(result, to: arguments.string("--out"))
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = Controller()
app.delegate = controller
app.run()
