// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
@testable import Core

/// M5-T2 kabul ölçütü: 100 vakalık normalizasyon tablosu (70 başlık + 30 sanatçı). Gerçek dünyadan biçimler
/// (Spotify/Müzik meta verisi, S3 korpusu) ve kasıtlı olarak **korunması** gereken adlar.
@Suite struct NormalizationTableTests {
    static let titles: [(String, String)] = [
        // Remaster / sürüm kuyrukları
        ("Let It Be - Remastered 2009", "Let It Be"),
        ("Dreams - 2004 Remaster", "Dreams"),
        ("Heroes - 2017 Remaster", "Heroes"),
        ("Bohemian Rhapsody - Remastered 2011", "Bohemian Rhapsody"),
        ("Wish You Were Here (2011 Remaster)", "Wish You Were Here"),
        ("Yellow (Remastered)", "Yellow"),
        ("Hotel California [Remastered]", "Hotel California"),
        ("Creep - Radio Edit", "Creep"),
        ("Blue Monday (Radio Edit)", "Blue Monday"),
        ("Heroes - Single Version", "Heroes"),
        ("Heroes (Single Version)", "Heroes"),
        ("Born to Run - Album Version", "Born to Run"),
        ("Help! - Mono", "Help!"),
        ("Help! (Stereo)", "Help!"),
        ("Purple Rain (Live)", "Purple Rain"),
        ("Olive Tree - Live", "Olive Tree"),
        ("Hey Jude - Live at Wembley 1990", "Hey Jude"),
        ("高嶺の花子さん (Live at NISSAN STADIUM, 2026)", "高嶺の花子さん"),
        ("Unholy (Explicit)", "Unholy"),
        ("Unholy [Clean]", "Unholy"),
        ("Lose Yourself - Explicit", "Lose Yourself"),
        ("Starlight (Bonus Track)", "Starlight"),
        ("Starlight - Bonus Track", "Starlight"),
        ("Midnights (Deluxe)", "Midnights"),
        ("Tiny Dancer - Remastered", "Tiny Dancer"),
        ("Wonderwall - Remastered", "Wonderwall"),
        // Konuk sanatçı / yapımcı
        ("Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Get Lucky"),
        ("Get Lucky [feat. Pharrell Williams]", "Get Lucky"),
        ("Stay (with Justin Bieber)", "Stay"),
        ("Bailando (with Descemer Bueno)", "Bailando"),
        ("Despacito feat. Daddy Yankee", "Despacito"),
        ("Despacito ft. Daddy Yankee", "Despacito"),
        ("Rich Flex (featuring 21 Savage)", "Rich Flex"),
        ("Mask Off (prod. Metro Boomin)", "Mask Off"),
        ("Sicko Mode (Produced by Tay Keith)", "Sicko Mode"),
        ("夜に駆ける（feat. ikura）", "夜に駆ける"),
        ("Bad Habits (feat. Bring Me The Horizon) - Remastered", "Bad Habits"),
        // Film / dizi kaynağı
        ("Let It Go (From \"Frozen\")", "Let It Go"),
        ("Enemy (from the series Arcane League of Legends)", "Enemy"),
        ("Shallow - From \"A Star Is Born\"", "Shallow"),
        ("Naatu Naatu - From the Movie RRR", "Naatu Naatu"),
        // Korunması gerekenler: farklı kayıt ya da adın parçası
        ("Square (2017)", "Square (2017)"),
        ("사계 (Four Seasons)", "사계 (Four Seasons)"),
        ("뚜두뚜두 (DDU-DU DDU-DU)", "뚜두뚜두 (DDU-DU DDU-DU)"),
        ("특 (S-Class)", "특 (S-Class)"),
        ("퀸카 (Queencard)", "퀸카 (Queencard)"),
        ("Anti-Hero", "Anti-Hero"),
        ("Bling-Bang-Bang-Born", "Bling-Bang-Bang-Born"),
        ("Archie, Marry Me", "Archie, Marry Me"),
        ("¡Corre!", "¡Corre!"),
        ("Live", "Live"),
        ("Alive", "Alive"),
        ("Live and Let Die", "Live and Let Die"),
        ("Clean", "Clean"),
        ("Mono no Aware", "Mono no Aware"),
        ("Stereo Hearts", "Stereo Hearts"),
        ("From the Start", "From the Start"),
        ("Love Story (Taylor's Version)", "Love Story (Taylor's Version)"),
        ("Blinding Lights - Remix", "Blinding Lights - Remix"),
        ("Levitating (Acoustic)", "Levitating (Acoustic)"),
        ("Clocks - Instrumental", "Clocks - Instrumental"),
        ("Somebody That I Used to Know", "Somebody That I Used to Know"),
        ("Nobody", "Nobody"),
        ("Firuze", "Firuze"),
        ("Gülpembe", "Gülpembe"),
        ("Despacito - Remix", "Despacito - Remix"),
        ("Without Me (with Juice WRLD)", "Without Me"),
        ("Mr. Brightside", "Mr. Brightside"),
        ("  Spaced Out  ", "Spaced Out"),
        ("A-Punk", "A-Punk"),
    ]

