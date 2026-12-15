// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Koşul gerçekleşene kadar bekler (en çok `timeout` sn). Sabit uykular yük altında (ör. işletim sistemi güncellemesi
/// sonrası) yetmiyor, testleri ara sıra kırıyordu; olumlu bir olayı beklemek için bunu kullan.
@MainActor
func waitUntil(timeout: Double = 5, _ condition: @MainActor () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
}

/// Testler kullanıcının gerçek ayarlarından (`app.lirevo`, test sunucusu uygulamanın kendisi) bağımsız olsun: ör. ışık
/// Kestirmeler'le kapatılınca (`rim.enabled = false`) ışık testleri kırılıyordu.
func freshDefaults(_ label: String = #function) -> UserDefaults {
    let name = "LirevoTests-\(label)-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}
