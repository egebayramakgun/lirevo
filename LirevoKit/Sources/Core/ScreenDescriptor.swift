// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreGraphics

/// Katman pencerelerinin kurulduğu bir ekranın değer tanımı (M4-T6). Yeniden kurulum kararı bu değerin
/// değişimine bakar; testler sahte ekranlarla çalışır.
public struct ScreenDescriptor: Sendable, Equatable {
    /// `CGDirectDisplayID` (bu oturumda kalıcı).
    public let id: CGDirectDisplayID
    /// Genel masaüstü koordinatlarında çerçeve (AppKit: sol alt başlangıç, y yukarı).
    public let frame: CGRect
    /// Nokta başına piksel (Retina 2).
    public let backingScale: Double
    /// Dahili ekran (yuvarlak köşeler).
    public let isBuiltin: Bool

    public init(id: CGDirectDisplayID, frame: CGRect, backingScale: Double, isBuiltin: Bool) {
        self.id = id
        self.frame = frame
        self.backingScale = backingScale
        self.isBuiltin = isBuiltin
    }

    @MainActor
    public init?(_ screen: NSScreen) {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let id = CGDirectDisplayID(number.uint32Value)
        self.init(id: id, frame: screen.frame, backingScale: Double(screen.backingScaleFactor), isBuiltin: CGDisplayIsBuiltin(id) != 0)
    }

    /// Şu an bağlı ekranlar.
    @MainActor
    public static var current: [ScreenDescriptor] { NSScreen.screens.compactMap(ScreenDescriptor.init) }
}
