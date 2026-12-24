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
                    let insetX = CGFloat(cg.width) * 0.04
                    let insetY = CGFloat(cg.height) * 0.03
                    let rect = CGRect(
                        x: insetX,
                        y: insetY,
                        width: max(1, CGFloat(cg.width) - insetX * 2),
                        height: max(1, CGFloat(cg.height) - insetY * 2)
                    )
                    if let cropped = cg.cropping(to: rect) {
                        img = UIImage(cgImage: cropped, scale: img.scale, orientation: img.imageOrientation)
                    }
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

    func detectPanels(url: URL, isRTL: Bool) async -> [CGRect] {
        let key = "\(url.path)|rtl:\(isRTL ? 1 : 0)"
        if let cached = panelCache[key] {
            return cached
        }
        let detected = await Task.detached(priority: .userInitiated) {
            guard let img = Self.downsampleImage(at: url, maxPixelSize: 640),
                  let cgImage = img.cgImage else {
                return [CGRect(x: 0, y: 0, width: 1, height: 1)]
            }
            return ComicPanelDetector.detectPanels(in: cgImage, isRTL: isRTL)
        }.value
        if panelCache.count >= 40 {
            panelCache.removeAll()
        }
        panelCache[key] = detected
        return detected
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

    @State private var pageURLs: [URL] = []
    @State private var currentPageIndex: Int = 0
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
    @State private var progressSaveTask: Task<Void, Never>? = nil
    @State private var panelDetectTask: Task<Void, Never>? = nil
    @State private var scrubbingPage: Double? = nil

    private var targetMaxPixelSize: Int {
        let screenMax = Int(max(UIScreen.main.bounds.width, UIScreen.main.bounds.height) * UIScreen.main.scale)
        return PureReadPowerPolicy.shouldThrottleHeavyWork ? min(1440, max(960, screenMax)) : min(2160, max(1280, screenMax))
    }

    private var singlePageLoadKey: String {
        guard pageURLs.indices.contains(currentPageIndex) else { return "" }
        return "\(pageURLs[currentPageIndex].path)|\(cropWhiteBorders)|\(preset.rawValue)|\(targetMaxPixelSize)"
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
                                    if currentPageIndex != idx {
                                        currentPageIndex = idx
                                    }
                                }
                            }
                        }
                    }
                    .onChange(of: webtoonScrollToken) { _ in
                        withAnimation(PRMotion.standard) {
                            proxy.scrollTo(currentPageIndex, anchor: .top)
                        }
                    }
                    .onTapGesture {
                        showChrome.toggle()
                    }
                }
            } else {
                // 单页或智能分格导览视图（支持 RTL/LTR 左右滑动与三分点击、累进缩放 + 放大拖拽）
                GeometryReader { geo in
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
                    if let rawImg = cachedImg {
                        let displayed = guidedMode ? croppedPanelImage(from: rawImg) : rawImg
                        Image(uiImage: displayed)
                            .resizable()
                            .scaledToFit()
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
                                        } else if pageDragX != 0 || abs(value.translation.width) > abs(value.translation.height) * 1.25 {
                                            let next = isRTL ? value.translation.width > 0 : value.translation.width < 0
                                            let target = currentPageIndex + (next ? 1 : -1)
                                            let canTurn = guidedMode || pageURLs.indices.contains(target)
                                            pageDragX = reduceMotion ? 0 : value.translation.width * (canTurn ? 1 : 0.24)
                                        }
                                    }
                                    .onEnded { value in
                                        if zoomScale > 1.02 {
                                            lastPanOffset = panOffset
                                        } else {
                                            let dx = value.translation.width
                                            let dy = value.translation.height
                                            let predicted = value.predictedEndTranslation.width
                                            withAnimation(PRMotion.snappy) {
                                                pageDragX = 0
                                            }
                                            guard abs(dx) > abs(dy) * 1.25, dx * predicted > 0,
                                                  abs(dx) > 42 || abs(predicted) > 100 else { return }
                                            let goNext = isRTL ? (dx > 0) : (dx < 0)
                                            if guidedMode {
                                                if goNext { advanceGuidedPanel() } else { retreatGuidedPanel() }
                                            } else {
                                                goToPage(currentPageIndex + (goNext ? 1 : -1))
                                            }
                                        }
                                    }
                            )
                            .onTapGesture(count: 2) {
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
                                    goToPage(currentPageIndex + (goNext ? 1 : -1))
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
                    // 轻量预热下一页单页图
                    let nextIdx = currentPageIndex + 1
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
                    }
                    .buttonStyle(PureReadPressStyle())
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .readingChromeSurface(separator: .bottom)
                    .transition(PRMotion.chromeTransition(.top, safeAreaInset: geo.safeAreaInsets.top, reduceMotion: reduceMotion))
                }

                Spacer(minLength: 0)

                if showChrome {
                    VStack(spacing: 10) {
                        HStack(spacing: 8) {
                            Toggle("条漫连滚", isOn: $isVerticalWebtoon)
                                .toggleStyle(.button)
                                .font(.caption)
                                .disabled(guidedMode)
                            Toggle("智能分格", isOn: $guidedMode)
                                .toggleStyle(.button)
                                .font(.caption)
                            Toggle("去白边", isOn: $cropWhiteBorders)
                                .toggleStyle(.button)
                                .font(.caption)
                            Toggle(isRTL ? "RTL" : "LTR", isOn: $isRTL)
                                .toggleStyle(.button)
                                .font(.caption)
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

            PureReadDampedEdgeBackOverlay(enabled: true, allowRightEdge: true) {
                dismiss()
            }
            .ignoresSafeArea()
        }
        .navigationBarBackButtonHidden(true)
        .readingHideNavBar()
        .readingHideTabBar()
        .onAppear {
            container.isReaderPresented = true
            PureReadCrashReporter.shared.setBreadcrumb("comic.open 《\(book.name)》 page=\(book.currentChapterIndex + 1)")
            PureReadDiagnostics.shared.record(.info, category: "reader", message: "打开漫画：《\(book.name)》")
        }
        .onDisappear {
            progressSaveTask?.cancel()
            panelDetectTask?.cancel()
            let finalIdx = currentPageIndex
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
            container.isReaderPresented = false
            PureReadCrashReporter.shared.setBreadcrumb("bookshelf")
        }
        .task {
            pageURLs = await container.localBookStore.comicPageURLs(bookUrl: book.bookUrl)
            currentPageIndex = min(max(0, book.currentChapterIndex), max(0, pageURLs.count - 1))
            if guidedMode {
                schedulePanelDetection()
            }
        }
        .onChange(of: currentPageIndex) { idx in
            activeSinglePageImage = nil
            if guidedMode {
                schedulePanelDetection()
            }
            progressSaveTask?.cancel()
            progressSaveTask = Task {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { return }
                try? await container.libraryStore.updateReadingProgress(
                    bookUrl: book.bookUrl,
                    chapterIndex: idx,
                    chapterPosition: 0,
                    chapterTitle: "第 \(idx + 1) 页"
                )
            }
        }
        .onChange(of: guidedMode) { enabled in
            if enabled {
                schedulePanelDetection()
            } else {
                panelDetectTask?.cancel()
            }
        }
        .onChange(of: isRTL) { _ in
            if guidedMode {
                schedulePanelDetection()
            }
        }
    }

    private func schedulePanelDetection() {
        panelDetectTask?.cancel()
        guard guidedMode, pageURLs.indices.contains(currentPageIndex) else {
            currentPanels = [CGRect(x: 0, y: 0, width: 1, height: 1)]
            currentPanelIndex = 0
            return
        }
        let targetURL = pageURLs[currentPageIndex]
        let rtl = isRTL
        panelDetectTask = Task {
            let panels = await PureReadComicImagePipeline.shared.detectPanels(url: targetURL, isRTL: rtl)
            guard !Task.isCancelled else { return }
            currentPanels = panels
            currentPanelIndex = 0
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
            goToPage(currentPageIndex - 1)
            currentPanelIndex = max(0, currentPanels.count - 1)
        } else {
            Toast.show("已是第一页")
        }
    }

    private func goToPage(_ target: Int) {
        guard pageURLs.indices.contains(target) else { return }
        zoomScale = 1.0
        lastZoomScale = 1.0
        panOffset = .zero
        lastPanOffset = .zero
        pageDragX = 0
        currentPageIndex = target
        if isVerticalWebtoon && !guidedMode {
            webtoonScrollToken = UUID()
        }
    }
}
