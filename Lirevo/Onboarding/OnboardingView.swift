// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Lyrics
import NowPlaying
import Presentation
import Rendering
import SceneEngine
import SwiftUI

/// Telifsiz demo söz zaman çizgisi (bu proje için yazıldı; docs/ui_ux_brief.md §5). Kelime zamanları tahmini.
/// İngilizce: demo her dilden kullanıcıya hitap etsin (kullanıcı kararı 2026-12-13; önceden Türkçeydi).
enum DemoLyrics {
    static let lines = [
        "Light rises slowly",
        "A pulse along the edge of the screen",
        "Every word lights up in turn",
        "Wherever the song goes, follow",
        "Colors stay even in the quiet",
        "Start again and shine again",
    ]
    static let lineDuration = 3.2
    static var duration: Double { Double(lines.count) * lineDuration + 1 }

    static let timeline: LyricsTimeline = {
        var out: [LyricLine] = []
        for (i, text) in lines.enumerated() {
            let start = 0.6 + Double(i) * lineDuration
            let words = text.split(separator: " ").map(String.init)
            let span = (lineDuration - 0.5) / Double(words.count)
            let timed = words.enumerated().map { j, w in
                LyricWord(text: w, start: start + Double(j) * span, end: start + Double(j + 1) * span, quality: .estimated)
            }
            out.append(LyricLine(index: i, start: start, end: start + lineDuration - 0.4, text: text, words: timed))
        }
        return LyricsTimeline(document: LyricsDocument(trackID: "demo", provider: .local, language: "en", isInstrumental: false,
                                                       lines: out, quality: .estimated))
    }()
}

/// Onboarding penceresi: arkada canlı demo sahne, altta adım paneli.
struct OnboardingView: View {
    let model: OnboardingModel
    @State private var start = Date()

    var body: some View {
        ZStack(alignment: .bottom) {
            DemoScene(scene: model.demoScene, start: start)
            panel
                .padding(16)
        }
        .frame(width: 640, height: 480)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(OnboardingModel.Step.allCases, id: \.self) { step in
                    Circle().fill(step == model.step ? Color.white : Color.white.opacity(0.3)).frame(width: 7, height: 7)
                }
                Spacer()
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Step \(model.step.rawValue + 1) of 4"))
            content
            HStack {
                if model.step != .welcome {
                    Button("Back") { model.back() }
                }
                Spacer()
                switch model.step {
                case .automation, .audio:
                    if model.canSkip {
                        Button("Not now") { model.skip() }
                            .accessibilityIdentifier("onboarding.skip")
                    }
                case .welcome:
                    Button("Continue") { model.next() }.keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("onboarding.next")
                case .scene:
                    Button("Done") { model.next() }.keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("onboarding.done")
                }
                if model.step == .automation || model.step == .audio {
                    Button("Continue") { model.next() }.keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("onboarding.next")
                }
            }
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.regularMaterial))
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .welcome:
            Text("Welcome to \(AppInfo.current.name)").font(.title2.bold())
            Text("Lyrics light up word by word while the edge of your screen moves with the music. This is a demo. Your own songs come next.")
                .foregroundStyle(.secondary)
        case .automation:
            Text("Read what's playing").font(.title3.bold())
            Text("To show the right lyrics, \(AppInfo.current.name) asks Spotify and Music what's playing. It only reads the song and its position.")
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                PlayerPermission(name: "Spotify", state: model.players[.spotify] ?? .idle) { Task { await model.allow(.spotify) } }
                PlayerPermission(name: String(localized: "Music"), state: model.players[.music] ?? .idle) { Task { await model.allow(.music) } }
            }
            if model.players.values.contains(.skipped) {
                Text("Without this, songs can't be read. You can allow it later in System Status.")
                    .font(.caption).foregroundStyle(.orange)
            }
        case .audio:
            Text("Follow the beat").font(.title3.bold())
            Text("\(AppInfo.current.name) only analyzes the rhythm of the sound your Mac plays. No microphone is used and nothing is recorded.")
                .foregroundStyle(.secondary)
            HStack {
                Button(model.audio == .requested ? "Asked" : "Allow system audio") { model.allowAudio() }
                    .disabled(model.audio == .requested)
                    .accessibilityIdentifier("onboarding.audio.allow")
                if model.audio == .requested {
                    Text("If you said no, the light will still pulse gently with the lyrics.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if model.audio == .skipped {
                Text("The light will pulse gently with the lyrics instead of the beat.").font(.caption).foregroundStyle(.orange)
            }
        case .scene:
            Text("Pick a scene").font(.title3.bold())
            HStack(spacing: 10) {
                ForEach(LirevoScene.builtins) { scene in
                    Button { model.selectScene(scene.id) } label: {
                    VStack(spacing: 4) {
                        ScenePreview(scene: scene, palette: nil)
                            .frame(width: 120, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(scene.id == model.sceneID ? Color.accentColor : .white.opacity(0.15),
                                                  lineWidth: scene.id == model.sceneID ? 2 : 0.5)
                            }
                        Text(LocalizedStringKey(scene.name)).font(.caption)
                    }
                    .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { model.hoveredSceneID = $0 ? scene.id : nil }
                    .accessibilityLabel(Text(LocalizedStringKey(scene.name)))
                    .accessibilityAddTraits(scene.id == model.sceneID ? .isSelected : [])
                    .accessibilityIdentifier("onboarding.scene.\(scene.id)")
                }
            }
            Picker(selection: Binding(get: { model.visibility }, set: { model.setVisibility($0) })) {
                Text("Always").tag(VisibilityMode.always)
                Text("Only in Stage Mode").tag(VisibilityMode.stageOnly)
            } label: { Text("Show on desktop") }
            .pickerStyle(.segmented)
            .frame(width: 360)
        }
    }
}

