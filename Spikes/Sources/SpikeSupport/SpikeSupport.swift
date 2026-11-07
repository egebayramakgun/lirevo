// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// Monoton saat (saniye). `CLOCK_UPTIME_RAW` = mach_absolute_time tabanı.
public func now() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
}

/// Basit özet istatistik.
public struct Stats: Codable, Sendable {
    public var count: Int
    public var mean: Double?
    public var median: Double?
    public var p95: Double?
    public var max: Double?
    public var min: Double?

    public init(_ values: [Double]) {
        count = values.count
        guard !values.isEmpty else { return }
        let sorted = values.sorted()
        mean = values.reduce(0, +) / Double(values.count)
        median = Self.percentile(sorted, 0.5)
        p95 = Self.percentile(sorted, 0.95)
        max = sorted.last
        min = sorted.first
    }

    static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        let index = Int((Double(sorted.count - 1) * p).rounded())
        return sorted[Swift.max(0, Swift.min(sorted.count - 1, index))]
    }

    /// Milisaniye cinsinden kısa metin (değerler saniye ise).
    public func describeMilliseconds() -> String {
        guard let median, let p95, let max else { return "örnek yok" }
        return String(format: "n=%d medyan=%.1f ms p95=%.1f ms maks=%.1f ms", count, median * 1000, p95 * 1000, max * 1000)
    }
}

/// Süreç CPU kullanımı (user + sys), getrusage ile.
public struct CPUMeter: Sendable {
    private let startWall: Double
    private let startCPU: Double

    public init() {
        startWall = now()
        startCPU = Self.cpuSeconds()
    }

    public static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// Başlangıçtan bu yana ortalama CPU yüzdesi (tek çekirdek = %100).
    public func averagePercent() -> Double {
        let wall = now() - startWall
        guard wall > 0 else { return 0 }
        return (Self.cpuSeconds() - startCPU) / wall * 100
    }
}

/// `--anahtar değer` biçiminde basit argümanlar.
public struct Arguments: Sendable {
    private let values: [String: String]
    private let flags: Set<String>

    public init(_ arguments: [String] = CommandLine.arguments) {
        var values: [String: String] = [:]
        var flags: Set<String> = []
        var index = 1
        while index < arguments.count {
            let key = arguments[index]
            if key.hasPrefix("--"), index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") {
                values[key] = arguments[index + 1]
                index += 2
            } else {
                flags.insert(key)
                index += 1
            }
        }
        self.values = values
        self.flags = flags
    }

    public func double(_ key: String, default value: Double) -> Double {
        values[key].flatMap(Double.init) ?? value
    }

    public func int(_ key: String, default value: Int) -> Int {
        values[key].flatMap(Int.init) ?? value
    }

    public func string(_ key: String) -> String? { values[key] }

    public func flag(_ key: String) -> Bool { flags.contains(key) }
}

/// Sonuçları JSON olarak yazar ve konsola özet basar.
public enum Report {
    public static func write<T: Encodable>(_ value: T, to path: String?) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else {
            log("!! JSON üretilemedi")
            return
        }
        guard let path else {
            log(String(decoding: data, as: UTF8.self))
            return
        }
        let url = URL(filePath: (path as NSString).expandingTildeInPath)
        do {
            try data.write(to: url)
            log("Sonuçlar yazıldı: \(url.path(percentEncoded: false))")
        } catch {
            log("!! Sonuç dosyası yazılamadı: \(error)")
        }
    }
}

/// Zaman damgalı konsol çıktısı (stdout, satır tamponlu).
public func log(_ message: String) {
    let line = String(format: "[%9.3f] ", now()) + message + "\n"
    FileHandle.standardOutput.write(Data(line.utf8))
}

/// Ortam bilgisi (rapor başlığı için).
public struct EnvironmentInfo: Codable, Sendable {
    public var macOS: String
    public var osBuild: String
    public var model: String
    public var date: String

    public static func current() -> EnvironmentInfo {
        EnvironmentInfo(
            macOS: ProcessInfo.processInfo.operatingSystemVersionString,
            osBuild: sysctlString("kern.osversion"),
            model: sysctlString("hw.model"),
            date: ISO8601DateFormatter().string(from: Date())
        )
    }

    private static func sysctlString(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
