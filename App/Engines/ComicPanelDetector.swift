import CoreGraphics
import CoreImage
import Foundation
import PureReadFoundation
#if canImport(UIKit)
import UIKit
#endif

/// 漫画页面画质增强滤镜预设（纯 CoreImage 硬件加速管线，零外部依赖）。
enum ComicEnhancementPreset: Int, CaseIterable, Identifiable, Codable, Sendable {
    case original = 0
    case paperBleach = 1
    case crispLines = 2
    case highContrast = 3
    case nightInvert = 4

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .original: "原图"
        case .paperBleach: "去黄漂白"
        case .crispLines: "线稿锐化"
        case .highContrast: "高清对比"
        case .nightInvert: "夜间反色"
        }
    }

    var systemImage: String {
        switch self {
        case .original: "photo"
        case .paperBleach: "sparkles"
        case .crispLines: "wand.and.stars"
        case .highContrast: "circle.lefthalf.filled"
        case .nightInvert: "moon.stars"
        }
    }
}

/// 漫画智能分格（Guided View）检测器：基于灰度投影与留白沟槽（gutter）递归分割，支持日漫 RTL 与国漫 LTR 排序。
enum ComicPanelDetector {
    /// 检测漫画页的分格区域（归一化到 `0...1` 左上角坐标系）。
    /// 对跨页满版或无明显沟槽的页面安全退回整页 `[CGRect(x: 0, y: 0, width: 1, height: 1)]`。
    static func detectPanels(in cgImage: CGImage, isRTL: Bool) -> [CGRect] {
        let fullW = cgImage.width
        let fullH = cgImage.height
        guard fullW >= 96, fullH >= 96 else {
            return [CGRect(x: 0, y: 0, width: 1, height: 1)]
        }

        let probeMax = 240.0
        let scale = min(probeMax / Double(fullW), probeMax / Double(fullH), 1.0)
        let w = max(Int((Double(fullW) * scale).rounded()), 32)
        let h = max(Int((Double(fullH) * scale).rounded()), 32)

        let colorSpace = CGColorSpaceCreateDeviceGray()
        var pixels = [UInt8](repeating: 255, count: w * h)
        let rendered: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard rendered else {
            return [CGRect(x: 0, y: 0, width: 1, height: 1)]
        }

        let corners = [
            Int(pixels[0]),
            Int(pixels[w - 1]),
            Int(pixels[(h - 1) * w]),
            Int(pixels[h * w - 1])
        ]
        let isLightGutter = (corners.reduce(0, +) / 4) >= 128

        struct IntRect {
            var x: Int
            var y: Int
            var w: Int
            var h: Int
        }

        func isGutterPixel(_ value: UInt8) -> Bool {
            isLightGutter ? value >= 232 : value <= 26
        }

        func trimBounds(_ rect: IntRect) -> IntRect? {
            var minX = rect.x + rect.w
            var maxX = rect.x - 1
            var minY = rect.y + rect.h
            var maxY = rect.y - 1
            for row in rect.y..<(rect.y + rect.h) {
                let rowOffset = row * w
                for col in rect.x..<(rect.x + rect.w) {
                    if !isGutterPixel(pixels[rowOffset + col]) {
                        if col < minX { minX = col }
                        if col > maxX { maxX = col }
                        if row < minY { minY = row }
                        if row > maxY { maxY = row }
                    }
                }
            }
            guard minX <= maxX, minY <= maxY else { return nil }
            let trimmedW = maxX - minX + 1
            let trimmedH = maxY - minY + 1
            // Discard tiny specks (< 8% width or < 8% height)
            guard trimmedW >= max(Int(Double(w) * 0.12), 12),
                  trimmedH >= max(Int(Double(h) * 0.10), 12) else {
                return nil
            }
            return IntRect(x: minX, y: minY, w: trimmedW, h: trimmedH)
        }

        func splitHorizontal(_ rect: IntRect) -> [IntRect] {
            var gutterRows = [Bool](repeating: false, count: rect.h)
            let maxInkAllowed = max(Int(Double(rect.w) * 0.025), 1)
            for dy in 0..<rect.h {
                let rowOffset = (rect.y + dy) * w
                var ink = 0
                for dx in 0..<rect.w {
                    if !isGutterPixel(pixels[rowOffset + rect.x + dx]) {
                        ink += 1
                        if ink > maxInkAllowed { break }
                    }
                }
                gutterRows[dy] = ink <= maxInkAllowed
            }
            return extractBands(
                gutterFlags: gutterRows,
                minGutterThickness: max(Int(Double(h) * 0.012), 2),
                minBandThickness: max(Int(Double(h) * 0.12), 14)
            ).compactMap { range in
                trimBounds(IntRect(x: rect.x, y: rect.y + range.lowerBound, w: rect.w, h: range.count))
            }
        }

        func splitVertical(_ rect: IntRect) -> [IntRect] {
            var gutterCols = [Bool](repeating: false, count: rect.w)
            let maxInkAllowed = max(Int(Double(rect.h) * 0.025), 1)
            for dx in 0..<rect.w {
                let col = rect.x + dx
                var ink = 0
                for dy in 0..<rect.h {
                    if !isGutterPixel(pixels[(rect.y + dy) * w + col]) {
                        ink += 1
                        if ink > maxInkAllowed { break }
                    }
                }
                gutterCols[dx] = ink <= maxInkAllowed
            }
            return extractBands(
                gutterFlags: gutterCols,
                minGutterThickness: max(Int(Double(w) * 0.012), 2),
                minBandThickness: max(Int(Double(w) * 0.14), 14)
            ).compactMap { range in
                trimBounds(IntRect(x: rect.x + range.lowerBound, y: rect.y, w: range.count, h: rect.h))
            }
        }

        func extractBands(gutterFlags: [Bool], minGutterThickness: Int, minBandThickness: Int) -> [Range<Int>] {
            let count = gutterFlags.count
            var bands: [Range<Int>] = []
            var cursor = 0
            while cursor < count {
                while cursor < count && gutterFlags[cursor] { cursor += 1 }
                guard cursor < count else { break }
                let bandStart = cursor
                var bandEnd = cursor
                while cursor < count {
                    if !gutterFlags[cursor] {
                        bandEnd = cursor + 1
                        cursor += 1
                    } else {
                        var runEnd = cursor
                        while runEnd < count && gutterFlags[runEnd] { runEnd += 1 }
                        if runEnd - cursor >= minGutterThickness {
                            cursor = runEnd
                            break
                        } else {
                            bandEnd = runEnd
                            cursor = runEnd
                        }
                    }
                }
                if bandEnd - bandStart >= minBandThickness {
                    bands.append(bandStart..<bandEnd)
                }
            }
            return bands
        }

        func recurse(_ rect: IntRect, depth: Int) -> [IntRect] {
            guard depth < 3 else { return [rect] }
            let rows = splitHorizontal(rect)
            if rows.count > 1 {
                return rows.flatMap { recurse($0, depth: depth + 1) }
            }
            let cols = splitVertical(rect)
            if cols.count > 1 {
                let orderedCols = isRTL ? cols.reversed() : Array(cols)
                return orderedCols.flatMap { recurse($0, depth: depth + 1) }
            }
            return [rect]
        }

        guard let root = trimBounds(IntRect(x: 0, y: 0, w: w, h: h)) else {
            return [CGRect(x: 0, y: 0, width: 1, height: 1)]
        }
        let rawPanels = recurse(root, depth: 0)
        guard rawPanels.count >= 2 else {
            return [CGRect(x: 0, y: 0, width: 1, height: 1)]
        }

        let padX = 0.012
        let padY = 0.012
        return rawPanels.map { r in
            let nx = max(0, Double(r.x) / Double(w) - padX)
            let ny = max(0, Double(r.y) / Double(h) - padY)
            let nw = min(1.0 - nx, Double(r.w) / Double(w) + padX * 2)
            let nh = min(1.0 - ny, Double(r.h) / Double(h) + padY * 2)
            return CGRect(x: nx, y: ny, width: nw, height: nh)
        }
    }
}

