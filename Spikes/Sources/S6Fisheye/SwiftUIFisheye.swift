// SPDX-License-Identifier: GPL-3.0-or-later
//
// A) SwiftUI yolu: dikey satır yığını + `distortionEffect` lens; aktif satırda karaoke dolgusu
// her karede değiştiği için TimelineView(.animation) her karede gövdeyi yeniden değerlendirir (en kötü durum).

import SwiftUI

final class BodyCounter: @unchecked Sendable {
    nonisolated(unsafe) static var evaluations = 0
}

struct SwiftUIFisheye: View {
    let start: Date
    let shaders: ShaderLibrary
    let transparent: Bool
    let fps: Int?
    let lensEnabled: Bool
    let lines = SyntheticLyrics.lines

    var body: some View {
        GeometryReader { geo in
            let fontSize = geo.size.height * SceneSpec.fontFraction
            let lineHeight = fontSize * SceneSpec.lineSpacing
            let width = geo.size.width * SceneSpec.widthFraction
            let radius = geo.size.height * SceneSpec.lensRadiusFraction

            TimelineView(.animation(minimumInterval: fps.map { 1 / Double($0) })) { context in
                let pos = SceneSpec.position(at: context.date.timeIntervalSince(start), lineCount: lines.count)
                let _ = BodyCounter.evaluations += 1
                let total = lineHeight * Double(lines.count)

                VStack(spacing: 0) {
                    ForEach(lines.indices, id: \.self) { i in
                        lineView(i, active: pos.line, progress: pos.progress, fontSize: fontSize)
                            .frame(width: width, height: lineHeight)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .offset(y: total / 2 - (Double(pos.line) + 0.5) * lineHeight)
                .animation(.spring(response: SceneSpec.springResponse, dampingFraction: SceneSpec.springDamping), value: pos.line)
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .distortionEffect(
                    shaders.lens(.float2(geo.size), .float(radius), .float(lensEnabled ? SceneSpec.lensPower : 0)),
                    maxSampleOffset: CGSize(width: radius * SceneSpec.lensPower * 0.4, height: radius * SceneSpec.lensPower * 0.4),
                    isEnabled: lensEnabled)
            }
        }
        .background(transparent ? Color.clear : Color(nsColor: SceneSpec.background))
        .ignoresSafeArea()
    }

    @ViewBuilder
    func lineView(_ i: Int, active: Int, progress: Double, fontSize: Double) -> some View {
        let text = Text(lines[i]).font(.system(size: fontSize, weight: .semibold))
        if i == active {
            text.foregroundStyle(LinearGradient(
                stops: [
                    .init(color: Color(nsColor: SceneSpec.highlight), location: progress),
                    .init(color: Color(nsColor: SceneSpec.lyric), location: min(1, progress + 0.001)),
                ],
                startPoint: .leading, endPoint: .trailing))
        } else if i < active {
            text.foregroundStyle(Color(nsColor: SceneSpec.lyric).opacity(0.9))
        } else {
            text.foregroundStyle(Color(nsColor: SceneSpec.secondary).opacity(0.45))
        }
    }
}
