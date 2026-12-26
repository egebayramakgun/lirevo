// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
@testable import Lirevo

/// M8-T3: menü mesajı bir kez kapatılınca geri gelmez; yeni mesaj gösterilir.
@MainActor
struct RemoteNoticeTests {
    @Test func dismissedMessageStaysHidden() {
        let defaults = freshDefaults()
        let notice = RemoteNotice(defaults: defaults)
        notice.show(nil)
        #expect(notice.message == nil)
        notice.show("A")
        #expect(notice.message == "A")
        notice.dismiss()
        #expect(notice.message == nil)
        let restarted = RemoteNotice(defaults: defaults)
        restarted.show("A")
        #expect(restarted.message == nil)
        restarted.show("B")
        #expect(restarted.message == "B")
    }
}
