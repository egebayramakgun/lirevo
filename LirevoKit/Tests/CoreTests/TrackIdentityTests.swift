// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import Core

@Suite struct TrackIdentityTests {
    @Test(arguments: [
        ("Let It Be - Remastered 2009", "Let It Be"),
        ("Dreams - 2004 Remaster", "Dreams"),
        ("Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Get Lucky"),
        ("Get Lucky [feat. Pharrell Williams]", "Get Lucky"),
        ("Creep - Radio Edit", "Creep"),
        ("Purple Rain (Live)", "Purple Rain"),
        ("高嶺の花子さん (Live at NISSAN STADIUM, 2026)", "高嶺の花子さん"),
        ("Heroes - Single Version", "Heroes"),
        ("Yellow (Remastered)", "Yellow"),
        ("Despacito feat. Daddy Yankee", "Despacito"),
        ("Bailando (with Descemer Bueno)", "Bailando"),
        ("Square (2017)", "Square (2017)"),
        ("사계 (Four Seasons)", "사계 (Four Seasons)"),
        ("Nobody", "Nobody"),
        ("Live", "Live"),
        ("Alive", "Alive"),
        ("Olive Tree - Live", "Olive Tree"),
    ])
    func cleansTitleDecorations(raw: String, expected: String) {
        #expect(TrackIdentity.cleanedTitle(raw) == expected)
    }

    @Test(arguments: [
        ("Daft Punk feat. Pharrell Williams", "Daft Punk"),
        ("Luis Fonsi & Daddy Yankee", "Luis Fonsi"),
        ("Eslabon Armado, Peso Pluma", "Eslabon Armado"),
        ("Sezen Aksu", "Sezen Aksu"),
        ("AKMU", "AKMU"),
    ])
    func picksPrimaryArtist(raw: String, expected: String) {
        #expect(TrackIdentity.primaryArtist(raw) == expected)
    }

    @Test func keyFoldsCaseDiacriticsAndPunctuation() {
        #expect(TrackIdentity.key("Öyle Bir Geçer Zaman Ki!") == TrackIdentity.key("oyle bir gecer zaman ki"))
        #expect(TrackIdentity.key("Ｈｙｐｅ　Ｂｏｙ") == "hypeboy")
        #expect(TrackIdentity.key("밤편지") == "밤편지")
        // Türkçe yerel ayarından bağımsız: I → i.
        #expect(TrackIdentity.key("ISLAK") == "islak")
    }

    @Test func trackIDIsStableSHA1() {
        let id = TrackIdentity.trackID(artist: "Adele", title: "Rolling in the Deep")
        #expect(id.count == 40)
        #expect(id == TrackIdentity.trackID(artist: "ADELE", title: "Rolling In The Deep - Remastered"))
        #expect(id != TrackIdentity.trackID(artist: "Adele", title: "Set Fire to the Rain"))
        // Bilinen değer: sha1("adele|rollinginthedeep")
        #expect(id == "b03b89108fe1ac14e249862eb19c8abb1fdcc2f2")
    }

    @Test func hostTimeRoundTrips() {
        let base: UInt64 = 5_000_000
        let later = HostTime.adding(1.25, to: base)
        #expect(abs(HostTime.seconds(from: base, to: later) - 1.25) < 1e-6)
        #expect(abs(HostTime.seconds(from: later, to: base) + 1.25) < 1e-6)
        #expect(HostTime.adding(-1e9, to: base) == 0)
        #expect(HostTime.ticks(-1) == 0)
    }
}