#if canImport(UIKit)
enum ComicImageEnhancer {
    private static let contextLock = LockedBox(CIContext(options: [.useSoftwareRenderer: false]))

    static func enhance(_ image: UIImage, preset: ComicEnhancementPreset) -> UIImage {
        guard preset != .original, let ciInput = CIImage(image: image) else {
            return image
        }
        let output: CIImage
        switch preset {
        case .original:
            return image
        case .paperBleach:
            // 老旧泛黄扫描件去黄漂白：轻微降低饱和度 + 拉高亮度白场与对比度
            let color = ciInput.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0.72,
                kCIInputBrightnessKey: 0.06,
                kCIInputContrastKey: 1.18
            ])
            output = color.applyingFilter("CIExposureAdjust", parameters: [
                kCIInputEVKey: 0.22
            ])
        case .crispLines:
            // 漫画线稿与对话框小字锐化
            let sharp = ciInput.applyingFilter("CISharpenLuminance", parameters: [
                kCIInputSharpnessKey: 0.65
            ])
            output = sharp.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1.10
            ])
        case .highContrast:
            output = ciInput.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1.28,
                kCIInputBrightnessKey: 0.02
            ])
        case .nightInvert:
            let inverted = ciInput.applyingFilter("CIColorInvert")
            output = inverted.applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: -0.06,
                kCIInputContrastKey: 0.96
            ])
        }

        let cgResult: CGImage? = contextLock.withLock { ctx in
            ctx.createCGImage(output, from: ciInput.extent)
        }
        guard let cgResult else { return image }
        return UIImage(cgImage: cgResult, scale: image.scale, orientation: image.imageOrientation)
    }
}
#endif
