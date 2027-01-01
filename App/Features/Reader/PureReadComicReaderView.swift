import ImageIO
import PureReadFoundation
import PureReadModels
import SwiftUI
import UIKit

/// 漫画页异步降采样与增强缓存：彻底避免在 SwiftUI `body` 中主线程同步读盘、全分辨率解码与 CoreImage 滤镜重算。
@MainActor
private final class PureReadComicImagePipeline {
    static let shared = PureReadComicImagePipeline()

    private let imageCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 18
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var panelCache: [String: [CGRect]] = [:]

    private init() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.imageCache.removeAllObjects()
                self?.panelCache.removeAll()
            }
        }
    }

    func cacheKey(url: URL, cropWhiteBorders: Bool, preset: ComicEnhancementPreset, maxPixelSize: Int) -> String {
        "\(url.path)|c:\(cropWhiteBorders ? 1 : 0)|p:\(preset.rawValue)|m:\(maxPixelSize)"
    }

    func cachedImage(url: URL, cropWhiteBorders: Bool, preset: ComicEnhancementPreset, maxPixelSize: Int) -> UIImage? {
        let key = cacheKey(url: url, cropWhiteBorders: cropWhiteBorders, preset: preset, maxPixelSize: maxPixelSize) as NSString
        return imageCache.object(forKey: key)
    }

    func loadImage(
        url: URL,
        cropWhiteBorders: Bool,
        preset: ComicEnhancementPreset,
        maxPixelSize: Int
    ) async -> UIImage? {
        let keyStr = cacheKey(url: url, cropWhiteBorders: cropWhiteBorders, preset: preset, maxPixelSize: maxPixelSize)
        if let cached = imageCache.object(forKey: keyStr as NSString) {
            return cached
        }
        if let existing = inFlight[keyStr] {
            return await existing.value
        }
        let task = Task<UIImage?, Never> {
            let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                guard var img = Self.downsampleImage(at: url, maxPixelSize: maxPixelSize) else { return nil }
                if cropWhiteBorders, let cg = img.cgImage {
                    let cropped = Self.applyWhiteBorderCrop(to: cg)
                    img = UIImage(cgImage: cropped, scale: img.scale, orientation: img.imageOrientation)
                }
                if preset == .original {
                    return img
                }
                return ComicImageEnhancer.enhance(img, preset: preset)
            }.value
            return decoded
        }
        inFlight[keyStr] = task
        let result = await task.value
        inFlight.removeValue(forKey: keyStr)
        if let result {
            let cost = Int(result.size.width * result.scale * result.size.height * result.scale * 4)
            imageCache.setObject(result, forKey: keyStr as NSString, cost: max(1, cost))
        }
        return result
    }

    func detectPanels(url: URL, isRTL: Bool, cropWhiteBorders: Bool) async -> [CGRect] {
        let key = "\(url.path)|rtl:\(isRTL ? 1 : 0)|c:\(cropWhiteBorders ? 1 : 0)"
        if let cached = panelCache[key] {
            return cached
        }
        let detected = await Task.detached(priority: .userInitiated) {
            guard let img = Self.downsampleImage(at: url, maxPixelSize: 640),
                  let cgImage = img.cgImage else {
                return [CGRect(x: 0, y: 0, width: 1, height: 1)]
            }
            let targetCG = cropWhiteBorders ? Self.applyWhiteBorderCrop(to: cgImage) : cgImage
            return ComicPanelDetector.detectPanels(in: targetCG, isRTL: isRTL)
        }.value
        if panelCache.count >= 40 {
            panelCache.removeAll()
        }
        panelCache[key] = detected
        return detected
    }

    private nonisolated static func applyWhiteBorderCrop(to cg: CGImage) -> CGImage {
        let insetX = CGFloat(cg.width) * 0.04
        let insetY = CGFloat(cg.height) * 0.03
        let rect = CGRect(
            x: insetX,
            y: insetY,
            width: max(1, CGFloat(cg.width) - insetX * 2),
            height: max(1, CGFloat(cg.height) - insetY * 2)
        )
        return cg.cropping(to: rect) ?? cg
    }

    private nonisolated static func downsampleImage(at url: URL, maxPixelSize: Int) -> UIImage? {
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(256, maxPixelSize)
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cg)
    }
}

private struct PureReadComicAsyncPageCell: View {
    let url: URL
    let cropWhiteBorders: Bool
    let preset: ComicEnhancementPreset
    let maxPixelSize: Int

    @State private var image: UIImage? = nil

    private var loadKey: String {
        "\(url.path)|\(cropWhiteBorders)|\(preset.rawValue)|\(maxPixelSize)"
    }

