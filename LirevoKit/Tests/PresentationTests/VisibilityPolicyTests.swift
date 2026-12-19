// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
@testable import Presentation

/// M6-T5 kabul ölçütü: docs/app_flow.md §6'daki tüm geçişler için tablo testi.
struct VisibilityPolicyTests {
    static func playing(_ change: (inout VisibilityPolicy) -> Void = { _ in }) -> VisibilityPolicy {
        var p = VisibilityPolicy()
        p.isPlaying = true
        p.isIdle = false
        change(&p)
        return p
    }

    /// Durum geçişleri: (açıklama, girdiler, beklenen durum).
    static let transitions: [(String, VisibilityPolicy, VisibilityState)] = [
        ("başlangıç", VisibilityPolicy(), .idle),
        ("çalma başladı", playing(), .desktopVisible),
        ("duraklatıldı, 30 sn dolmadı", playing { $0.isPlaying = false }, .desktopVisible),
        ("duraklatıldı + 30 sn", playing { $0.isPlaying = false; $0.isIdle = true }, .idle),
        ("mod: yalnız Sahne Modu", playing { $0.mode = .stageOnly }, .desktopHidden),
        ("mod: yalnız kilitliyken, kilit açık", playing { $0.mode = .lockedOnly }, .desktopHidden),
        ("gizleme kuralı", playing { $0.autoHidden = true }, .desktopHidden),
        ("panik gizle", playing { $0.panicHidden = true }, .desktopHidden),
        ("Sahne Modu", playing { $0.stageActive = true }, .stage),
        ("Sahne Modu, mod yalnız Sahne", playing { $0.stageActive = true; $0.mode = .stageOnly }, .stage),
        ("Sahne Modu, gizleme kuralı", playing { $0.stageActive = true; $0.autoHidden = true }, .stage),
        ("Sahne Modu, panik", playing { $0.stageActive = true; $0.panicHidden = true }, .desktopHidden),
        ("kilitli katman var, panik", playing { $0.isLocked = true; $0.lockScreenAvailable = true; $0.panicHidden = true }, .desktopHidden),
        ("boşta, panik", { var p = VisibilityPolicy(); p.panicHidden = true; p.rimWhenIdle = true; return p }(), .desktopHidden),
        ("kilitli, katman yok", playing { $0.isLocked = true }, .lockFallback),
        ("kilitli, katman var", playing { $0.isLocked = true; $0.lockScreenAvailable = true }, .lockVisible),
        ("kilitli, yalnız kilitliyken modu", playing { $0.isLocked = true; $0.lockScreenAvailable = true; $0.mode = .lockedOnly }, .lockVisible),
        ("kilitli, yalnız Sahne Modu", playing { $0.isLocked = true; $0.lockScreenAvailable = true; $0.mode = .stageOnly }, .lockFallback),
        ("kilitli, sahne açık, katman var", playing { $0.isLocked = true; $0.lockScreenAvailable = true; $0.stageActive = true }, .lockVisible),
        ("kilitli, sahne açık, katman yok", playing { $0.isLocked = true; $0.stageActive = true }, .lockFallback),
        ("kilit açıldı", playing { $0.isLocked = false }, .desktopVisible),
        ("ekran uyudu", playing { $0.screensAsleep = true }, .sleeping),
        ("uyurken kilitli", playing { $0.screensAsleep = true; $0.isLocked = true }, .sleeping),
        ("boştayken uyudu", { var p = VisibilityPolicy(); p.screensAsleep = true; return p }(), .sleeping),
        ("boşta, kilitli", { var p = VisibilityPolicy(); p.isLocked = true; return p }(), .idle),
        ("önizle, boşta", { var p = VisibilityPolicy(); p.previewing = true; return p }(), .desktopVisible),
        ("önizle, yalnız Sahne modu", playing { $0.previewing = true; $0.mode = .stageOnly }, .desktopVisible),
        ("önizle, kilitli", playing { $0.previewing = true; $0.isLocked = true }, .lockFallback),
    ]

    @Test(arguments: transitions.indices)
    func stateTransitions(_ i: Int) {
        let (name, policy, expected) = Self.transitions[i]
        #expect(policy.state == expected, "\(name)")
    }

    @Test func previewFlagsOutput() {
        var p = VisibilityPolicy()
        p.previewing = true
        #expect(p.output.preview && p.output.rim)
        #expect(!Self.playing().output.preview)
    }

    @Test func everyStateIsReachable() {
        #expect(Set(Self.transitions.map(\.2)) == Set(VisibilityState.allCases))
    }

    /// Hedef tablosu (app_flow §6): ışık, sözler, kart, ekranı uyanık tut, ses.
    @Test func outputTable() {
        func out(_ p: VisibilityPolicy) -> [Bool] { let o = p.output; return [o.rim, o.lyrics, o.card, o.keepAwake, o.audioTap] }
        #expect(out(VisibilityPolicy()) == [false, false, false, false, false])                        // Idle
        #expect(out({ var p = VisibilityPolicy(); p.rimWhenIdle = true; return p }()) == [true, false, false, false, false])
        #expect(out(Self.playing()) == [true, true, false, true, true])                                 // DesktopVisible
        #expect(out(Self.playing { $0.card = .always }) == [true, true, true, true, true])
        #expect(out(Self.playing { $0.mode = .stageOnly }) == [false, false, false, false, false])      // DesktopHidden
        #expect(out(Self.playing { $0.mode = .stageOnly; $0.rimWhenHidden = true }) == [true, false, false, true, true])
        #expect(out(Self.playing { $0.panicHidden = true; $0.rimWhenHidden = true }) == [false, false, false, false, false])
        #expect(out(Self.playing { $0.panicHidden = true; $0.stageActive = true }) == [false, false, false, false, false])
        #expect(out(Self.playing { $0.stageActive = true }) == [true, true, true, true, true])          // Stage
        #expect(out(Self.playing { $0.stageActive = true; $0.card = .never }) == [true, true, false, true, true])
        #expect(out(Self.playing { $0.isLocked = true; $0.lockScreenAvailable = true }) == [true, true, false, true, true])  // kart yok
        #expect(out(Self.playing { $0.isLocked = true }) == [false, false, false, false, false])        // LockFallback
        #expect(out(Self.playing { $0.screensAsleep = true }) == [false, false, false, false, false])   // Sleeping
    }
}
