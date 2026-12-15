// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Koşul gerçekleşene kadar bekler (en çok `timeout` sn). Sabit uykular yük altında (ör. işletim sistemi güncellemesi
/// sonrası) yetmiyor, testleri ara sıra kırıyordu; olumlu bir olayı beklemek için bunu kullan.
@MainActor
func waitUntil(timeout: Double = 5, _ condition: @MainActor () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
}
