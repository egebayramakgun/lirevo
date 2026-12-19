// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Carbon.HIToolbox
import Core
import Platform
import Presentation
import SceneEngine
import SwiftUI

/// Ayarlar penceresi (M7-T3, docs/ui_ux_brief.md §6): 720×520, kenar çubuğu + form, canlı uygulama.
/// Sahneler, Sözler, Işık, Kart, Ekranlar, Kısayollar, Gelişmiş ve Önizle.
struct SettingsView: View {
    static let windowID = "settings"

    enum Pane: String, CaseIterable, Identifiable {
        case scenes, lyrics, light, card, displays, shortcuts, advanced
        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .scenes: "Scenes"
            case .lyrics: "Lyrics"
            case .light: "Light"
            case .card: "Card"
            case .displays: "Displays"
            case .shortcuts: "Shortcuts"
            case .advanced: "Advanced"
            }
        }

        var symbol: String {
            switch self {
            case .scenes: "square.grid.2x2"
            case .lyrics: "text.quote"
            case .light: "light.panel"
            case .card: "rectangle.bottomhalf.filled"
            case .displays: "display.2"
            case .shortcuts: "command"
            case .advanced: "gearshape.2"
            }
        }
    }

    let model: SettingsModel
    @State private var pane: Pane? = .scenes

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { pane in
                Label(pane.title, systemImage: pane.symbol).tag(pane)
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            Group {
                switch pane ?? .scenes {
                case .scenes: ScenesPane(model: model)
                case .lyrics: LyricsPane(model: model)
                case .light: LightPane(model: model)
                case .card: CardPane(model: model)
                case .displays: DisplaysPane(model: model)
                case .shortcuts:
                    if let shortcuts = model.shortcuts { ShortcutsPane(manager: shortcuts) }
                case .advanced: AdvancedPane(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 720, height: 520)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // Önizle (docs/ui_ux_brief.md §6): sahneyi 5 sn masaüstünde gösterir (görünürlük modu ne olursa olsun).
                Button { model.preview() } label: { Label("Preview", systemImage: "eye") }
                    .help(Text("Show the scene on the desktop for 5 seconds"))
                    .accessibilityIdentifier("settings.preview")
            }
        }
        .task { await model.reload() }
        .alert(Text("Something went wrong"), isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })) {
            Button("OK", role: .cancel) { model.lastError = nil }
        } message: {
            Text(verbatim: model.lastError ?? "")
        }
    }
}

/// Etkin sahnenin adı ve hazırsa "değişiklik kopya oluşturur" notu (formların üstünde).
struct ActiveSceneHeader: View {
    let model: SettingsModel

