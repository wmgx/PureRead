import PDFKit
import PureReadFoundation
import PureReadModels
import SwiftUI
import UIKit

/// 原生 PDFKit 阅读器：支持原色/护眼/反色/深色外观、PDF 大纲目录、站内搜索、加密 PDF 解锁、文本重排预览与端侧 Vision OCR。
struct PureReadPDFReaderView: View {
    enum PDFAppearance: String, CaseIterable, Identifiable {
        case original = "原色"
        case eyeCare = "护眼"
        case inverted = "反色"
        case dark = "深色"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    var usesNavigationPush: Bool = false

    @State private var document: PDFDocument?
    @State private var hasLoadedUnlockedDocument = false
    @State private var currentPageIndex: Int = 0
    @State private var pageCount: Int = 1
    @State private var appearance: PDFAppearance = .original
    @AppStorage("pureread.pdfTwoUpSpread") private var twoUpSpread: Bool = false
    @AppStorage("pureread.pdfSinglePagedMode") private var singlePagedMode: Bool = false
    @State private var isOCRRunning = false
    @State private var ocrText: String? = nil
    @State private var showOCRSheet = false
    @State private var showOutlineSheet = false
    @State private var showSearchSheet = false
    @State private var showReflowSheet = false
    @State private var searchQuery = ""
    @State private var searchHits: [(pageIndex: Int, snippet: String)] = []
    @State private var showPasswordAlert = false
    @State private var pdfPassword = ""
    @State private var showChrome = true
    @State private var jumpToken = UUID()
    @State private var scrubbingPageIndex: Double? = nil
    @State private var progressSaveTask: Task<Void, Never>? = nil
    @State private var pdfSearchTask: Task<Void, Never>? = nil

    private func jumpToPage(_ target: Int) {
        let clamped = min(max(0, target), max(0, pageCount - 1))
        currentPageIndex = clamped
        jumpToken = UUID()
    }

