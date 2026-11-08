// SPDX-License-Identifier: GPL-3.0-or-later
//
// M0-S6 — Fisheye performansı (docs/spikes/S6.md).
//
// Kullanım (paket: Spikes/bundle.sh S6Fisheye):
//   S6Fisheye.app --args --mode swiftui|metal [--screen N] [--duration 30] [--fps 60] [--no-lens] [--transparent] [--out dosya.json]
// Tam ekran pencere açar, süre dolunca veya Esc ile kapanır ve JSON yazar.

import AppKit
import MetalKit
import QuartzCore
import SpikeSupport
import SwiftUI

let arguments = Arguments()
let mode = arguments.string("--mode") ?? "swiftui"
let duration = arguments.double("--duration", default: 30)
let warmup = 2.0
let transparent = arguments.flag("--transparent")
let screenIndex = arguments.int("--screen", default: 0)
/// Kare hızı sınırı (ör. 60); verilmezse ekranın en yüksek hızı.
let fpsLimit: Int? = arguments.string("--fps").flatMap(Int.init)
/// Lens kapalı karşılaştırma (Hareketi Azalt durumu).
let noLens = arguments.flag("--no-lens")

/// Ana iş parçacığı kare zamanlaması: ekran display link'i. SwiftUI yolunda ana iş parçacığı
/// tıkanırsa geri çağırmalar gecikir; GPU tarafı tıkanmalarını görmez (Instruments gerekir).
@MainActor
final class FrameProbe: NSObject {
    var timestamps: [Double] = []
    var targetTimestamps: [Double] = []
    var link: CADisplayLink?
    var bodyAtStart = 0

    func attach(to view: NSView) {
        link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link?.add(to: .main, forMode: .common)
    }

    @objc func tick(_ link: CADisplayLink) {
        timestamps.append(now())
        targetTimestamps.append(link.targetTimestamp)
    }
}

struct Result: Codable {
    var spike = "M0-S6"
    var environment = EnvironmentInfo.current()
    var mode: String
    var transparent: Bool
    var fpsLimit: Int?
    var lens: Bool
    var screen: ScreenInfo
    var measuredSeconds: Double
    var mainThreadFrameInterval: Stats
    var mainThreadHitches: Int               // > 1.5 × beklenen aralık
    var swiftUIBodyEvaluationsPerSecond: Double?
    var gpuTime: Stats?
    var presentedInterval: Stats?
    var presentedHitches: Int?
    var encodeTime: Stats?
    var cpuPercent: Double
    var residentMB: Double
}

struct ScreenInfo: Codable {
    var name: String
    var pointSize: [Double]
    var pixelSize: [Double]
    var maximumFramesPerSecond: Int
}

func residentMB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    return kr == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : -1
}

func intervals(_ ts: [Double]) -> [Double] { zip(ts.dropFirst(), ts).map { $0 - $1 } }

