// SPDX-License-Identifier: GPL-3.0-or-later

#if DEBUG || LIREVO_BENCH
import AppKit
import Core
import Darwin
import Language
import Lyrics
import os
import Rendering
import SwiftUI

/// M5-T10 kabul ölçümü: Sahne Modu koşullarında Fisheye'ın süreç CPU'su (docs/spikes/S6.md, ölçüt < %15, 60 fps).
///
/// Uygulama `-LirevoFisheyeBench YES` ile açılınca diğer servisler başlamaz; ana ekranı kaplayan opak pencerede sentetik
/// sözlerle (24 satır, 1,6 sn arayla, kelime zamanlı) Fisheye çizilir: yazı ekran yüksekliğinin %7'si, genişlik %70,
/// lens açık, 60 fps. 2 sn ısınmadan sonra ölçülür; sonuç stdout'a ve loga yazılır, uygulama kapanır. Esc erken çıkar.
///
/// Seçenekler: `-LirevoBenchDuration <sn>` (15), `-LirevoBenchFPS <n>` (60), `-LirevoBenchReduceMotion YES` (lens ve
/// kayma kapalı), `-LirevoBenchStyle visual|ship|fisheyeVisual` (varsayılan fisheye).
///
/// Yalnız Debug ya da `LIREVO_BENCH` derlemesinde vardır. Release ölçümü:
/// `xcodebuild … -configuration Release "SWIFT_ACTIVE_COMPILATION_CONDITIONS=\$(inherited) LIREVO_BENCH" build`.
@MainActor
enum FisheyeBench {
    static var isRequested: Bool { UserDefaults.standard.bool(forKey: "LirevoFisheyeBench") }

    private static var window: NSWindow?

    static func start() {
        let defaults = UserDefaults.standard
        // Komut satırı değerleri metin olarak gelir; `double/bool/integer(forKey:)` dönüştürür.
        let duration = defaults.object(forKey: "LirevoBenchDuration") != nil ? defaults.double(forKey: "LirevoBenchDuration") : 15
        let fps = defaults.object(forKey: "LirevoBenchFPS") != nil ? defaults.integer(forKey: "LirevoBenchFPS") : 60
        let reduceMotion = defaults.bool(forKey: "LirevoBenchReduceMotion")
        let style = LyricsStyle(setting: defaults.string(forKey: "LirevoBenchStyle")) ?? .fisheye
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }

        let size = screen.frame.size
        let model = LyricsPresentationModel()
        model.style = style
        model.appearance = LyricsAppearance(fontSize: size.height * 0.07, maxWidth: size.width * 0.7, scrimOpacity: 0,
                                            reduceMotion: reduceMotion)
        model.maxFramesPerSecond = fps
        model.isPlaying = true
        let document = syntheticDocument()
        let loop = (document.lines.last?.end ?? 1) + 1
        let start = Date()
        model.position = { Date().timeIntervalSince(start).truncatingRemainder(dividingBy: loop) }
        model.timeline = LyricsTimeline(document: document)
        if style == .fisheyeVisual || style == .visual {
            // Simgeler sentetik sözlerden gerçek eşleyiciyle (ölçüm başlamadan, ısınma süresinde).
            Task {
                let matches = await SymbolMapper(database: nil).matches(for: document)
                model.icons = LyricsIconSet.make(trackID: document.trackID, matches: matches, preferEmoji: false)
            }
        }

        let window = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
        window.contentView = NSHostingView(rootView: LyricsOverlayView(model: model)
            .background(Color(.sRGB, red: 0.08, green: 0.07, blue: 0.1)))
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        self.window = window
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { NSApp.terminate(nil) }
            return event
        }

        Task {
            try? await Task.sleep(for: .seconds(2))
            let cpu0 = processCPUTime(), wall0 = ContinuousClock.now, frames0 = metalFrames(in: window.contentView)
            try? await Task.sleep(for: .seconds(duration))
            let cpu = processCPUTime() - cpu0
            let elapsed = ContinuousClock.now - wall0
            let wall = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let frames = metalFrames(in: window.contentView) - frames0
            let gpu = LyricsMetalView.sharedRenderer?.recentGPUTimes.sorted() ?? []
            let gpuMedian = gpu.isEmpty ? 0 : gpu[gpu.count / 2] * 1000
            let summary = String(format: "Fisheye bench: CPU %.1f%% (1 çekirdek = %%100), %.1f kare/sn, GPU medyan %.2f ms, bellek %.0f MB, ekran %.0fx%.0f pt @%.0fx, stil %@, hareketi azalt %@, hedef %d fps, %.0f sn",
                                 cpu / wall * 100, Double(frames) / wall, gpuMedian, residentMemoryMB(), size.width, size.height,
                                 screen.backingScaleFactor, style.rawValue, reduceMotion ? "açık" : "kapalı", fps, wall)
            print(summary)
            Log.logger(.rendering).notice("\(summary, privacy: .public)")
            NSApp.terminate(nil)
        }
    }

    /// Görünüm ağacındaki Metal görünümünün kare sayısı (Visual stilde 0).
    static func metalFrames(in view: NSView?) -> Int {
        guard let view else { return 0 }
        if let metal = view as? LyricsMetalView { return metal.frameCount }
        return view.subviews.reduce(0) { $0 + metalFrames(in: $1) }
    }

    /// Kullanıcı + sistem CPU süresi (sn), tüm iş parçacıkları.
    static func processCPUTime() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    static func residentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
    }

    /// Telifsiz sentetik sözler (bu proje için yazıldı): 24 satır, 1,6 sn arayla, kelimeler satıra eşit dağıtılmış.
    static func syntheticDocument() -> LyricsDocument {
        let texts = [
            "Işık yavaşça yükselir", "Gece boyunca şehir uyanık", "Rüzgâr eski bir şarkı fısıldar",
            "Paper lanterns drift above the bay", "Every window holds a little sun", "Adımlarımız kaldırımda yankılanır",
            "We count the stars we never named", "Sokak lambaları tek tek söner", "Morning waits behind the hills",
            "Denizin sesi uzaktan gelir", "Hold the moment, let it glow", "Bir kuş çatıda şarkı söyler",
            "Silver rivers run through quiet towns", "Saat kulesi gece yarısını çalar", "Footsteps fading in the rain",
            "Yıldızlar suya düşer", "Light the way back home tonight", "Kalbim bir pusula gibi döner",
            "Echoes dancing on the walls", "Şafak sökerken yollar açılır", "Carry every song you know",
            "Sabah kahvesi buğulanır", "The city breathes a softer tune", "Ve ışık yeniden yükselir",
        ]
        let lines = texts.enumerated().map { index, text -> LyricLine in
            let start = 1 + Double(index) * 1.6
            let parts = text.split(separator: " ").map(String.init)
            let step = 1.4 / Double(parts.count)
            let words = parts.enumerated().map { i, word in
                LyricWord(text: word, start: start + Double(i) * step, end: start + Double(i + 1) * step, quality: .exact)
            }
            return LyricLine(index: index, start: start, end: start + 1.6, text: text, words: words)
        }
        return LyricsDocument(trackID: "bench", provider: .local, language: "tr", isInstrumental: false, lines: lines, quality: .exact)
    }
}
#endif
