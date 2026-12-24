import CryptoKit
import Foundation
import PureReadFoundation
#if canImport(PDFKit)
import PDFKit
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(Vision)
import Vision
#endif

struct PDFOCRLine: Codable, Equatable, Sendable {
    let text: String
    /// Normalized bounding box in Vision/top-left space (x, y, width, height in 0...1).
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct PDFOCRPageResult: Codable, Equatable, Sendable {
    let pageIndex: Int
    let text: String
    let lines: [PDFOCRLine]
    let recognizedAt: Int64
}

/// 基于 Apple 原生 `Vision` 框架的 PDF 扫描页端侧实时 OCR 服务（带按书分目录的磁盘持久化缓存）。
actor PDFVisionOCRService {
    static let shared = PDFVisionOCRService()

    private let cacheRoot: URL
    private var memoryCache: [String: PDFOCRPageResult] = [:]

    init(cacheRoot: URL? = nil) {
        if let cacheRoot {
            self.cacheRoot = cacheRoot
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.cacheRoot = base
                .appendingPathComponent("PureRead", isDirectory: true)
                .appendingPathComponent("pdf-ocr", isDirectory: true)
        }
    }

    /// 判断 PDF 原生文字层是否缺失或过短（少于 16 个非空白字符即视为扫描页）。
    nonisolated static func needsOCR(nativeText: String?) -> Bool {
        guard let nativeText else { return true }
        let nonWhitespaceCount = nativeText.unicodeScalars.reduce(into: 0) { count, scalar in
            if !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                count += 1
            }
        }
        return nonWhitespaceCount < 16
    }