    var body: some View {
        Section {
            LabeledContent {
                Text(verbatim: model.scene.localizedName).foregroundStyle(.secondary)
            } label: {
                Text("Active scene")
            }
            if model.scene.builtin {
                Text("Built-in scenes can't be changed. Your first change makes an edited copy.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Sahneler

struct ScenesPane: View {
    let model: SettingsModel
    @State private var renaming: LirevoScene?
    @State private var newName = ""
    @State private var deleting: LirevoScene?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 14)], spacing: 14) {
                    ForEach(model.scenes) { scene in
                        // Düğme: klavyeyle gezilebilsin (docs/ui_ux_brief.md §10; önceden dokunma hareketiydi).
                        Button { model.activate(scene) } label: {
                        VStack(spacing: 6) {
                            ScenePreview(scene: scene, palette: nil)
                                .frame(width: 120, height: 80)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(scene.id == model.scene.id ? Color.accentColor : .primary.opacity(0.12),
                                                      lineWidth: scene.id == model.scene.id ? 2 : 0.5)
                                }
                            HStack(spacing: 4) {
                                if scene.builtin { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary) }
                                Text(verbatim: scene.localizedName).font(.callout).lineLimit(1)
                            }
                        }
                        .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu { menu(for: scene) }
                        .accessibilityLabel(Text(verbatim: scene.localizedName))
                        .accessibilityValue(scene.id == model.scene.id ? Text("Active scene") : Text(verbatim: ""))
                        .accessibilityHint(scene.builtin ? Text("Built-in scenes can't be changed. Your first change makes an edited copy.") : Text(verbatim: ""))
                        .accessibilityIdentifier("settings.scene.\(scene.id)")
                    }
                }
                .padding(20)
            }
            HStack {
                Button("New") { Task { await model.newScene() } }
                Button("Duplicate") { Task { await model.duplicate(model.scene) } }
                Button("Rename…") { newName = model.scene.name; renaming = model.scene }.disabled(model.scene.builtin)
                Button("Delete…") { deleting = model.scene }.disabled(model.scene.builtin)
                Spacer()
                Button("Import…", action: importScene)
                Button("Export…") { export(model.scene) }
            }
            .padding([.horizontal, .bottom], 20)
        }
        .sheet(item: $renaming) { scene in
            VStack(alignment: .leading, spacing: 12) {
                Text("Rename scene").font(.headline)
                TextField(text: $newName) { Text("Name") }.frame(width: 260)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { renaming = nil }
                    Button("Rename") { Task { await model.rename(scene, to: newName); renaming = nil } }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
        }
        .confirmationDialog(Text("Delete this scene?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) {
                if let scene = deleting { Task { await model.delete(scene) } }
                deleting = nil
            }
        } message: {
            Text("This can't be undone.")
        }
    }

    @ViewBuilder private func menu(for scene: LirevoScene) -> some View {
        Button("Duplicate") { Task { await model.duplicate(scene) } }
        if !scene.builtin {
            Button("Rename…") { newName = scene.name; renaming = scene }
            Button("Delete…") { deleting = scene }
        }
        Button("Export…") { export(scene) }
    }

    private func importScene() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [SettingsModel.sceneType]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.importScene(from: url) }
    }

    private func export(_ scene: LirevoScene) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [SettingsModel.sceneType]
        panel.nameFieldStringValue = "\(scene.localizedName).\(LirevoScene.fileExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.export(scene, to: url) }
    }
}

// MARK: - Sözler

struct LyricsPane: View {
    let model: SettingsModel

