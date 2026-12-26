// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import Metal
import QuartzCore
import SceneEngine
import os

/// MSL `RimUniforms` ile birebir (bkz. `RimLightShader`).
struct RimUniforms {
    var screenSize: SIMD2<Float>
    var stripOrigin: SIMD2<Float>
    var scale: Float
    var cornerRadius: Float
    var thickness: Float
    var falloff: Float
    var intensity: Float
    var time: Float
    var flowPeriod: Float
    var stops: Float
    var ratio: Float
    var bandEnd: Float
    var pad1: Float = 0
    var pad2: Float = 0
    var colorA: SIMD4<Float>
    var colorB: SIMD4<Float>
}

public enum RimLightError: Error {
    case noDevice
    case compile(String)
}

/// Çerçeve ışığını çizer (docs/trd.md §4.6). Bir ekranın tüm şeritleri tek komut arabelleğinde çizilir.
/// Ana iş parçacığında kullanılır; GPU süresi tamamlanma işleyicisinden ölçülür.
public final class RimLightRenderer: @unchecked Sendable {
    /// Gama kodlu çıktı (shader sRGB'yi kendisi kodlar; önceden çarpılmış alfa gama uzayında).
    public static let pixelFormat = MTLPixelFormat.bgra8Unorm

    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let timings = OSAllocatedUnfairLock(initialState: [Double]())

    /// Cihaz başına derlenmiş kütüphane (derleme ~10–50 ms, bir kez).
    private static let libraries = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: MTLLibrary]())

    public init(device: MTLDevice? = FaultInjection.isActive(.noMetal) ? nil : MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw RimLightError.noDevice }
        self.device = device
        self.queue = queue
        let library = try Self.library(for: device)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "RimLight"
        descriptor.vertexFunction = library.makeFunction(name: "rimVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "rimFragment")
        descriptor.colorAttachments[0].pixelFormat = Self.pixelFormat
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    static func library(for device: MTLDevice) throws -> MTLLibrary {
        let key = ObjectIdentifier(device)
        if let cached = libraries.withLock({ $0[key] }) { return cached }
        do {
            let library = try device.makeLibrary(source: RimLightShader.source, options: nil)
            libraries.withLock { $0[key] = library }
            return library
        } catch {
            throw RimLightError.compile(String(describing: error))
        }
    }

    /// Hedefler: her şerit için bir doku (aynı sırada). `time`: akış zamanı (sn). `dynamics`: animasyon çarpanları
    /// (yoğunluk, parıltı; M4-T4).
    public func encode(
        into buffer: MTLCommandBuffer, targets: [(strip: RimStrip, texture: MTLTexture)],
        geometry: RimGeometry, params: RimParams, scale: Double, time: Double, dynamics: RimDynamics = .neutral
    ) {
        let glowScale = min(max(dynamics.glowScale, 1), RimDynamics.maxGlowScale)
        let intensity = min(max(params.intensity, 0), 1) * max(dynamics.intensityScale, 0)
        for (strip, texture) in targets {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { continue }
            var u = RimUniforms(
                screenSize: SIMD2(Float(geometry.screenSize.width), Float(geometry.screenSize.height)),
                stripOrigin: SIMD2(Float(strip.rect.minX), Float(strip.rect.minY)),
                scale: Float(scale), cornerRadius: Float(geometry.cornerRadius),
                thickness: Float(params.thickness), falloff: Float(params.falloff * glowScale),
                intensity: Float(intensity),
                time: Float(time.truncatingRemainder(dividingBy: params.flowPeriod * 1000)),
                flowPeriod: Float(params.flowPeriod), stops: Float(params.stops), ratio: Float(params.ratio),
                bandEnd: Float(geometry.band),
                colorA: SIMD4(params.primary, 1), colorB: SIMD4(params.secondary, 1))
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&u, length: MemoryLayout<RimUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
    }

    /// Bir ekranın şerit katmanlarını çizip sunar.
    public func render(
        layers: [(strip: RimStrip, layer: CAMetalLayer)], geometry: RimGeometry, params: RimParams,
        scale: Double, time: Double, dynamics: RimDynamics = .neutral
    ) {
        let signpost = Signposts.rendering.beginInterval("rim frame")
        defer { Signposts.rendering.endInterval("rim frame", signpost) }
        guard let buffer = queue.makeCommandBuffer() else { return }
        var drawables: [CAMetalDrawable] = []
        var targets: [(RimStrip, MTLTexture)] = []
        for (strip, layer) in layers {
            guard let drawable = layer.nextDrawable() else { continue }
            drawables.append(drawable)
            targets.append((strip, drawable.texture))
        }
        encode(into: buffer, targets: targets, geometry: geometry, params: params, scale: scale, time: time,
               dynamics: dynamics)
        for drawable in drawables { buffer.present(drawable) }
        let timings = timings
        buffer.addCompletedHandler { b in
            let gpu = b.gpuEndTime - b.gpuStartTime
            if gpu > 0 { timings.withLock { $0.append(gpu); if $0.count > 600 { $0.removeFirst($0.count - 600) } } }
        }
        buffer.commit()
    }

    /// Son ~600 karenin GPU süreleri (sn).
    public var recentGPUTimes: [Double] { timings.withLock { $0 } }

    /// Çevrimdışı çizim (testler, ölçüm): şerit başına doku döndürür, tamamlanmayı bekler.
    public func renderOffscreen(geometry: RimGeometry, params: RimParams, scale: Double, time: Double,
                                dynamics: RimDynamics = .neutral, storage: MTLStorageMode = .shared) -> (textures: [MTLTexture], gpuSeconds: Double) {
        var targets: [(RimStrip, MTLTexture)] = []
        for strip in geometry.strips {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: Self.pixelFormat, width: max(1, Int((strip.rect.width * scale).rounded())),
                height: max(1, Int((strip.rect.height * scale).rounded())), mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = storage
            if let texture = device.makeTexture(descriptor: descriptor) { targets.append((strip, texture)) }
        }
        guard let buffer = queue.makeCommandBuffer() else { return ([], 0) }
        encode(into: buffer, targets: targets, geometry: geometry, params: params, scale: scale, time: time,
               dynamics: dynamics)
        buffer.commit()
        buffer.waitUntilCompleted()
        return (targets.map(\.1), max(0, buffer.gpuEndTime - buffer.gpuStartTime))
    }
}
