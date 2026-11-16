// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// Mach host zamanı (`mach_absolute_time`) yardımcıları. `PlaybackSample.machTime`, ses zaman damgaları
/// ve kare saatleri aynı tabanı kullanır; duvar saati değişimlerinden etkilenmez.
public enum HostTime {
    private static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }()

    public static func now() -> UInt64 { mach_absolute_time() }

    /// `seconds` saniyeye karşılık gelen tick sayısı (negatif değerler 0 sayılır).
    public static func ticks(_ seconds: TimeInterval) -> UInt64 {
        seconds <= 0 ? 0 : UInt64((seconds / secondsPerTick).rounded())
    }

    /// `start`'tan `end`'e geçen süre; `end` daha eskiyse negatif.
    public static func seconds(from start: UInt64, to end: UInt64) -> TimeInterval {
        end >= start ? Double(end - start) * secondsPerTick : -Double(start - end) * secondsPerTick
    }

    /// `time`'a `seconds` ekler; sonuç 0'ın altına inmez.
    public static func adding(_ seconds: TimeInterval, to time: UInt64) -> UInt64 {
        if seconds >= 0 { return time &+ ticks(seconds) }
        let delta = ticks(-seconds)
        return time > delta ? time - delta : 0
    }
}