/// Bir oynatıcının izin düğmesi ve durumu.
struct PlayerPermission: View {
    let name: String
    let state: OnboardingModel.PlayerState
    let allow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: allow) {
                HStack {
                    Image(systemName: icon)
                    Text(verbatim: name)
                    Spacer(minLength: 0)
                }
                .frame(width: 160)
            }
            .disabled(state == .granted || state == .asking)
            .accessibilityIdentifier("onboarding.allow.\(name)")
            Group {
                switch state {
                case .granted: Text("Allowed")
                case .denied: Text("Denied. Click to open Settings.")
                case .notRunning: Text("Open \(name), then try again.")
                case .asking: Text("Asking…")
                case .idle, .skipped: Text("Allow")
                }
            }
            .font(.caption)
            .foregroundStyle(state == .granted ? .green : state == .denied || state == .notRunning ? .orange : .secondary)
        }
    }

    private var icon: String {
        switch state {
        case .granted: "checkmark.circle.fill"
        case .denied, .notRunning: "exclamationmark.triangle.fill"
        default: "music.note"
        }
    }
}

/// Arkadaki demo: sahnenin ışığına benzeyen kenar parıltısı ve sahnenin stilinde sentetik sözler.
struct DemoScene: View {
    let scene: LirevoScene
    let start: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.1), Color(white: 0.03)], startPoint: .top, endPoint: .bottom)
            if scene.rim.enabled {
                TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                    let t = context.date.timeIntervalSince(start)
                    // Hareketi Azalt: nabız ve akış yok (docs/ui_ux_brief.md §8).
                    let pulse = scene.rim.animation == .idle || reduceMotion ? 0 : 0.5 + 0.5 * sin(t * (scene.rim.animation == .breathe ? 1 : 4.5))
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(AngularGradient(colors: [.pink, .indigo, .pink], center: .center, angle: .degrees(reduceMotion ? 0 : t * 30)),
                                      lineWidth: max(2, min(scene.rim.thickness / 2.5, 18)))
                        .blur(radius: 4 + scene.rim.glow / 8)
                        .opacity(0.55 + 0.35 * pulse * scene.rim.intensity / 100)
                }
            }
            if scene.lyrics.enabled {
                MetalLyricsView(style: LyricsStyle(setting: scene.lyrics.style.rawValue) ?? .fisheye, timeline: DemoLyrics.timeline,
                                colors: LyricsColors(lyric: SIMD3(0.96, 0.96, 0.97), highlight: SIMD3(1, 0.42, 0.6), secondary: SIMD3(0.55, 0.55, 0.6)),
                                appearance: LyricsAppearance(fontSize: 30, maxWidth: 460, scrimOpacity: 0, reduceMotion: reduceMotion),
                                isPlaying: true, maxFramesPerSecond: 30,
                                position: { Date().timeIntervalSince(start).truncatingRemainder(dividingBy: DemoLyrics.duration) })
                    .frame(height: 300)
                    .offset(y: -70)
            }
        }
        .accessibilityHidden(true)
    }
}
