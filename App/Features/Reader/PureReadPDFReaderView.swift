import PDFKit
import PureReadModels
import SwiftUI
import UIKit

/// 原生 PDFKit 阅读器 + Apple Vision 端侧扫描页实时 OCR。
struct PureReadPDFReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook

    @State private var document: PDFDocument?
    @State private var currentPageIndex: Int = 0
    @State private var pageCount: Int = 1
    @State private var isOCRRunning = false
    @State private var ocrText: String? = nil
    @State private var showOCRSheet = false
    @State private var showChrome = true

    var body: some View {
        ZStack {
            if let document {
                PureReadPDFKitRepresentable(document: document, pageIndex: $currentPageIndex)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.18)) { showChrome.toggle() }
                    }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "doc.richtext")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("无法加载 PDF 文件")
                        .font(.headline)
                    Button("返回") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
            }

            if showChrome {
                VStack {
                    HStack(spacing: 14) {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.left").font(.title3.weight(.semibold))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(book.name).font(.headline).lineLimit(1)
                            Text("第 \(currentPageIndex + 1) / \(max(1, pageCount)) 页")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Spacer()
                        Button {
                            Task { await runOCRForCurrentPage() }
                        } label: {
                            if isOCRRunning {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("OCR 识字", systemImage: "text.viewfinder")
                                    .font(.caption.weight(.semibold))
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isOCRRunning || document == nil)
                    }
                    .padding()
                    .background(.ultraThinMaterial)

                    Spacer()

                    VStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { Double(currentPageIndex) },
                                set: { currentPageIndex = Int($0.rounded()) }
                            ),
                            in: 0...Double(max(0, pageCount - 1)),
                            step: 1
                        )
                        HStack {
                            Button("上一页") {
                                currentPageIndex = max(0, currentPageIndex - 1)
                            }
                            .disabled(currentPageIndex <= 0)
                            Spacer()
                            Text("\(currentPageIndex + 1) / \(max(1, pageCount))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("下一页") {
                                currentPageIndex = min(max(0, pageCount - 1), currentPageIndex + 1)
                            }
                            .disabled(currentPageIndex + 1 >= pageCount)
                        }
                        .font(.footnote.weight(.medium))
                    }
                    .padding()
                    .background(.ultraThinMaterial)
                }
            }
        }
        .task {
            let url = await container.localBookStore.binaryFileURL(bookUrl: book.bookUrl, ext: "pdf")
            if let doc = PDFDocument(url: url) {
                document = doc
                pageCount = max(1, doc.pageCount)
                currentPageIndex = min(max(0, book.currentChapterIndex), pageCount - 1)
            }
        }
        .onChange(of: currentPageIndex) { newIdx in
            Task {
                try? await container.libraryStore.updateReadingProgress(
                    bookUrl: book.bookUrl,
                    chapterIndex: newIdx,
                    chapterPosition: 0,
                    chapterTitle: "第 \(newIdx + 1) 页"
                )
            }
        }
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

    private func runOCRForCurrentPage() async {
        guard let page = document?.page(at: currentPageIndex),
              let cgImage = PDFVisionOCRService.renderPageToCGImage(page: page, maxDimension: 1800) else { return }
        isOCRRunning = true
        defer { isOCRRunning = false }
        if let result = await PDFVisionOCRService.shared.recognize(cgImage: cgImage, bookURL: book.bookUrl, pageIndex: currentPageIndex) {
            ocrText = result.text.isEmpty ? "（当前页未检测到可读文字）" : result.text
            showOCRSheet = true
        } else {
            Toast.show("OCR 识别失败，请稍后重试", kind: .warning)
        }
    }
}

private struct PureReadPDFKitRepresentable: UIViewRepresentable {
    let document: PDFDocument
    @Binding var pageIndex: Int

    final class Coordinator: NSObject {
        @Binding var pageIndex: Int
        weak var pdfView: PDFView?
        init(pageIndex: Binding<Int>) { self._pageIndex = pageIndex }

        @MainActor @objc func pageChanged(_ notification: Notification) {
            guard let pdfView, let current = pdfView.currentPage, let doc = pdfView.document else { return }
            let idx = doc.index(for: current)
            if idx != NSNotFound && idx != pageIndex {
                pageIndex = idx
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(pageIndex: $pageIndex) }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = document
        context.coordinator.pdfView = view
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.pageChanged(_:)),
            name: .PDFViewPageChanged,
            object: view
        )
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document !== document {
            uiView.document = document
        }
        if let target = document.page(at: pageIndex), uiView.currentPage !== target {
            uiView.go(to: target)
        }
    }
}