    var body: some View {
        ZStack {
            if let document {
                PureReadPDFKitRepresentable(
                    document: document,
                    pageIndex: $currentPageIndex,
                    jumpToken: jumpToken,
                    twoUpSpread: twoUpSpread,
                    singlePagedMode: singlePagedMode,
                    onToggleChrome: {
                        showChrome.toggle()
                    }
                )
                    .colorInvertIf(appearance == .inverted || appearance == .dark)
                    .ignoresSafeArea()
                    .overlay {
                        if appearance == .eyeCare {
                            Color(red: 0.98, green: 0.86, blue: 0.62)
                                .opacity(0.24)
                                .ignoresSafeArea()
                                .allowsHitTesting(false)
                        } else if appearance == .dark {
                            Color.black
                                .opacity(0.12)
                                .ignoresSafeArea()
                                .allowsHitTesting(false)
                        }
                    }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "doc.richtext")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("无法加载 PDF 文件")
                        .font(.headline)
                    Button("返回") { dismiss() }
                        .readingProminentButtonStyle()
                }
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
                            Text("第 \(currentPageIndex + 1) / \(max(1, pageCount)) 页")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Spacer()

                        Button { showOutlineSheet = true } label: {
                            Image(systemName: "list.bullet")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("目录")
                        .disabled(document == nil)

                        Button { showSearchSheet = true } label: {
                            Image(systemName: "magnifyingglass")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("搜索")
                        .disabled(document == nil)

                        Button {
                            twoUpSpread.toggle()
                        } label: {
                            Image(systemName: twoUpSpread ? "book.fill" : "book")
                                .frame(width: 40, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(twoUpSpread ? "切换为单页模式" : "切换为双页对开")
                        .disabled(document == nil)

                        Menu {
                            Picker("阅读外观", selection: $appearance) {
                                ForEach(PDFAppearance.allCases) { mode in
                                    Text(mode.rawValue).tag(mode)
                                }
                            }
                            Divider()
                            Toggle("双页对开（iPad 横屏推荐）", isOn: $twoUpSpread)
                            Toggle("整页横向翻页", isOn: $singlePagedMode)
                            Divider()
                            Button {
                                showReflowSheet = true
                            } label: {
                                Label("文本重排视图", systemImage: "doc.plaintext")
                            }
                            Button {
                                Task { await runOCRForCurrentPage() }
                            } label: {
                                Label(isOCRRunning ? "OCR 识别中…" : "当前页 Vision OCR", systemImage: "text.viewfinder")
                            }
                            .disabled(isOCRRunning)
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("PDF 选项")
                        .disabled(document == nil)
                    }
                    .buttonStyle(PureReadPressStyle())
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .readingChromeSurface(separator: .bottom)
                    .transition(PRMotion.chromeTransition(.top, safeAreaInset: geo.safeAreaInsets.top, reduceMotion: reduceMotion))
                }

                Spacer(minLength: 0)

                if showChrome {
                    VStack(spacing: 8) {
                        let displayedPage = scrubbingPageIndex.map { Int($0.rounded()) } ?? currentPageIndex
                        if pageCount > 1 {
                            Slider(
                                value: Binding(
                                    get: { scrubbingPageIndex ?? Double(currentPageIndex) },
                                    set: { scrubbingPageIndex = $0 }
                                ),
                                in: 0...Double(pageCount - 1),
                                step: 1,
                                onEditingChanged: { editing in
                                    if !editing, let pending = scrubbingPageIndex {
                                        scrubbingPageIndex = nil
                                        jumpToPage(Int(pending.rounded()))
                                    }
                                }
                            )
                        }
                        HStack {
                            Button("上一页") {
                                jumpToPage(currentPageIndex - 1)
                            }
                            .disabled(currentPageIndex <= 0)
                            Spacer()
                            Text("\(displayedPage + 1) / \(max(1, pageCount))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("下一页") {
                                jumpToPage(currentPageIndex + 1)
                            }
                            .disabled(currentPageIndex + 1 >= pageCount)
                        }
                        .font(.footnote.weight(.medium))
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
                PureReadDampedEdgeBackOverlay(
                    enabled: !showOutlineSheet && !showSearchSheet && !showReflowSheet && !showOCRSheet,
                    allowRightEdge: true
                ) {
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
            PureReadCrashReporter.shared.setBreadcrumb("pdf.open 《\(book.name)》 page=\(book.currentChapterIndex + 1)")
            PureReadDiagnostics.shared.record(.info, category: "reader", message: "打开 PDF：《\(book.name)》")
        }
        .onDisappear {
            PureReadEdgeBackSettings.suppressGlobalEdgeBack = false
            progressSaveTask?.cancel()
            pdfSearchTask?.cancel()
            if hasLoadedUnlockedDocument, let doc = document, !doc.isLocked, doc.pageCount > 0 {
                let finalIdx = min(max(0, currentPageIndex), doc.pageCount - 1)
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
            let url = await container.localBookStore.binaryFileURL(bookUrl: book.bookUrl, ext: "pdf")
            if let doc = PDFDocument(url: url) {
                document = doc
                if doc.isLocked {
                    hasLoadedUnlockedDocument = false
                    showPasswordAlert = true
                } else {
                    pageCount = max(1, doc.pageCount)
                    jumpToPage(book.currentChapterIndex)
                    hasLoadedUnlockedDocument = doc.pageCount > 0
                }
            } else {
                hasLoadedUnlockedDocument = false
                PureReadDiagnostics.shared.record(.error, category: "reader", message: "PDF 打开失败：《\(book.name)》（\(url.lastPathComponent)）")
            }
        }
        .alert("PDF 已加密", isPresented: $showPasswordAlert) {
            SecureField("输入文档密码", text: $pdfPassword)
            Button("解锁") {
                if let doc = document, doc.unlock(withPassword: pdfPassword) {
                    pageCount = max(1, doc.pageCount)
                    jumpToPage(book.currentChapterIndex)
                    hasLoadedUnlockedDocument = doc.pageCount > 0
                    Toast.show("PDF 解锁成功")
                } else {
                    Toast.show("密码不正确", kind: .warning)
                }
            }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: currentPageIndex) { newIdx in
            guard hasLoadedUnlockedDocument, let doc = document, !doc.isLocked, doc.pageCount > 0 else { return }
            let clampedIdx = min(max(0, newIdx), doc.pageCount - 1)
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
        .sheet(isPresented: $showOutlineSheet) { outlineSheet }
        .sheet(isPresented: $showSearchSheet) { searchSheet }
        .sheet(isPresented: $showReflowSheet) { reflowSheet }
        .sheet(isPresented: $showOCRSheet) {
            ReadingNavigationStack {
                ScrollView {
                    Text(ocrText ?? "未识别到文字")
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle("第 \(currentPageIndex + 1) 页 Vision OCR")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("复制全文") {
                            UIPasteboard.general.string = ocrText ?? ""
                            Toast.show("已复制 OCR 识别文本")
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showOCRSheet = false }
                    }
                }
            }
        }
    }

    private var outlineSheet: some View {
        let items = flattenOutline()
        return ReadingNavigationStack {
            List {
                if items.isEmpty {
                    Text("此 PDF 未内嵌大纲目录").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        Button {
                            jumpToPage(item.pageIndex)
                            showOutlineSheet = false
                        } label: {
                            HStack {
                                Text(item.title).font(.subheadline)
                                Spacer()
                                Text("P.\(item.pageIndex + 1)").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("PDF 目录大纲")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { showOutlineSheet = false }
                }
            }
        }
    }

    private var searchSheet: some View {
        ReadingNavigationStack {
            List {
                ForEach(Array(searchHits.enumerated()), id: \.offset) { _, hit in
                    Button {
                        jumpToPage(hit.pageIndex)
                        showSearchSheet = false
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("第 \(hit.pageIndex + 1) 页").font(.caption.weight(.semibold))
                            Text(hit.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
            }
            .searchable(text: $searchQuery, prompt: "在 PDF 全文内搜索")
            .onSubmit(of: .search) { runPDFSearch() }
            .navigationTitle("PDF 内搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { showSearchSheet = false }
                }
            }
        }
    }

    private var reflowSheet: some View {
        let pageText = document?.page(at: currentPageIndex)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ReadingNavigationStack {
            ScrollView {
                Text(pageText.isEmpty ? "当前页无内嵌可提取文本（建议使用 Vision OCR 识别扫描页）" : pageText)
                    .font(.system(size: 18))
                    .lineSpacing(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .navigationTitle("第 \(currentPageIndex + 1) 页文本重排")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showReflowSheet = false }
                }
            }
        }
    }

    private func flattenOutline() -> [(title: String, pageIndex: Int)] {
        guard let doc = document, let root = doc.outlineRoot else { return [] }
        var out: [(String, Int)] = []
        func walk(_ node: PDFOutline, depth: Int) {
            for idx in 0..<node.numberOfChildren {
                guard let child = node.child(at: idx) else { continue }
                let label = String(repeating: "  ", count: depth) + (child.label ?? "章节")
                if let page = child.destination?.page {
                    let pageIdx = doc.index(for: page)
                    if pageIdx != NSNotFound {
                        out.append((label, pageIdx))
                    }
                }
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        return out
    }

    private func runPDFSearch() {
        pdfSearchTask?.cancel()
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let doc = document, !q.isEmpty else { searchHits = []; return }
        let docBox = UncheckedPDFDocumentBox(doc)
        pdfSearchTask = Task {
            let hits: [(pageIndex: Int, snippet: String)] = await Task.detached(priority: .userInitiated) {
                let d = docBox.document
                let selections = d.findString(q, withOptions: .caseInsensitive)
                return selections.prefix(80).compactMap { sel in
                    guard let page = sel.pages.first else { return nil }
                    let idx = d.index(for: page)
                    guard idx != NSNotFound else { return nil }
                    return (idx, sel.string ?? q)
                }
            }.value
            guard !Task.isCancelled else { return }
            searchHits = hits
        }
    }

    private func runOCRForCurrentPage() async {
        guard !isOCRRunning, let page = document?.page(at: currentPageIndex) else { return }
        isOCRRunning = true
        defer { isOCRRunning = false }
        let pageBox = PDFVisionOCRService.UncheckedPDFPageBox(page)
        if let result = await PDFVisionOCRService.shared.recognize(pageBox: pageBox, bookURL: book.bookUrl, pageIndex: currentPageIndex) {
            ocrText = result.text.isEmpty ? "（当前页未检测到可读文字）" : result.text
            showOCRSheet = true
        } else {
            Toast.show("OCR 识别失败，请稍后重试", kind: .warning)
        }
    }
}

private final class UncheckedPDFDocumentBox: @unchecked Sendable {
    let document: PDFDocument
    init(_ document: PDFDocument) { self.document = document }
}

private extension View {
    @ViewBuilder
    func colorInvertIf(_ condition: Bool) -> some View {
        if condition {
            self.colorInvert()
        } else {
            self
        }
    }
}

private struct PureReadPDFKitRepresentable: UIViewRepresentable {
    let document: PDFDocument
    @Binding var pageIndex: Int
    let jumpToken: UUID
    let twoUpSpread: Bool
    let singlePagedMode: Bool
    let onToggleChrome: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        @Binding var pageIndex: Int
        var onToggleChrome: () -> Void
        var lastJumpToken: UUID?
        weak var pdfView: PDFView?

        init(pageIndex: Binding<Int>, onToggleChrome: @escaping () -> Void) {
            self._pageIndex = pageIndex
            self.onToggleChrome = onToggleChrome
        }

        @MainActor @objc func pageChanged(_ notification: Notification) {
            guard let pdfView, let current = pdfView.currentPage, let doc = pdfView.document, !doc.isLocked else { return }
            let idx = doc.index(for: current)
            if idx != NSNotFound && idx != pageIndex {
                pageIndex = idx
            }
        }

        @MainActor @objc func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let pdfView else { return }
            if pdfView.currentSelection != nil {
                pdfView.clearSelection()
                return
            }
            let pt = recognizer.location(in: pdfView)
            if let page = pdfView.page(for: pt, nearest: false) {
                let pagePt = pdfView.convert(pt, to: page)
                if let annotation = page.annotation(at: pagePt),
                   (annotation.action != nil || annotation.url != nil || annotation.destination != nil) {
                    return
                }
            }
            onToggleChrome()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(pageIndex: $pageIndex, onToggleChrome: onToggleChrome)
    }

    private var resolvedDisplayMode: PDFDisplayMode {
        switch (twoUpSpread, singlePagedMode) {
        case (true, true): return .twoUp
        case (true, false): return .twoUpContinuous
        case (false, true): return .singlePage
        case (false, false): return .singlePageContinuous
        }
    }

    private var resolvedDirection: PDFDisplayDirection {
        singlePagedMode ? .horizontal : .vertical
    }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displaysAsBook = true
        view.displayMode = resolvedDisplayMode
        view.displayDirection = resolvedDirection
        view.document = document
        context.coordinator.pdfView = view

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.cancelsTouchesInView = false
        singleTap.delegate = context.coordinator
        attachDoubleTapFailureRequirements(from: view, to: singleTap)
        view.addGestureRecognizer(singleTap)

        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.pageChanged(_:)),
            name: .PDFViewPageChanged,
            object: view
        )
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        context.coordinator.onToggleChrome = onToggleChrome
        let targetMode = resolvedDisplayMode
        let targetDir = resolvedDirection
        if uiView.displayMode != targetMode || uiView.displayDirection != targetDir {
            let savedPage = uiView.currentPage
            uiView.displayMode = targetMode
            uiView.displayDirection = targetDir
            uiView.autoScales = true
            if let savedPage {
                uiView.go(to: savedPage)
            }
        }
        if uiView.document !== document {
            uiView.document = document
        }
        if context.coordinator.lastJumpToken != jumpToken {
            context.coordinator.lastJumpToken = jumpToken
            if let target = document.page(at: pageIndex), uiView.currentPage !== target {
                uiView.go(to: target)
            }
        }
    }

    private func attachDoubleTapFailureRequirements(from root: UIView, to singleTap: UITapGestureRecognizer) {
        for gr in root.gestureRecognizers ?? [] {
            if let tap = gr as? UITapGestureRecognizer, tap.numberOfTapsRequired >= 2 {
                singleTap.require(toFail: tap)
            }
        }
        for sub in root.subviews {
            attachDoubleTapFailureRequirements(from: sub, to: singleTap)
        }
    }
}
