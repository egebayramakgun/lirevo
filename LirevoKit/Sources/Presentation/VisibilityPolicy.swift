// SPDX-License-Identifier: GPL-3.0-or-later

/// Görünürlük modu (`visibility.mode`, docs/app_flow.md §6).
public enum VisibilityMode: String, Sendable, CaseIterable {
    /// Masaüstü katmanı açık (varsayılan).
    case always
    /// Masaüstü gizli, yalnız Sahne Modu.
    case stageOnly
    /// Masaüstü gizli; kilit ekranında gösterim (yalnız deneysel kilit ekranı katmanı açıkken).
    case lockedOnly
}

/// Kartın ne zaman görüneceği (sahnedeki `card.show`).
public enum CardVisibility: String, Sendable {
    case never, lockedAndStage, always
}

/// Görünürlük durum makinesinin durumları (docs/app_flow.md §6).
public enum VisibilityState: String, Sendable, CaseIterable {
    case idle, desktopVisible, desktopHidden, stage, lockVisible, lockFallback, sleeping
}

/// Hedef başına sonuç (docs/app_flow.md §6 tablosu).
public struct VisibilityOutput: Sendable, Equatable {
    public var rim: Bool
    public var lyrics: Bool
    public var card: Bool
    public var keepAwake: Bool
    public var audioTap: Bool
    /// Önizle sürüyor: hedefler çalmasa da gösterilir.
    public var preview: Bool

    public init(rim: Bool, lyrics: Bool, card: Bool, keepAwake: Bool, audioTap: Bool, preview: Bool = false) {
        self.rim = rim
        self.lyrics = lyrics
        self.card = card
        self.keepAwake = keepAwake
        self.audioTap = audioTap
        self.preview = preview
    }

    public static let none = VisibilityOutput(rim: false, lyrics: false, card: false, keepAwake: false, audioTap: false)
}

/// Görünürlük kuralı (M6-T5, docs/app_flow.md §6). Saf: aynı girdiler aynı sonucu verir; zaman (duraklatmadan 30 sn
/// sonra `Idle`) sürücünün işidir ve `isIdle` ile gelir.
public struct VisibilityPolicy: Sendable, Equatable {
    /// Müzik çalıyor.
    public var isPlaying = false
    /// Çalmıyor ve duraklatmadan beri 30 sn geçti (ya da parça yok).
    public var isIdle = true
    public var isLocked = false
    public var screensAsleep = false
    public var mode = VisibilityMode.always
    /// Ön plan uygulama kuralı (tam ekran, görüntülü görüşme, sunum; M6-T6) masaüstünü gizliyor.
    public var autoHidden = false
    /// Panik gizle (M6-T6): masaüstündeki her şey, ışık dahil.
    public var panicHidden = false
    /// Sahne Modu açık (M6-T7).
    public var stageActive = false
    /// Deneysel kilit ekranı katmanı destekli ve açık (M9).
    public var lockScreenAvailable = false
    /// Masaüstü gizliyken de yalnız ışık (app_flow §6 "DesktopHidden: Işık ayara göre").
    public var rimWhenHidden = false
    /// "Sabit idle" ayarı: boştayken sabit ışık.
    public var rimWhenIdle = false
    public var card = CardVisibility.lockedAndStage
    /// Ayarlardaki Önizle (M7-T3): 5 sn masaüstünde göster (mod, boşta ve gizleme kuralları ne olursa olsun).
    public var previewing = false

    public init() {}

    /// Kilit ekranında gösterilir mi: katman açık ve mod "Yalnız Sahne Modu" değil ("Her zaman" ve "Kilit ekranı ve
    /// Sahne Modu").
    public var showsOnLockScreen: Bool { lockScreenAvailable && mode != .stageOnly }

    public var state: VisibilityState {
        if screensAsleep { return .sleeping }
        // Panik gizle: tekrar basılana kadar her şey gizli, Sahne Modu ve kilit ekranı dahil (app_flow §6).
        if panicHidden { return .desktopHidden }
        if previewing, !isLocked, !stageActive { return .desktopVisible }
        if isIdle, !isPlaying { return .idle }
        // Kilitliyken: katman açık ve mod "Yalnız Sahne Modu" değilse kilit ekranında; değilse gizli. Sahne kilit ekranına
        // taşınmaz (kilitlenince kapanır; kullanıcı kararı 2026-12-19).
        if isLocked { return showsOnLockScreen ? .lockVisible : .lockFallback }
        if stageActive { return .stage }
        if mode == .always, !autoHidden, !panicHidden { return .desktopVisible }
        return .desktopHidden
    }

    public var output: VisibilityOutput {
        switch state {
        case .sleeping, .lockFallback:
            return .none
        case .idle:
            return VisibilityOutput(rim: rimWhenIdle, lyrics: false, card: false, keepAwake: false, audioTap: false)
        case .desktopVisible:
            return VisibilityOutput(rim: true, lyrics: true, card: card == .always, keepAwake: true, audioTap: true, preview: previewing)
        case .desktopHidden:
            let rim = rimWhenHidden && !panicHidden
            return VisibilityOutput(rim: rim, lyrics: false, card: false, keepAwake: rim, audioTap: rim)
        case .stage:
            return VisibilityOutput(rim: true, lyrics: true, card: card != .never, keepAwake: true, audioTap: true)
        case .lockVisible:
            // Kart kilit ekranında gösterilmez: parola alanının üstüne geliyor, kilitte kısa bir git-gel yapıyordu ve
            // düğmeleri parola istiyordu (kullanıcı kararı 2026-12-19).
            return VisibilityOutput(rim: true, lyrics: true, card: false, keepAwake: true, audioTap: true)
        }
    }
}