    nonisolated static func bookDigest(for bookURL: String) -> String {
        SHA256.hash(data: Data(bookURL.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    func cachedResult(bookURL: String, pageIndex: Int) -> PDFOCRPageResult? {
        let key = "\(Self.bookDigest(for: bookURL))#\(pageIndex)"
        if let hit = memoryCache[key] { return hit }
        let file = cacheFileURL(bookURL: bookURL, pageIndex: pageIndex)
        guard let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode(PDFOCRPageResult.self, from: data) else {
            return nil
        }
        memoryCache[key] = decoded
        return decoded
    }

    func saveResult(_ result: PDFOCRPageResult, bookURL: String) {
        let key = "\(Self.bookDigest(for: bookURL))#\(result.pageIndex)"
        memoryCache[key] = result
        let file = cacheFileURL(bookURL: bookURL, pageIndex: result.pageIndex)
        let dir = file.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var excluded = dir
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? excluded.setResourceValues(values)
            let data = try JSONEncoder().encode(result)
            try data.write(to: file, options: .atomic)
        } catch {
            // Best-effort disk cache; memory cache already holds the result.
        }
    }

    func clearCache(for bookURL: String) {
        let digest = Self.bookDigest(for: bookURL)
        memoryCache = memoryCache.filter { !$0.key.hasPrefix(digest + "#") }
        let dir = cacheRoot.appendingPathComponent(digest, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    private func cacheFileURL(bookURL: String, pageIndex: Int) -> URL {
        cacheRoot
            .appendingPathComponent(Self.bookDigest(for: bookURL), isDirectory: true)
            .appendingPathComponent("page-\(pageIndex).json")
    }

    #if canImport(PDFKit) && canImport(UIKit) && canImport(Vision)
    private var inFlightOCR: [String: Task<PDFOCRPageResult?, Never>] = [:]

    func recognize(cgImage: CGImage, bookURL: String, pageIndex: Int) async -> PDFOCRPageResult? {
        if let cached = cachedResult(bookURL: bookURL, pageIndex: pageIndex) {
            return cached
        }
        let key = "\(bookURL)#\(pageIndex)"
        if let running = inFlightOCR[key] {
            return await running.value
        }
        let task = Task<PDFOCRPageResult?, Never> {
            await Task.detached(priority: .userInitiated) {
                Self.runVisionOCR(on: cgImage, pageIndex: pageIndex)
            }.value
        }
        inFlightOCR[key] = task
        let result = await task.value
        inFlightOCR.removeValue(forKey: key)
        if let result {
            saveResult(result, bookURL: bookURL)
        }
        return result
    }

    final class UncheckedPDFPageBox: @unchecked Sendable {
        let page: PDFPage
        init(_ page: PDFPage) { self.page = page }
    }

    func recognize(pageBox: UncheckedPDFPageBox, bookURL: String, pageIndex: Int) async -> PDFOCRPageResult? {
        if let cached = cachedResult(bookURL: bookURL, pageIndex: pageIndex) {
            return cached
        }
        let key = "\(bookURL)#\(pageIndex)"
        if let running = inFlightOCR[key] {
            return await running.value
        }
        let maxDim: CGFloat = PureReadPowerPolicy.shouldThrottleHeavyWork ? 1400 : 1800
        let task = Task<PDFOCRPageResult?, Never> {
            await Task.detached(priority: .userInitiated) {
                guard let cgImage = Self.renderPageToCGImage(page: pageBox.page, maxDimension: maxDim) else {
                    return nil
                }
                return Self.runVisionOCR(on: cgImage, pageIndex: pageIndex)
            }.value
        }
        inFlightOCR[key] = task
        let result = await task.value
        inFlightOCR.removeValue(forKey: key)
        if let result {
            saveResult(result, bookURL: bookURL)
        }
        return result
    }

    nonisolated static func renderPageToCGImage(page: PDFPage, maxDimension: CGFloat) -> CGImage? {
        let bounds = page.bounds(for: .cropBox)
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let longest = max(bounds.width, bounds.height)
        // 允许对超大扫描页真正降采样，避免 >1800pt 页面按 1.0 原尺寸光栅化撑爆内存与 ANE/GPU 功耗。
        let scale = min(maxDimension / longest, 3.0)
        let pixelW = max(Int((bounds.width * scale).rounded()), 64)
        let pixelH = max(Int((bounds.height * scale).rounded()), 64)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        ctx.scaleBy(x: CGFloat(pixelW) / bounds.width, y: CGFloat(pixelH) / bounds.height)
        ctx.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
        page.draw(with: .cropBox, to: ctx)
        return ctx.makeImage()
    }

    nonisolated static func runVisionOCR(on cgImage: CGImage, pageIndex: Int) -> PDFOCRPageResult? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP"]
        if #available(iOS 16.0, *) {
            request.automaticallyDetectsLanguage = true
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        let observations = request.results ?? []
        guard !observations.isEmpty else {
            return PDFOCRPageResult(
                pageIndex: pageIndex,
                text: "",
                lines: [],
                recognizedAt: Int64(Date().timeIntervalSince1970 * 1_000)
            )
        }

        // Convert Vision bottom-left origin to top-left origin and sort in top-to-bottom, left-to-right reading order.
        let sorted = observations.compactMap { obs -> PDFOCRLine? in
            guard let top = obs.topCandidates(1).first else { return nil }
            let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let box = obs.boundingBox
            let topY = max(0, min(1, 1.0 - box.origin.y - box.height))
            return PDFOCRLine(
                text: trimmed,
                x: Double(box.origin.x),
                y: Double(topY),
                width: Double(box.width),
                height: Double(box.height)
            )
        }.sorted { lhs, rhs in
            if abs(lhs.y - rhs.y) > max(min(lhs.height, rhs.height) * 0.55, 0.012) {
                return lhs.y < rhs.y
            }
            return lhs.x < rhs.x
        }

        let fullText = sorted.map(\.text).joined(separator: "\n")
        return PDFOCRPageResult(
            pageIndex: pageIndex,
            text: fullText,
            lines: sorted,
            recognizedAt: Int64(Date().timeIntervalSince1970 * 1_000)
        )
    }
    #endif
}