    var body: some View {
        Group {
            if let img = image ?? PureReadComicImagePipeline.shared.cachedImage(
                url: url,
                cropWhiteBorders: cropWhiteBorders,
                preset: preset,
                maxPixelSize: maxPixelSize
            ) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .frame(maxWidth: .infinity)
                    .frame(height: 420)
                    .overlay { ProgressView().tint(.white.opacity(0.6)) }
            }
        }
        .task(id: loadKey) {
            let loaded = await PureReadComicImagePipeline.shared.loadImage(
                url: url,
                cropWhiteBorders: cropWhiteBorders,
                preset: preset,
                maxPixelSize: maxPixelSize
            )
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

/// 漫画专用阅读器：支持条漫连滚 / 单页 / 智能分格导览（`ComicPanelDetector`）与 CoreImage 画质增强（`ComicImageEnhancer`）。
struct PureReadComicReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    var usesNavigationPush: Bool = false

    @State private var pageURLs: [URL] = []
    @State private var currentPageIndex: Int = 0
    @State private var hasFinishedInitialRestore: Bool = false
    @State private var pendingWebtoonRestoreIndex: Int? = nil
    @State private var selectLastPanelOnLoad: Bool = false
    @State private var isVerticalWebtoon: Bool = true
    @State private var isRTL: Bool = true
    @State private var preset: ComicEnhancementPreset = .original
    @State private var guidedMode: Bool = false
    @State private var cropWhiteBorders: Bool = false
    @State private var dimOpacity: Double = 0.0
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var pageDragX: CGFloat = 0
    @State private var webtoonScrollToken = UUID()
    @State private var currentPanels: [CGRect] = []
    @State private var currentPanelIndex: Int = 0
    @State private var showChrome: Bool = true
    @State private var activeSinglePageImage: UIImage? = nil
    @State private var activeSecondPageImage: UIImage? = nil
    @AppStorage("pureread.comicDualPageSpread") private var dualPageSpread: Bool = false
    @State private var progressSaveTask: Task<Void, Never>? = nil
    @State private var panelDetectTask: Task<Void, Never>? = nil
    @State private var scrubbingPage: Double? = nil

    @AppStorage("pureread.comicVolumeKeyEnabled") private var volumeKeyEnabled: Bool = true
    @AppStorage("pureread.comicDoubleTapZoomEnabled") private var doubleTapZoomEnabled: Bool = true
    @AppStorage("pureread.comicAutoScrollSpeed") private var autoScrollSpeed: Double = 48.0
    @State private var isAutoScrolling: Bool = false
    @State private var isAutoScrollPaused: Bool = false

    private var targetMaxPixelSize: Int {
        let screenMax = Int(max(UIScreen.main.bounds.width, UIScreen.main.bounds.height) * UIScreen.main.scale)
        return PureReadPowerPolicy.shouldThrottleHeavyWork ? min(1440, max(960, screenMax)) : min(2160, max(1280, screenMax))
    }

    private var singlePageLoadKey: String {
        guard pageURLs.indices.contains(currentPageIndex) else { return "" }
        return "\(pageURLs[currentPageIndex].path)|\(dualPageSpread)|\(cropWhiteBorders)|\(preset.rawValue)|\(targetMaxPixelSize)"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if pageURLs.isEmpty {
                VStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text("正在加载漫画图包…").font(.caption).foregroundStyle(.white.opacity(0.75))
                }
            } else if isVerticalWebtoon && !guidedMode {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(pageURLs.enumerated()), id: \.offset) { idx, url in
                                PureReadComicAsyncPageCell(
                                    url: url,
                                    cropWhiteBorders: cropWhiteBorders,
                                    preset: preset,
                                    maxPixelSize: targetMaxPixelSize
                                )
                                .id(idx)
                                .onAppear {
                                    guard hasFinishedInitialRestore, pendingWebtoonRestoreIndex == nil else { return }
                                    if currentPageIndex != idx {
                                        currentPageIndex = idx
                                    }
                                }
                            }
                        }
                        .background(
                            PureReadWebtoonAutoScrollDriver(
                                isRunning: isAutoScrolling,
                                isPaused: isAutoScrollPaused || showChrome,
                                speedPointsPerSecond: autoScrollSpeed,
                                onUserDragPause: {
                                    if isAutoScrolling && !isAutoScrollPaused {
                                        isAutoScrollPaused = true
                                    }
                                },
                                onReachedBottom: {
                                    isAutoScrolling = false
                                    isAutoScrollPaused = false
                                    Toast.show("已自动滚动至末页")
                                }
                            )
                            .frame(width: 0, height: 0)
                        )
                    }
                    .onAppear {
                        let restoreTarget = pendingWebtoonRestoreIndex ?? currentPageIndex
                        guard pageURLs.indices.contains(restoreTarget) else {
                            pendingWebtoonRestoreIndex = nil
                            hasFinishedInitialRestore = !pageURLs.isEmpty
                            return
                        }
                        pendingWebtoonRestoreIndex = restoreTarget
                        Task { @MainActor in
                            await Task.yield()
                            proxy.scrollTo(restoreTarget, anchor: .top)
                            try? await Task.sleep(nanoseconds: 80_000_000)
                            if pendingWebtoonRestoreIndex == restoreTarget {
                                proxy.scrollTo(restoreTarget, anchor: .top)
                                pendingWebtoonRestoreIndex = nil
                            }
                            hasFinishedInitialRestore = true
                        }
                    }
                    .onChange(of: webtoonScrollToken) { _ in
                        let target = pendingWebtoonRestoreIndex ?? currentPageIndex
                        guard pageURLs.indices.contains(target) else {
                            pendingWebtoonRestoreIndex = nil
                            hasFinishedInitialRestore = !pageURLs.isEmpty
                            return
                        }
                        pendingWebtoonRestoreIndex = target
                        withAnimation(PRMotion.standard) {
                            proxy.scrollTo(target, anchor: .top)
                        }
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 120_000_000)
                            if pendingWebtoonRestoreIndex == target {
                                pendingWebtoonRestoreIndex = nil
                            }
                            hasFinishedInitialRestore = true
                        }
                    }
                    .onTapGesture {
                        showChrome.toggle()
                    }
                }
            } else {
                // 单页、双页对开或智能分格导览视图（支持 RTL/LTR 左右滑动与三分点击、累进缩放 + 放大拖拽）
                GeometryReader { geo in
                    let useSpread = dualPageSpread && !guidedMode && geo.size.width > geo.size.height
                    let pageStep = useSpread ? 2 : 1
                    let cachedImg: UIImage? = {
                        if let activeSinglePageImage { return activeSinglePageImage }
                        guard pageURLs.indices.contains(currentPageIndex) else { return nil }
                        return PureReadComicImagePipeline.shared.cachedImage(
                            url: pageURLs[currentPageIndex],
                            cropWhiteBorders: cropWhiteBorders,
                            preset: preset,
                            maxPixelSize: targetMaxPixelSize
                        )
                    }()
                    let secondImg: UIImage? = {
                        guard useSpread, pageURLs.indices.contains(currentPageIndex + 1) else { return nil }
                        if let activeSecondPageImage { return activeSecondPageImage }
                        return PureReadComicImagePipeline.shared.cachedImage(
                            url: pageURLs[currentPageIndex + 1],
                            cropWhiteBorders: cropWhiteBorders,
                            preset: preset,
                            maxPixelSize: targetMaxPixelSize
                        )
                    }()
                    if let rawImg = cachedImg {
                        let displayed = guidedMode ? croppedPanelImage(from: rawImg) : rawImg
                        Group {
                            if useSpread, let rightOrLeftPartner = secondImg {
                                HStack(spacing: 2) {
                                    if isRTL {
                                        Image(uiImage: rightOrLeftPartner).resizable().scaledToFit()
                                        Image(uiImage: displayed).resizable().scaledToFit()
                                    } else {
                                        Image(uiImage: displayed).resizable().scaledToFit()
                                        Image(uiImage: rightOrLeftPartner).resizable().scaledToFit()
                                    }
                                }
                            } else {
                                Image(uiImage: displayed)
                                    .resizable()
                                    .scaledToFit()
                            }
                        }
                            .scaleEffect(zoomScale)
                            .offset(
                                x: zoomScale > 1.02 ? panOffset.width : pageDragX,
                                y: zoomScale > 1.02 ? panOffset.height : 0
                            )
                            .frame(width: geo.size.width, height: geo.size.height)
                            .contentShape(Rectangle())
                            .gesture(
                                MagnificationGesture()
                                    .onChanged { val in
                                        zoomScale = min(max(1.0, lastZoomScale * val), 3.5)
                                    }
                                    .onEnded { _ in
                                        if zoomScale <= 1.02 {
                                            withAnimation(PRMotion.snappy) {
                                                zoomScale = 1.0
                                                lastZoomScale = 1.0
                                                panOffset = .zero
                                                lastPanOffset = .zero
                                            }
                                        } else {
                                            lastZoomScale = zoomScale
                                        }
                                    }
                            )
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 12)
                                    .onChanged { value in
                                        if zoomScale > 1.02 {
                                            let maxX = geo.size.width * (zoomScale - 1) * 0.55
                                            let maxY = geo.size.height * (zoomScale - 1) * 0.55
                                            panOffset = CGSize(
                                                width: min(maxX, max(-maxX, lastPanOffset.width + value.translation.width)),
                                                height: min(maxY, max(-maxY, lastPanOffset.height + value.translation.height))
                                            )
                                        } else {
                                            let edgeZone = PureReadEdgeBackSettings.edgeZoneWidth
                                            let isLeftEdgeBack = value.startLocation.x <= edgeZone && value.translation.width > 0
                                            let isRightEdgeBack = PureReadEdgeBackSettings.isEnabled
                                                && PureReadEdgeBackSettings.allowBothSides
                                                && value.startLocation.x >= geo.size.width - edgeZone
                                                && value.translation.width < 0
                                            guard !isLeftEdgeBack && !isRightEdgeBack else {
                                                if pageDragX != 0 { pageDragX = 0 }
                                                return
                                            }
                                            if pageDragX != 0 || abs(value.translation.width) > abs(value.translation.height) * 1.25 {
                                                let next = isRTL ? value.translation.width > 0 : value.translation.width < 0
                                                let target = currentPageIndex + (next ? pageStep : -pageStep)
                                                let canTurn = guidedMode || pageURLs.indices.contains(target) || (next && currentPageIndex < pageURLs.count - 1) || (!next && currentPageIndex > 0)
                                                pageDragX = reduceMotion ? 0 : value.translation.width * (canTurn ? 1 : 0.24)
                                            }
                                        }
                                    }
                                    .onEnded { value in
                                        if zoomScale > 1.02 {
                                            lastPanOffset = panOffset
                                        } else {
                                            let edgeZone = PureReadEdgeBackSettings.edgeZoneWidth
                                            let isLeftEdgeBack = value.startLocation.x <= edgeZone && value.translation.width > 0
                                            let isRightEdgeBack = PureReadEdgeBackSettings.isEnabled
                                                && PureReadEdgeBackSettings.allowBothSides
                                                && value.startLocation.x >= geo.size.width - edgeZone
                                                && value.translation.width < 0
                                            let dx = value.translation.width
                                            let dy = value.translation.height
                                            let predicted = value.predictedEndTranslation.width
                                            withAnimation(PRMotion.snappy) {
                                                pageDragX = 0
                                            }
                                            guard !isLeftEdgeBack && !isRightEdgeBack else { return }
                                            guard abs(dx) > abs(dy) * 1.25, dx * predicted > 0,
                                                  abs(dx) > 42 || abs(predicted) > 100 else { return }
                                            let goNext = isRTL ? (dx > 0) : (dx < 0)
                                            if guidedMode {
                                                if goNext { advanceGuidedPanel() } else { retreatGuidedPanel() }
                                            } else {
                                                goToPage(currentPageIndex + (goNext ? pageStep : -pageStep))
                                            }
                                        }
                                    }
                            )
                            .onTapGesture(count: 2) {
                                guard doubleTapZoomEnabled else { return }
                                withAnimation(PRMotion.snappy) {
                                    if zoomScale > 1.1 {
                                        zoomScale = 1.0
                                        lastZoomScale = 1.0
                                        panOffset = .zero
                                        lastPanOffset = .zero
                                    } else {
                                        zoomScale = 2.0
                                        lastZoomScale = 2.0
                                    }
                                }
                            }
                            .readingSpatialTap { location in
                                let nx = location.x / max(1, geo.size.width)
                                if nx > 0.34 && nx < 0.66 {
                                    showChrome.toggle()
                                    return
                                }
                                if showChrome {
                                    showChrome = false
                                    return
                                }
                                let tappedRight = nx >= 0.66
                                let goNext = isRTL ? !tappedRight : tappedRight
                                if guidedMode {
                                    if goNext { advanceGuidedPanel() } else { retreatGuidedPanel() }
                                } else {
                                    goToPage(currentPageIndex + (goNext ? pageStep : -pageStep))
                                }
                            }
                    } else {
                        ProgressView().tint(.white)
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                .task(id: singlePageLoadKey) {
                    guard pageURLs.indices.contains(currentPageIndex) else { return }
                    let targetURL = pageURLs[currentPageIndex]
                    let img = await PureReadComicImagePipeline.shared.loadImage(
                        url: targetURL,
                        cropWhiteBorders: cropWhiteBorders,
                        preset: preset,
                        maxPixelSize: targetMaxPixelSize
                    )
                    guard !Task.isCancelled else { return }
                    activeSinglePageImage = img
                    let nextIdx = currentPageIndex + 1
                    if dualPageSpread, pageURLs.indices.contains(nextIdx) {
                        let partner = await PureReadComicImagePipeline.shared.loadImage(
                            url: pageURLs[nextIdx],
                            cropWhiteBorders: cropWhiteBorders,
                            preset: preset,
                            maxPixelSize: targetMaxPixelSize
                        )
                        if !Task.isCancelled {
                            activeSecondPageImage = partner
                        }
                    } else {
                        activeSecondPageImage = nil
                        if pageURLs.indices.contains(nextIdx), !PureReadPowerPolicy.shouldThrottleHeavyWork {
                            let nextURL = pageURLs[nextIdx]
                            let crop = cropWhiteBorders
                            let p = preset
                            let px = targetMaxPixelSize
                            Task {
                                _ = await PureReadComicImagePipeline.shared.loadImage(
                                    url: nextURL,
                                    cropWhiteBorders: crop,
                                    preset: p,
                                    maxPixelSize: px
                                )
                            }
                        }
                    }
                }
            }

            if dimOpacity > 0.02 {
                Color.black.opacity(dimOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            GeometryReader { geo in
                VStack {
                    if showChrome {
                    HStack(spacing: 12) {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.backward")
                                .font(.title3.weight(.semibold))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("返回")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(book.name)
                                .font(.system(.headline, design: .serif).weight(.semibold))
                                .lineLimit(1)
                            let displayPage = scrubbingPage.map { Int($0.rounded()) } ?? currentPageIndex
                            Text(guidedMode
                                 ? "第 \(displayPage + 1)/\(max(1, pageURLs.count)) 页 · 分格 \(currentPanelIndex + 1)/\(max(1, currentPanels.count))"
                                 : "第 \(displayPage + 1) / \(max(1, pageURLs.count)) 页")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Menu {
                            ForEach(ComicEnhancementPreset.allCases) { item in
                                Button {
                                    preset = item
                                } label: {
                                    Label(item.title, systemImage: item.systemImage)
                                }
                            }
                        } label: {
                            Label(preset.title, systemImage: "sparkles")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)

                        Menu {
                            Toggle(isOn: $volumeKeyEnabled) {
                                Label("音量键翻页", systemImage: "speaker.wave.2")
                            }
                            Toggle(isOn: $doubleTapZoomEnabled) {
                                Label("双击缩放", systemImage: "plus.magnifyingglass")
                            }
                            if isVerticalWebtoon && !guidedMode {
                                Divider()
                                Button {
                                    toggleWebtoonAutoScroll()
                                } label: {
                                    Label(
                                        isAutoScrolling ? "停止自动滚屏" : "开启条漫自动滚屏",
                                        systemImage: isAutoScrolling ? "stop.circle" : "arrow.down.circle"
                                    )
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.title3)
                                .frame(width: 36, height: 36)
                        }
                        .accessibilityLabel("更多漫画设置")
                    }
                    .buttonStyle(PureReadPressStyle())
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .readingChromeSurface(separator: .bottom)
                    .transition(PRMotion.chromeTransition(.top, safeAreaInset: geo.safeAreaInsets.top, reduceMotion: reduceMotion))
                }

                Spacer(minLength: 0)

                if isAutoScrolling && isVerticalWebtoon && !guidedMode && !showChrome {
                    HStack(spacing: 12) {
                        Button {
                            PRHaptics.selection()
                            isAutoScrollPaused.toggle()
                        } label: {
                            Image(systemName: isAutoScrollPaused ? "play.fill" : "pause.fill")
                                .font(.footnote.weight(.semibold))
                                .frame(width: 28, height: 28)
                        }
                        .accessibilityLabel(isAutoScrollPaused ? "继续自动滚屏" : "暂停自动滚屏")

                        Button {
                            autoScrollSpeed = max(16, autoScrollSpeed - 12)
                        } label: {
                            Image(systemName: "minus")
                                .font(.caption.weight(.semibold))
                                .frame(width: 24, height: 24)
                        }
                        .accessibilityLabel("降低滚屏速度")

                        Text("\(Int(autoScrollSpeed.rounded())) pt/s")
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .frame(minWidth: 52)

                        Button {
                            autoScrollSpeed = min(140, autoScrollSpeed + 12)
                        } label: {
                            Image(systemName: "plus")
                                .font(.caption.weight(.semibold))
                                .frame(width: 24, height: 24)
                        }
                        .accessibilityLabel("加快滚屏速度")

                        Button {
                            PRHaptics.selection()
                            isAutoScrolling = false
                            isAutoScrollPaused = false
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.bold))
                                .frame(width: 24, height: 24)
                        }
                        .accessibilityLabel("关闭自动滚屏")
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .environment(\.colorScheme, .dark)
                    .padding(.bottom, max(16, geo.safeAreaInsets.bottom + 8))
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                if showChrome {
                    VStack(spacing: 10) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                Toggle("条漫连滚", isOn: $isVerticalWebtoon)
                                    .toggleStyle(.button)
                                    .font(.caption)
                                    .disabled(guidedMode)
                                if isVerticalWebtoon && !guidedMode {
                                    Button {
                                        toggleWebtoonAutoScroll()
                                    } label: {
                                        Label(isAutoScrolling ? "滚屏中" : "自动滚屏", systemImage: isAutoScrolling ? "pause.circle.fill" : "arrow.down.circle")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(isAutoScrolling ? ReadingTheme.accent : nil)
                                }
                                Toggle("智能分格", isOn: $guidedMode)
                                    .toggleStyle(.button)
                                    .font(.caption)
                                if !isVerticalWebtoon && !guidedMode {
                                    Toggle("横屏双页", isOn: $dualPageSpread)
                                        .toggleStyle(.button)
                                        .font(.caption)
                                }
                                Toggle("去白边", isOn: $cropWhiteBorders)
                                    .toggleStyle(.button)
                                    .font(.caption)
                                Toggle(isRTL ? "RTL" : "LTR", isOn: $isRTL)
                                    .toggleStyle(.button)
                                    .font(.caption)
                            }
                        }
                        if isVerticalWebtoon && !guidedMode && isAutoScrolling {
                            HStack(spacing: 8) {
                                Image(systemName: "hare").font(.caption2).foregroundStyle(.secondary)
                                Slider(value: $autoScrollSpeed, in: 16...140, step: 4)
                                Text("滚速 \(Int(autoScrollSpeed.rounded()))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        HStack(spacing: 8) {
                            Image(systemName: "sun.min").font(.caption2).foregroundStyle(.secondary)
                            Slider(value: $dimOpacity, in: 0...0.6)
                            Text("暗化 \(Int(dimOpacity * 100))%").font(.caption2).foregroundStyle(.secondary)
                        }
                        HStack {
                            Button("上一页") {
                                goToPage(currentPageIndex - 1)
                            }
                            .disabled(currentPageIndex <= 0)
                            Spacer()
                            if pageURLs.count > 1 {
                                Slider(
                                    value: Binding(
                                        get: { scrubbingPage ?? Double(currentPageIndex) },
                                        set: { scrubbingPage = $0 }
                                    ),
                                    in: 0...Double(pageURLs.count - 1),
                                    step: 1,
                                    onEditingChanged: { editing in
                                        if !editing, let pending = scrubbingPage {
                                            scrubbingPage = nil
                                            goToPage(Int(pending.rounded()))
                                        }
                                    }
                                )
                            }
                            Spacer()
                            Button("下一页") {
                                goToPage(currentPageIndex + 1)
                            }
                            .disabled(currentPageIndex + 1 >= pageURLs.count)
                        }
                        .font(.footnote)
                    }
                    .buttonStyle(PureReadPressStyle())
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .readingChromeSurface(separator: .top)
                    .transition(PRMotion.chromeTransition(.bottom, safeAreaInset: geo.safeAreaInsets.bottom, reduceMotion: reduceMotion))
                }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .animation(PRMotion.adaptive(PRMotion.standard, reduceMotion: reduceMotion), value: showChrome)

            if !usesNavigationPush {
                PureReadDampedEdgeBackOverlay(enabled: true, allowRightEdge: true) {
                    dismiss()
                }
                .ignoresSafeArea()
            }
        }
        .navigationBarBackButtonHidden(true)
        .readingHideNavBar()
        .readingHideTabBar()
        .onAppear {
            container.isReaderPresented = true
            PureReadEdgeBackSettings.suppressGlobalEdgeBack = false
            PureReadCrashReporter.shared.setBreadcrumb("comic.open 《\(book.name)》 page=\(book.currentChapterIndex + 1)")
            PureReadDiagnostics.shared.record(.info, category: "reader", message: "打开漫画：《\(book.name)》")
        }
        .onDisappear {
            PureReadEdgeBackSettings.suppressGlobalEdgeBack = false
            isAutoScrolling = false
            isAutoScrollPaused = false
            progressSaveTask?.cancel()
            panelDetectTask?.cancel()
            if !pageURLs.isEmpty && hasFinishedInitialRestore {
                let finalIdx = min(max(0, currentPageIndex), pageURLs.count - 1)
                let bookUrl = book.bookUrl
                let store = container.libraryStore
                Task {
                    try? await store.updateReadingProgress(
                        bookUrl: bookUrl,
                        chapterIndex: finalIdx,
                        chapterPosition: 0,
                        chapterTitle: "第 \(finalIdx + 1) 页"
                    )
                }
            }
            container.isReaderPresented = false
            PureReadCrashReporter.shared.setBreadcrumb("bookshelf")
        }
        .task {
            let loaded = await container.localBookStore.comicPageURLs(bookUrl: book.bookUrl)
            guard !Task.isCancelled else { return }
            guard !loaded.isEmpty else {
                pageURLs = []
                hasFinishedInitialRestore = false
                return
            }
            let target = min(max(0, book.currentChapterIndex), max(0, loaded.count - 1))
            currentPageIndex = target
            if isVerticalWebtoon && !guidedMode {
                pendingWebtoonRestoreIndex = target
                hasFinishedInitialRestore = false
                pageURLs = loaded
                webtoonScrollToken = UUID()
            } else {
                pendingWebtoonRestoreIndex = nil
                pageURLs = loaded
                hasFinishedInitialRestore = true
                if guidedMode {
                    schedulePanelDetection()
                }
            }
        }
        .onChange(of: currentPageIndex) { idx in
            activeSinglePageImage = nil
            if guidedMode {
                schedulePanelDetection()
            }
            guard hasFinishedInitialRestore, !pageURLs.isEmpty else { return }
            let clampedIdx = min(max(0, idx), pageURLs.count - 1)
            progressSaveTask?.cancel()
            progressSaveTask = Task {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { return }
                try? await container.libraryStore.updateReadingProgress(
                    bookUrl: book.bookUrl,
                    chapterIndex: clampedIdx,
                    chapterPosition: 0,
                    chapterTitle: "第 \(clampedIdx + 1) 页"
                )
            }
        }
        .onChange(of: guidedMode) { enabled in
            if enabled {
                isAutoScrolling = false
                isAutoScrollPaused = false
                pendingWebtoonRestoreIndex = nil
                schedulePanelDetection()
            } else {
                panelDetectTask?.cancel()
                selectLastPanelOnLoad = false
                if isVerticalWebtoon && !pageURLs.isEmpty {
                    pendingWebtoonRestoreIndex = currentPageIndex
                    webtoonScrollToken = UUID()
                }
            }
        }
        .onChange(of: isVerticalWebtoon) { vertical in
            if !vertical {
                isAutoScrolling = false
                isAutoScrollPaused = false
                pendingWebtoonRestoreIndex = nil
            } else if !guidedMode && !pageURLs.isEmpty {
                pendingWebtoonRestoreIndex = currentPageIndex
                webtoonScrollToken = UUID()
            }
        }
        .onChange(of: cropWhiteBorders) { _ in
            if guidedMode {
                schedulePanelDetection()
            }
        }
        .onChange(of: doubleTapZoomEnabled) { enabled in
            if !enabled && zoomScale > 1.02 {
                withAnimation(PRMotion.snappy) {
                    zoomScale = 1.0
                    lastZoomScale = 1.0
                    panOffset = .zero
                    lastPanOffset = .zero
                }
            }
        }
        .onChange(of: isRTL) { _ in
            if guidedMode {
                schedulePanelDetection()
            }
        }
        .readerVolumeKeyTurning(
            isSuspended: showChrome || pageURLs.isEmpty || isAutoScrolling,
            enabledOverride: volumeKeyEnabled
        ) { delta in
            PRHaptics.selection()
            if guidedMode {
                if delta > 0 { advanceGuidedPanel() } else { retreatGuidedPanel() }
            } else {
                goToPage(currentPageIndex + delta)
            }
        }
    }

    private func toggleWebtoonAutoScroll() {
        PRHaptics.selection()
        guard isVerticalWebtoon && !guidedMode else { return }
        if isAutoScrolling {
            isAutoScrolling = false
            isAutoScrollPaused = false
        } else {
            isAutoScrolling = true
            isAutoScrollPaused = false
            showChrome = false
        }
    }

    private func schedulePanelDetection() {
        panelDetectTask?.cancel()
        let wantLastPanel = selectLastPanelOnLoad
        selectLastPanelOnLoad = false
        guard guidedMode, pageURLs.indices.contains(currentPageIndex) else {
            currentPanels = [CGRect(x: 0, y: 0, width: 1, height: 1)]
            currentPanelIndex = 0
            return
        }
        let targetURL = pageURLs[currentPageIndex]
        let rtl = isRTL
        let crop = cropWhiteBorders
        panelDetectTask = Task {
            let panels = await PureReadComicImagePipeline.shared.detectPanels(
                url: targetURL,
                isRTL: rtl,
                cropWhiteBorders: crop
            )
            guard !Task.isCancelled else { return }
            currentPanels = panels
            currentPanelIndex = wantLastPanel ? max(0, panels.count - 1) : 0
        }
    }

    private func croppedPanelImage(from image: UIImage) -> UIImage {
        guard currentPanels.indices.contains(currentPanelIndex), let cg = image.cgImage else { return image }
        let norm = currentPanels[currentPanelIndex]
        let rect = CGRect(
            x: norm.origin.x * CGFloat(cg.width),
            y: norm.origin.y * CGFloat(cg.height),
            width: max(1, norm.size.width * CGFloat(cg.width)),
            height: max(1, norm.size.height * CGFloat(cg.height))
        )
        guard let cropped = cg.cropping(to: rect) else { return image }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }

    private func advanceGuidedPanel() {
        if currentPanelIndex + 1 < currentPanels.count {
            currentPanelIndex += 1
        } else if currentPageIndex + 1 < pageURLs.count {
            goToPage(currentPageIndex + 1)
        } else {
            showChrome.toggle()
        }
    }

    private func retreatGuidedPanel() {
        if currentPanelIndex > 0 {
            currentPanelIndex -= 1
        } else if currentPageIndex > 0 {
            goToPage(currentPageIndex - 1, selectLastPanel: true)
        } else {
            Toast.show("已是第一页")
        }
    }

    private func goToPage(_ target: Int, selectLastPanel: Bool = false) {
        guard pageURLs.indices.contains(target) else { return }
        zoomScale = 1.0
        lastZoomScale = 1.0
        panOffset = .zero
        lastPanOffset = .zero
        pageDragX = 0
        selectLastPanelOnLoad = selectLastPanel
        currentPageIndex = target
        if isVerticalWebtoon && !guidedMode {
            pendingWebtoonRestoreIndex = target
            webtoonScrollToken = UUID()
        }
    }
}

/// 绑定 SwiftUI `ScrollView` 底层 `UIScrollView` 的 60/120Hz `CADisplayLink` 平滑条漫滚屏驱动器。
private struct PureReadWebtoonAutoScrollDriver: UIViewRepresentable {
    let isRunning: Bool
    let isPaused: Bool
    let speedPointsPerSecond: Double
    let onUserDragPause: () -> Void
    let onReachedBottom: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.isHidden = true
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.update(
            anchorView: uiView,
            isRunning: isRunning,
            isPaused: isPaused,
            speedPointsPerSecond: speedPointsPerSecond,
            onUserDragPause: onUserDragPause,
            onReachedBottom: onReachedBottom
        )
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject {
        private nonisolated(unsafe) var displayLink: CADisplayLink?
        private weak var anchorView: UIView?
        private weak var scrollView: UIScrollView?
        private var isRunning: Bool = false
        private var isPaused: Bool = false
        private var speed: Double = 48.0
        private var onUserDragPause: (() -> Void)?
        private var onReachedBottom: (() -> Void)?
        private var lastTimestamp: CFTimeInterval = 0

        deinit {
            displayLink?.invalidate()
            displayLink = nil
        }

        func update(
            anchorView: UIView,
            isRunning: Bool,
            isPaused: Bool,
            speedPointsPerSecond: Double,
            onUserDragPause: @escaping () -> Void,
            onReachedBottom: @escaping () -> Void
        ) {
            self.anchorView = anchorView
            self.isRunning = isRunning
            self.isPaused = isPaused
            self.speed = max(10, min(220, speedPointsPerSecond))
            self.onUserDragPause = onUserDragPause
            self.onReachedBottom = onReachedBottom

            if isRunning && !isPaused {
                resolveScrollViewIfNeeded()
                startIfNeeded()
            } else {
                stop()
            }
        }

        func stop() {
            displayLink?.invalidate()
            displayLink = nil
            lastTimestamp = 0
        }

        private func startIfNeeded() {
            guard displayLink == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
            lastTimestamp = 0
        }

        private func resolveScrollViewIfNeeded() {
            if scrollView != nil { return }
            var current = anchorView?.superview
            while let candidate = current {
                if let sv = candidate as? UIScrollView {
                    scrollView = sv
                    return
                }
                current = candidate.superview
            }
        }

        @objc private func handleDisplayLink(_ link: CADisplayLink) {
            guard isRunning, !isPaused else {
                stop()
                return
            }
            resolveScrollViewIfNeeded()
            guard let sv = scrollView else { return }
            if sv.isTracking || sv.isDragging {
                stop()
                onUserDragPause?()
                return
            }

            let dt: Double
            if lastTimestamp == 0 {
                dt = min(1.0 / 60.0, max(0.004, link.targetTimestamp - link.timestamp))
            } else {
                dt = min(0.05, max(0.001, link.timestamp - lastTimestamp))
            }
            lastTimestamp = link.timestamp

            let maxOffsetY = max(0, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
            guard maxOffsetY > 4 else { return }
            let currentY = sv.contentOffset.y
            if currentY >= maxOffsetY - 1.5 {
                stop()
                onReachedBottom?()
                return
            }
            let nextY = min(maxOffsetY, currentY + CGFloat(speed * dt))
            sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: nextY), animated: false)
        }
    }
}