    static let artists: [(String, String)] = [
        ("Daft Punk feat. Pharrell Williams", "Daft Punk"),
        ("Luis Fonsi & Daddy Yankee", "Luis Fonsi"),
        ("Eslabon Armado, Peso Pluma", "Eslabon Armado"),
        ("Sezen Aksu", "Sezen Aksu"),
        ("AKMU", "AKMU"),
        ("Calvin Harris ft. Rihanna", "Calvin Harris"),
        ("Drake featuring Rihanna", "Drake"),
        ("Bad Bunny x Jhay Cortez", "Bad Bunny"),
        ("Marshmello × Bastille", "Marshmello"),
        ("Sabrina Carpenter with Dolly Parton", "Sabrina Carpenter"),
        ("Armin van Buuren vs. Vini Vici", "Armin van Buuren"),
        ("Tarkan; Sezen Aksu", "Tarkan"),
        ("米津玄師、菅田将暉", "米津玄師"),
        ("Ozuna / Karol G", "Ozuna"),
        ("The Weeknd, Daft Punk", "The Weeknd"),
        ("Post Malone & Swae Lee", "Post Malone"),
        ("Rosalía feat. J Balvin", "Rosalía"),
        ("Coldplay X BTS", "Coldplay"),
        ("(여자)아이들", "(여자)아이들"),
        ("ASIAN KUNG-FU GENERATION", "ASIAN KUNG-FU GENERATION"),
        ("IU (아이유)", "IU (아이유)"),
        ("Florence + The Machine", "Florence + The Machine"),
        ("Rex Orange County", "Rex Orange County"),
        ("Duman", "Duman"),
        ("Jesse & Joy", "Jesse"),                        // grup adı da bölünür (tutarlılık; arama tam adı dener)
        ("Black Country, New Road", "Black Country"),
        ("Simon & Garfunkel", "Simon"),
        ("Tyler, The Creator", "Tyler"),
        ("  Adele  ", "Adele"),
        ("Kenan Doğulu", "Kenan Doğulu"),
    ]

    @Test func tableHasOneHundredCases() {
        #expect(Self.titles.count + Self.artists.count == 100)
    }

    @Test(arguments: titles)
    func title(raw: String, expected: String) {
        #expect(TrackIdentity.cleanedTitle(raw) == expected)
    }

    @Test(arguments: artists)
    func artist(raw: String, expected: String) {
        #expect(TrackIdentity.primaryArtist(raw) == expected)
    }

    @Test func variantsForSearchScoring() {
        #expect(TrackIdentity.titleVariants("Through the Night (밤편지)") == ["Through the Night (밤편지)", "Through the Night", "밤편지"])
        #expect(TrackIdentity.titleVariants("Let It Be - Remastered 2009") == ["Let It Be"])
        #expect(TrackIdentity.artistVariants("IU (아이유)") == ["IU (아이유)", "IU", "아이유"])
        #expect(TrackIdentity.artistVariants("Jesse & Joy") == ["Jesse & Joy", "Jesse"])
        #expect(TrackIdentity.artistVariants("Adele") == ["Adele"])
        #expect(TrackIdentity.artistVariants("(여자)아이들") == ["(여자)아이들", "아이들", "여자"])
    }

    @Test func spotifyAndMusicSpellingsShareOneID() {
        let pairs: [((String, String), (String, String))] = [
            (("Luis Fonsi, Daddy Yankee", "Despacito - Remix"), ("Luis Fonsi & Daddy Yankee", "Despacito (Remix)")),
            (("Daft Punk, Pharrell Williams", "Get Lucky (feat. Pharrell Williams)"), ("Daft Punk", "Get Lucky [feat. Pharrell Williams]")),
            (("Queen", "Bohemian Rhapsody - Remastered 2011"), ("QUEEN", "Bohemian Rhapsody (2011 Remaster)")),
            (("Sezen Aksu", "Gülpembe"), ("Sezen Aksu", "Gulpembe")),
        ]
        for ((a1, t1), (a2, t2)) in pairs {
            #expect(TrackIdentity.trackID(artist: a1, title: t1) == TrackIdentity.trackID(artist: a2, title: t2), "\(t1) / \(t2)")
        }
    }
}