@MainActor
final class SpikeController: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    let probe = FrameProbe()
    var metal: MetalFisheye?
    var cpu = CPUMeter()
    var measureStart = 0.0
    var escMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let screens = NSScreen.screens
        guard screenIndex < screens.count else {
            log("!! --screen \(screenIndex) yok; ekran sayısı \(screens.count)")
            NSApp.terminate(nil); return
        }
        let screen = screens[screenIndex]
        log("Ekran: \(screen.localizedName) \(Int(screen.frame.width))×\(Int(screen.frame.height)) pt, ölçek \(screen.backingScaleFactor), en fazla \(screen.maximumFramesPerSecond) Hz")

        window = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
        window.level = .floating
        window.isOpaque = !transparent
        window.backgroundColor = transparent ? .clear : SceneSpec.background
        window.ignoresMouseEvents = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.setFrame(screen.frame, display: true)

        guard let libraryURL = Bundle.main.url(forResource: "default", withExtension: "metallib") else {
            log("!! default.metallib paket içinde yok (bundle.sh Metal Toolchain ile derler)")
            NSApp.terminate(nil); return
        }

        let content: NSView
        do {
            if mode == "metal" {
                let view = MTKView(frame: screen.frame, device: MTLCreateSystemDefaultDevice())
                view.colorPixelFormat = .bgra8Unorm
                view.preferredFramesPerSecond = fpsLimit ?? screen.maximumFramesPerSecond
                view.layer?.isOpaque = !transparent
                view.drawableSize = CGSize(width: screen.frame.width * screen.backingScaleFactor,
                                           height: screen.frame.height * screen.backingScaleFactor)
                let library = try view.device!.makeLibrary(URL: libraryURL)
                let renderer = try MetalFisheye(view: view, library: library, transparent: transparent)
                view.delegate = renderer
                metal = renderer
                content = view
            } else {
                let shaders = ShaderLibrary(url: libraryURL)
                content = NSHostingView(rootView: SwiftUIFisheye(start: Date(), shaders: shaders, transparent: transparent, fps: fpsLimit, lensEnabled: !noLens))
            }
        } catch {
            log("!! Kurulum hatası: \(error)")
            NSApp.terminate(nil); return
        }
        window.contentView = content
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        probe.attach(to: content)

        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.finish() }
            return event
        }
        log("Mod: \(mode)\(transparent ? " (saydam)" : ""), ısınma \(warmup) sn, ölçüm \(duration) sn. Esc ile erken bitir.")
        DispatchQueue.main.asyncAfter(deadline: .now() + warmup) { [self] in
            MainActor.assumeIsolated { beginMeasuring() }
        }
    }

    func beginMeasuring() {
        probe.timestamps.removeAll()
        probe.targetTimestamps.removeAll()
        probe.bodyAtStart = BodyCounter.evaluations
        cpu = CPUMeter()
        measureStart = now()
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [self] in
            MainActor.assumeIsolated { finish() }
        }
    }

    var finished = false
    func finish() {
        guard !finished else { return }
        finished = true
        let elapsed = max(0.001, now() - measureStart)
        let screen = window.screen ?? NSScreen.main!
        let expected = 1.0 / Double(screen.maximumFramesPerSecond)
        let expectedContent = 1.0 / Double(fpsLimit ?? screen.maximumFramesPerSecond)
        let main = intervals(probe.timestamps)
        var result = Result(
            mode: mode, transparent: transparent, fpsLimit: fpsLimit, lens: !noLens,
            screen: ScreenInfo(
                name: screen.localizedName,
                pointSize: [screen.frame.width, screen.frame.height],
                pixelSize: [screen.frame.width * screen.backingScaleFactor, screen.frame.height * screen.backingScaleFactor],
                maximumFramesPerSecond: screen.maximumFramesPerSecond),
            measuredSeconds: elapsed,
            mainThreadFrameInterval: Stats(main),
            mainThreadHitches: main.filter { $0 > expected * 1.5 }.count,
            cpuPercent: cpu.averagePercent(),
            residentMB: residentMB())
        if mode == "swiftui" {
            result.swiftUIBodyEvaluationsPerSecond = Double(BodyCounter.evaluations - probe.bodyAtStart) / elapsed
        }
        if let metal {
            let s = metal.samples.snapshot
            let presented = intervals(s.presented.filter { $0 >= measureStart - 1 })
            result.gpuTime = Stats(s.gpu)
            result.presentedInterval = Stats(presented)
            result.presentedHitches = presented.filter { $0 > expectedContent * 1.5 }.count
            result.encodeTime = Stats(s.encode)
        }
        log("Ana iş parçacığı kare aralığı: \(result.mainThreadFrameInterval.describeMilliseconds()), takılma \(result.mainThreadHitches)")
        if let b = result.swiftUIBodyEvaluationsPerSecond { log(String(format: "SwiftUI gövde değerlendirme: %.1f/sn", b)) }
        if let g = result.gpuTime { log("GPU süresi: \(g.describeMilliseconds())") }
        if let p = result.presentedInterval { log("Sunum aralığı: \(p.describeMilliseconds()), takılma \(result.presentedHitches ?? 0)") }
        log(String(format: "CPU: %%%.1f, bellek: %.0f MB", result.cpuPercent, result.residentMB))
        Report.write(result, to: arguments.string("--out"))
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let controller = SpikeController()
app.delegate = controller
app.run()
