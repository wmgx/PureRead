import PureReadFoundation
import PureReadModels
import SwiftUI
import UIKit

/// 漫画专用阅读器：支持条漫连滚 / 单页 / 智能分格导览（`ComicPanelDetector`）与 CoreImage 画质增强（`ComicImageEnhancer`）。
struct PureReadComicReaderView: View {
    @Environment(\.dismiss) private var dismiss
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
                                if let img = loadEnhancedImage(at: url) {
                                    Image(uiImage: img)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(maxWidth: .infinity)
                                        .id(idx)
                                        .onAppear { currentPageIndex = idx }
                                }
                            }
                        }
                    }
                    .onChange(of: webtoonScrollToken) { _ in
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(currentPageIndex, anchor: .top)
                        }
                    }
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.18)) { showChrome.toggle() }
                    }
                }
            } else {
                // 单页或智能分格导览视图（支持 RTL/LTR 左右滑动与三分点击、累进缩放 + 放大拖拽）
                GeometryReader { geo in
                    if pageURLs.indices.contains(currentPageIndex),
                       let rawImg = loadEnhancedImage(at: pageURLs[currentPageIndex]) {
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
                                            withAnimation(.spring(response: 0.25)) {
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
                                        } else if abs(value.translation.width) > abs(value.translation.height) * 1.25 {
                                            pageDragX = value.translation.width * 0.65
                                        }
                                    }
                                    .onEnded { value in
                                        if zoomScale > 1.02 {
                                            lastPanOffset = panOffset
                                        } else {
                                            let dx = value.translation.width
                                            let dy = value.translation.height
                                            let predicted = value.predictedEndTranslation.width
                                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                                pageDragX = 0
                                            }
                                            guard abs(dx) > abs(dy) * 1.25, abs(dx) > 42 || abs(predicted) > 100 else { return }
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
                                withAnimation(.spring(response: 0.25)) {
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
                                    withAnimation(.easeInOut(duration: 0.18)) { showChrome.toggle() }
                                    return
                                }
                                if showChrome {
                                    withAnimation(.easeInOut(duration: 0.18)) { showChrome = false }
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
                    }
                }
            }

            if dimOpacity > 0.02 {
                Color.black.opacity(dimOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            if showChrome {
                VStack {
                    HStack(spacing: 12) {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.left").font(.title3.weight(.semibold))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(book.name).font(.headline).lineLimit(1)
                            Text(guidedMode
                                 ? "第 \(currentPageIndex + 1)/\(max(1, pageURLs.count)) 页 · 分格 \(currentPanelIndex + 1)/\(max(1, currentPanels.count))"
                                 : "第 \(currentPageIndex + 1) / \(max(1, pageURLs.count)) 页")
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
                    .padding()
                    .background(.ultraThinMaterial)

                    Spacer()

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
                            Slider(
                                value: Binding(
                                    get: { Double(currentPageIndex) },
                                    set: { goToPage(Int($0.rounded())) }
                                ),
                                in: 0...Double(max(0, pageURLs.count - 1)),
                                step: 1
                            )
                            Spacer()
                            Button("下一页") {
                                goToPage(currentPageIndex + 1)
                            }
                            .disabled(currentPageIndex + 1 >= pageURLs.count)
                        }
                        .font(.footnote)
                    }
                    .padding()
                    .background(.ultraThinMaterial)
                }
            }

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
            container.isReaderPresented = false
            PureReadCrashReporter.shared.setBreadcrumb("bookshelf")
        }
        .task {
            pageURLs = await container.localBookStore.comicPageURLs(bookUrl: book.bookUrl)
            currentPageIndex = min(max(0, book.currentChapterIndex), max(0, pageURLs.count - 1))
            detectCurrentPagePanels()
        }
        .onChange(of: currentPageIndex) { idx in
            detectCurrentPagePanels()
            Task {
                try? await container.libraryStore.updateReadingProgress(
                    bookUrl: book.bookUrl,
                    chapterIndex: idx,
                    chapterPosition: 0,
                    chapterTitle: "第 \(idx + 1) 页"
                )
            }
        }
        .onChange(of: isRTL) { _ in detectCurrentPagePanels() }
    }

    private func loadEnhancedImage(at url: URL) -> UIImage? {
        guard let data = try? Data(contentsOf: url), var img = UIImage(data: data) else { return nil }
        if cropWhiteBorders, let cg = img.cgImage {
            let insetX = CGFloat(cg.width) * 0.04
            let insetY = CGFloat(cg.height) * 0.03
            let rect = CGRect(x: insetX, y: insetY, width: CGFloat(cg.width) - insetX * 2, height: CGFloat(cg.height) - insetY * 2)
            if let cropped = cg.cropping(to: rect) {
                img = UIImage(cgImage: cropped, scale: img.scale, orientation: img.imageOrientation)
            }
        }
        return ComicImageEnhancer.enhance(img, preset: preset)
    }

    private func detectCurrentPagePanels() {
        guard pageURLs.indices.contains(currentPageIndex),
              let data = try? Data(contentsOf: pageURLs[currentPageIndex]),
              let cgImage = UIImage(data: data)?.cgImage else {
            currentPanels = [CGRect(x: 0, y: 0, width: 1, height: 1)]
            currentPanelIndex = 0
            return
        }
        currentPanels = ComicPanelDetector.detectPanels(in: cgImage, isRTL: isRTL)
        currentPanelIndex = 0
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
            withAnimation { showChrome.toggle() }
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