    var body: some View {
        Form {
            ActiveSceneHeader(model: model)
            Section {
                Toggle(isOn: bind(\.lyrics.enabled)) { Text("Show lyrics") }
                LabeledContent {
                    StylePicker(selection: model.scene.lyrics.style) { style in model.edit { $0.lyrics.style = style } }
                        .frame(width: 330)
                } label: {
                    Text("Style")
                }
                .disabled(!model.scene.lyrics.enabled)
            }
            Section {
                Picker(selection: Binding(get: { model.scene.lyrics.font }, set: { v in model.edit { $0.lyrics.font = v } })) {
                    Text(verbatim: "SF Pro Display").tag(LirevoScene.Lyrics.Font.sfProDisplay)
                    Text(verbatim: "SF Pro Rounded").tag(LirevoScene.Lyrics.Font.sfProRounded)
                    Text(verbatim: "New York").tag(LirevoScene.Lyrics.Font.newYork)
                    Text(verbatim: "SF Mono").tag(LirevoScene.Lyrics.Font.sfMono)
                } label: { Text("Font") }
                Picker(selection: Binding(get: { model.scene.lyrics.weight }, set: { v in model.edit { $0.lyrics.weight = v } })) {
                    Text("Regular").tag(LirevoScene.Lyrics.Weight.regular)
                    Text("Medium").tag(LirevoScene.Lyrics.Weight.medium)
                    Text("Semibold").tag(LirevoScene.Lyrics.Weight.semibold)
                    Text("Bold").tag(LirevoScene.Lyrics.Weight.bold)
                    Text("Heavy").tag(LirevoScene.Lyrics.Weight.heavy)
                } label: { Text("Weight") }
                Picker(selection: Binding(get: { model.scene.lyrics.size }, set: { v in model.edit { $0.lyrics.size = v } })) {
                    ForEach(LirevoScene.Lyrics.Size.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag($0) }
                } label: { Text("Size") }
                .pickerStyle(.segmented)
                Picker(selection: Binding(get: { model.scene.lyrics.position }, set: { v in model.edit { $0.lyrics.position = v } })) {
                    Text("Center").tag(LirevoScene.Lyrics.Position.center)
                    Text("Bottom").tag(LirevoScene.Lyrics.Position.bottom)
                    Text("Bottom left").tag(LirevoScene.Lyrics.Position.bottomLeft)
                    Text("Bottom right").tag(LirevoScene.Lyrics.Position.bottomRight)
                } label: { Text("Position on desktop") }
            } header: {
                Text("Text")
            } footer: {
                Text("Stage Mode scales the size up to fit the screen.").font(.caption).foregroundStyle(.secondary)
            }
            .disabled(!model.scene.lyrics.enabled)
            ColorsSection(model: model, roles: [("lyric", Text("Lyrics")), ("highlight", Text("Highlight")), ("secondary", Text("Secondary"))])
            Section {
                Toggle(isOn: bind(\.lyrics.icons.enabled)) { Text("Word icons") }
                Toggle(isOn: bind(\.lyrics.icons.preferEmoji)) { Text("Prefer emoji") }
                    .disabled(!model.scene.lyrics.icons.enabled)
            } footer: {
                Text("Icons appear in the Visual and Fisheye Visual styles.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func bind(_ keyPath: WritableKeyPath<LirevoScene, Bool>) -> Binding<Bool> {
        Binding(get: { model.scene[keyPath: keyPath] }, set: { value in model.edit { $0[keyPath: keyPath] = value } })
    }
}

// MARK: - Işık

struct LightPane: View {
    let model: SettingsModel
    @State private var confirmSoftFlashOff = false
    @State private var confirmLimiterOff = false

    var body: some View {
        Form {
            ActiveSceneHeader(model: model)
            Section {
                Toggle(isOn: bind(\.rim.enabled)) { Text("Show edge light") }
                Picker(selection: Binding(get: { model.scene.rim.animation }, set: { mode in model.edit { $0.rim.animation = mode } })) {
                    Text("Music sync").tag(RimAnimationMode.musicSync)
                    Text("Lyric reactive").tag(RimAnimationMode.lyricReactive)
                    Text("Static").tag(RimAnimationMode.idle)
                    Text("Breathe").tag(RimAnimationMode.breathe)
                } label: { Text("Animation") }
            }
            Section {
                slider(Text("Thickness"), \.rim.thickness, 1...120, unit: " pt")
                slider(Text("Glow"), \.rim.glow, 0...100)
                slider(Text("Intensity"), \.rim.intensity, 0...100)
                Picker(selection: Binding(get: { model.scene.rim.gradient.stops }, set: { n in model.edit { $0.rim.gradient.stops = n } })) {
                    Text("1 color").tag(1)
                    Text("2 colors").tag(2)
                } label: { Text("Gradient") }
                .pickerStyle(.segmented)
                if model.scene.rim.gradient.stops == 2 {
                    slider(Text("Primary share"), \.rim.gradient.ratio, 0...1, percent: true)
                }
            }
            ColorsSection(model: model, roles: [("rimPrimary", Text("Light primary")), ("rimSecondary", Text("Light secondary"))])
            Section {
                Toggle(isOn: Binding(get: { model.scene.rim.softFlash }, set: { on in
                    if on { model.edit { $0.rim.softFlash = true } } else { confirmSoftFlashOff = true }
                })) { Text("Soft flash protection") }
                Toggle(isOn: Binding(get: { model.scene.rim.flashLimit }, set: { on in
                    if on { model.edit { $0.rim.flashLimit = true } } else { confirmLimiterOff = true }
                })) { Text("Flash limiter (at most 3 flashes per second)") }
            } header: {
                Text("Safety")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(Text("Turn off soft flash protection?"), isPresented: $confirmSoftFlashOff) {
            Button("Turn off", role: .destructive) { model.edit { $0.rim.softFlash = false } }
        } message: {
            Text("Beat pulses will be sharper and brighter.")
        }
        .confirmationDialog(Text("Turn off the flash limiter?"), isPresented: $confirmLimiterOff) {
            Button("Turn off", role: .destructive) { model.edit { $0.rim.flashLimit = false } }
        } message: {
            Text("The light may flash more than 3 times per second. This can be unsafe for people with photosensitive epilepsy.")
        }
    }

    private func bind(_ keyPath: WritableKeyPath<LirevoScene, Bool>) -> Binding<Bool> {
        Binding(get: { model.scene[keyPath: keyPath] }, set: { value in model.edit { $0[keyPath: keyPath] = value } })
    }

    private func slider(_ title: Text, _ keyPath: WritableKeyPath<LirevoScene, Double>, _ range: ClosedRange<Double>,
                        unit: String = "", percent: Bool = false) -> some View {
        LabeledContent {
            HStack {
                Slider(value: Binding(get: { model.scene[keyPath: keyPath] },
                                      set: { value in model.edit { $0[keyPath: keyPath] = (value * (percent ? 100 : 1)).rounded() / (percent ? 100 : 1) } }),
                       in: range)
                    .frame(width: 220)
                Text(verbatim: percent ? "\(Int((model.scene[keyPath: keyPath] * 100).rounded()))%" : "\(Int(model.scene[keyPath: keyPath]))\(unit)")
                    .monospacedDigit()
                    .frame(width: 52, alignment: .trailing)
            }
        } label: { title }
    }
}

// MARK: - Kart

struct CardPane: View {
    let model: SettingsModel

    var body: some View {
        Form {
            ActiveSceneHeader(model: model)
            Section {
                Picker(selection: Binding(get: { model.scene.card.show }, set: { v in model.edit { $0.card.show = v } })) {
                    Text("Never").tag(LirevoScene.Card.Show.never)
                    Text("When locked and in Stage Mode").tag(LirevoScene.Card.Show.lockedAndStage)
                    Text("Always").tag(LirevoScene.Card.Show.always)
                } label: { Text("Show") }
                Picker(selection: Binding(get: { model.scene.card.position }, set: { v in model.edit { $0.card.position = v } })) {
                    Text("Bottom center").tag(LirevoScene.Card.Position.bottomCenter)
                    Text("Bottom left").tag(LirevoScene.Card.Position.bottomLeft)
                    Text("Bottom right").tag(LirevoScene.Card.Position.bottomRight)
                } label: { Text("Position") }
                Picker(selection: Binding(get: { model.scene.card.size }, set: { v in model.edit { $0.card.size = v } })) {
                    Text("Compact").tag(LirevoScene.Card.Size.compact)
                    Text("Wide").tag(LirevoScene.Card.Size.wide)
                } label: { Text("Size") }
                .pickerStyle(.segmented)
                Toggle(isOn: Binding(get: { model.scene.card.controls }, set: { v in model.edit { $0.card.controls = v } })) {
                    Text("Show controls")
                }
            } footer: {
                Text("Controls are clickable on the desktop. In Stage Mode they're for display only.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Gelişmiş

struct AdvancedPane: View {
    let model: SettingsModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker(selection: $model.visibilityMode) {
                    Text("Always").tag(VisibilityMode.always)
                    Text("Only in Stage Mode").tag(VisibilityMode.stageOnly)
                    // Yalnız deneysel kilit ekranı katmanı açıkken (ui_ux_brief §6.7) ya da zaten seçiliyse.
                    if model.lockScreen?.state == .enabled || model.visibilityMode == .lockedOnly {
                        Text("Lock screen and Stage Mode").tag(VisibilityMode.lockedOnly)
                    }
                } label: { Text("Show on desktop") }
                Toggle(isOn: $model.keepAwake) { Text("Keep the display awake while music plays") }
                Picker(selection: $model.stageIdleMinutes) {
                    Text("Off").tag(0)
                    ForEach([1, 2, 5, 10, 15, 20, 30], id: \.self) { m in Text("After \(m) min").tag(m) }
                } label: { Text("Stage Mode when idle") }
            } header: { Text("Visibility") }

            Section {
                Picker(selection: $model.smoothPerformance) {
                    Text("Efficient (30 fps)").tag(false)
                    Text("Smooth (60 fps)").tag(true)
                } label: { Text("Frame rate when plugged in") }
                .disabled(model.onBattery)
                Text(model.onBattery ? "On battery, \(AppInfo.current.name) always uses 30 fps."
                     : "Efficient uses about a quarter less CPU; the difference is hard to see.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: { Text("Performance") }

            Section {
                Toggle(isOn: Binding(get: { model.autoHide(AutoHideRules.fullscreenKey) }, set: { model.setAutoHide(AutoHideRules.fullscreenKey, $0) })) {
                    Text("Full-screen apps")
                }
                Toggle(isOn: Binding(get: { model.autoHide(AutoHideRules.videoCallKey) }, set: { model.setAutoHide(AutoHideRules.videoCallKey, $0) })) {
                    Text("Video calls (Zoom, Teams, FaceTime, Webex)")
                }
                Toggle(isOn: Binding(get: { model.autoHide(AutoHideRules.presentationKey) }, set: { model.setAutoHide(AutoHideRules.presentationKey, $0) })) {
                    Text("Presentations (Keynote, PowerPoint)")
                }
                ForEach(model.customAutoHideApps, id: \.self) { id in
                    HStack {
                        Text(verbatim: Self.appName(id))
                        Spacer()
                        Button { model.removeCustomAutoHide(id) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(Text("Remove"))
                    }
                }
                Menu {
                    ForEach(Self.runningApps(), id: \.0) { id, name in
                        Button { model.addCustomAutoHide(id) } label: { Text(verbatim: name) }
                    }
                } label: { Text("Add app…") }
                .fixedSize()
            } header: { Text("Hide automatically") }

            Section {
                Picker(selection: $model.appLanguage) {
                    Text("Same as system").tag(SettingsModel.AppLanguage.system)
                    Text(verbatim: "English").tag(SettingsModel.AppLanguage.en)
                    Text(verbatim: "Türkçe").tag(SettingsModel.AppLanguage.tr)
                } label: { Text("Language") }
                if model.languageChanged {
                    HStack {
                        Text("The new language applies after a restart.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Restart now") { model.onRestart() }
                    }
                }
            } header: { Text("Language") }

            Section {
                Toggle(isOn: $model.launchAtLogin) { Text("Open at login") }
                    .disabled(model.loginItemStatus == .unavailable)
                switch model.loginItemStatus {
                case .requiresApproval:
                    HStack {
                        Text("Allow it in System Settings > Login Items.").font(.caption).foregroundStyle(.orange)
                        Spacer()
                        Button("Open Settings") { model.openLoginItemsSettings() }
                    }
                case .enabled, .disabled, .unavailable:
                    EmptyView()
                }
                if let error = model.loginItemError {
                    Text(verbatim: error).font(.caption).foregroundStyle(.orange)
                }
            } header: { Text("Startup") }

            if let lockScreen = model.lockScreen {
                LockScreenSection(activation: lockScreen, openStage: model.onOpenStage, disable: { model.disableLockScreen() })
            }

            Section {
                Button("Show the welcome guide again") { model.onShowOnboarding() }
                Button("Open System Status") {
                    NSApplication.shared.activate()
                    openWindow(id: SystemStatusView.windowID)
                }
            } header: { Text("Diagnostics") }
        }
        .formStyle(.grouped)
    }

    static func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// Normal (Dock'ta görünen) çalışan uygulamalar, adına göre.
    static func runningApps() -> [(String, String)] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { app in app.bundleIdentifier.map { ($0, app.localizedName ?? $0) } }
            .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }
}

// MARK: - Renkler

/// "Albümden otomatik" anahtarı ve rol renk kuyuları (Sözler: söz, vurgu, ikincil; Işık: iki ışık rengi). Albüm
/// modunda doygunluk kaydırıcısı. Anahtar beş rolün hepsi için ortaktır (docs/ui_ux_brief.md §6.2).
struct ColorsSection: View {
    let model: SettingsModel
    let roles: [(String, Text)]

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { model.scene.color.mode == .album },
                                 set: { album in model.edit { $0.color.mode = album ? .album : .manual } })) {
                Text("Colors from album art")
            }
            if model.scene.color.mode == .album {
                LabeledContent {
                    HStack {
                        Slider(value: Binding(get: { model.scene.color.saturationBoost },
                                              set: { v in model.edit { $0.color.saturationBoost = (v * 100).rounded() / 100 } }),
                               in: -0.5...0.5)
                            .frame(width: 220)
                        Text(verbatim: Self.percent(model.scene.color.saturationBoost)).monospacedDigit().frame(width: 52, alignment: .trailing)
                    }
                } label: { Text("Saturation") }
            } else {
                ForEach(roles, id: \.0) { key, title in
                    ColorPicker(selection: Binding(get: { Self.color(Self.hex(model.scene.color.manual, key)) },
                                                   set: { c in model.edit { Self.setHex(&$0.color.manual, key, Self.hex(c)) } }),
                                supportsOpacity: false) { title }
                }
            }
        } header: {
            Text("Colors")
        }
    }

    /// "+15%", "−20%"; sıfır işaretsiz "0%" (M7-T3 elle test bulgusu: "+0%"/"-0%" görünüyordu).
    static func percent(_ value: Double) -> String {
        let n = Int((value * 100).rounded())
        return n == 0 ? "0%" : String(format: "%+d%%", n)
    }

    static func hex(_ m: LirevoScene.Color.Manual, _ key: String) -> String {
        switch key {
        case "lyric": m.lyric
        case "highlight": m.highlight
        case "secondary": m.secondary
        case "rimPrimary": m.rimPrimary
        default: m.rimSecondary
        }
    }

    static func setHex(_ m: inout LirevoScene.Color.Manual, _ key: String, _ value: String) {
        switch key {
        case "lyric": m.lyric = value
        case "highlight": m.highlight = value
        case "secondary": m.secondary = value
        case "rimPrimary": m.rimPrimary = value
        default: m.rimSecondary = value
        }
    }

    static func color(_ hex: String) -> Color {
        let v = Int(hex.dropFirst(), radix: 16) ?? 0xFFFFFF
        return Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    static func hex(_ color: Color) -> String {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
        func byte(_ c: CGFloat) -> Int { Int((min(max(c, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(ns.redComponent), byte(ns.greenComponent), byte(ns.blueComponent))
    }
}

// MARK: - Ekranlar

/// Ekran başına ışık ve sözlerin gösterileceği ekran (docs/ui_ux_brief.md §6.5). Uygulama ayarıdır, sahneye bağlı değil.
struct DisplaysPane: View {
    let model: SettingsModel
    @State private var screens = DisplaySettings.connected()

    var body: some View {
        Form {
            // Sözler tek ekranda gösterilir: birden çok ekran varken seçici, tek ekranda gerek yok (sözleri kapatmak
            // Sözler bölümünde). Önceden ekran başına kapatılamayan bir anahtardı (M7-T3 elle test bulgusu).
            if screens.count > 1 {
                Section {
                    Picker(selection: Binding(get: { model.lyricsScreen(defaultMain: screens.first { $0.isMain }?.uuid) ?? "" },
                                              set: { model.setLyricsScreen($0) })) {
                        ForEach(screens, id: \.uuid) { screen in Text(verbatim: screen.name).tag(screen.uuid) }
                    } label: { Text("Show lyrics on") }
                } footer: {
                    Text("Lyrics appear on one display. If that display is disconnected, they move to the main display.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(screens, id: \.uuid) { screen in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: screen.isMain ? "laptopcomputer" : "display").foregroundStyle(.secondary)
                            Text(verbatim: screen.name).font(.headline)
                            if screen.isMain { Text("Main display").font(.caption).foregroundStyle(.secondary) }
                        }
                        Toggle(isOn: Binding(get: { model.displayRimEnabled(screen.uuid) }, set: { model.setDisplayRim(screen.uuid, $0) })) {
                            Text("Edge light")
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("Edge light")
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = DisplaySettings.connected()
        }
    }
}

// MARK: - Kısayollar

/// Genel kısayollar (M7-T5, docs/ui_ux_brief.md §6.6): her eylem için kaydedici; çakışma uyarısı; varsayılanlar.
struct ShortcutsPane: View {
    let manager: ShortcutManager

    var body: some View {
        Form {
            Section {
                ForEach(ShortcutAction.allCases) { action in
                    LabeledContent {
                        HStack(spacing: 6) {
                            if manager.conflicts.contains(action) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                    .help(Text("This shortcut is used by another app or another action. Pick a different one."))
                                    .accessibilityLabel(Text("Conflict"))
                            }
                            ShortcutRecorder(shortcut: manager.shortcuts[action] ?? nil,
                                             onRecording: { $0 ? manager.suspend() : manager.resume() }) { manager.set(action, $0) }
                                .accessibilityLabel(Self.title(action))
                        }
                    } label: { Self.title(action) }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if !manager.conflicts.isEmpty {
                        Text("Shortcuts marked with a warning don't work: another app or action already uses them.")
                            .foregroundStyle(.orange)
                    }
                    Text("Click a shortcut, then press the new keys (with ⌃, ⌥ or ⌘). Esc cancels, Delete clears it.")
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
            }
            Section {
                Button("Restore defaults") { manager.restoreDefaults() }
            }
        }
        .formStyle(.grouped)
    }

    static func title(_ action: ShortcutAction) -> Text {
        switch action {
        case .stageMode: Text("Stage Mode")
        case .panicHide: Text("Hide everything")
        case .nextStyle: Text("Next lyrics style")
        case .toggleRim: Text("Turn the light on or off")
        case .syncBack: Text("Lyrics sync −100 ms")
        case .syncForward: Text("Lyrics sync +100 ms")
        case .nextScene: Text("Next scene")
        }
    }
}

/// Kısayol kaydedici: tıklayınca sonraki tuş birleşimini dinler (yerel olay izleyicisi). Esc vazgeçer, Sil kaldırır.
struct ShortcutRecorder: View {
    let shortcut: Hotkeys.Shortcut?
    var onRecording: (Bool) -> Void = { _ in }
    let onChange: (Hotkeys.Shortcut?) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            Group {
                if recording {
                    Text("Type shortcut…")
                } else if let shortcut {
                    Text(verbatim: shortcut.displayString)
                } else {
                    Text("None")
                }
            }
            .frame(minWidth: 110)
        }
        .accessibilityValue(recording ? Text("Type shortcut…") : shortcut.map { Text(verbatim: $0.displayString) } ?? Text("None"))
        .accessibilityHint(Text("Click a shortcut, then press the new keys (with ⌃, ⌥ or ⌘). Esc cancels, Delete clears it."))
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        onRecording(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch Int(event.keyCode) {
            case kVK_Escape:
                stop()
            case kVK_Delete, kVK_ForwardDelete:
                stop()
                onChange(nil)
            default:
                guard let new = Hotkeys.Shortcut(event: event) else { return nil }
                stop()
                onChange(new)
            }
            return nil
        }
    }

    private func stop() {
        if recording { onRecording(false) }
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
