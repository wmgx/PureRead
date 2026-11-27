import AVFoundation
import SwiftUI
import PureReadFoundation
import PureReadModels

enum PureReadTheme: String, CaseIterable, Identifiable {
    case paper = "纸色"
    case cream = "羊皮"
    case sage = "护眼绿"
    case slate = "深灰"
    case oled = "OLED 纯黑"

    var id: String { rawValue }

    var backgroundColor: Color {
        switch self {
        case .paper: return Color(red: 0.98, green: 0.97, blue: 0.95)
        case .cream: return Color(red: 0.95, green: 0.91, blue: 0.83)
        case .sage: return Color(red: 0.88, green: 0.93, blue: 0.88)
        case .slate: return Color(red: 0.12, green: 0.13, blue: 0.14)
        case .oled: return .black
        }
    }

    var textColor: Color {
        switch self {
        case .paper, .cream, .sage: return Color(red: 0.14, green: 0.14, blue: 0.14)
        case .slate: return Color(red: 0.84, green: 0.85, blue: 0.86)
        case .oled: return Color(red: 0.78, green: 0.78, blue: 0.78)
        }
    }
}

@MainActor
final class PureReadSpeechHelper: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var isSpeaking = false
    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func toggle(text: String) {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            isSpeaking = false
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
        isSpeaking = true
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        isSpeaking = false
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
        }
    }
}

struct PureReadReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook

    @State private var chapters: [PureReadChapter] = []
    @State private var currentIndex: Int = 0
    @State private var chapterBody: String = ""
    @State private var isLoading = true
    @State private var errorMessage: String?

    @State private var showChrome = false
    @State private var showTOCDrawer = false
    @State private var showSettingsSheet = false
    @State private var showSearchSheet = false
    @State private var tocSearch = ""
    @State private var tocReversed = false

    @State private var ftsQuery = ""
    @State private var ftsHits: [PureReadChapter] = []

    @AppStorage("pureread.reader.fontSize") private var fontSize: Double = 19
    @AppStorage("pureread.reader.lineSpacing") private var lineSpacing: Double = 9
    @AppStorage("pureread.reader.margin") private var horizontalMargin: Double = 20
    @AppStorage("pureread.reader.theme") private var themeRaw: String = PureReadTheme.paper.rawValue

    @StateObject private var speech = PureReadSpeechHelper()

    private var theme: PureReadTheme {
        PureReadTheme(rawValue: themeRaw) ?? .paper
    }

    private var currentChapter: PureReadChapter? {
        guard chapters.indices.contains(currentIndex) else { return nil }
        return chapters[currentIndex]
    }

    var body: some View {
        ZStack(alignment: .leading) {
            theme.backgroundColor.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let chapter = currentChapter {
                        Text(chapter.title)
                            .font(.system(size: fontSize + 4, weight: .bold))
                            .foregroundStyle(theme.textColor)
                            .padding(.top, 24)
                    }

                    if isLoading {
                        ProgressView("正在加载正文…")
                            .frame(maxWidth: .infinity, minHeight: 240)
                    } else if let errorMessage {
                        VStack(spacing: 12) {
                            Text(errorMessage)
                                .foregroundStyle(.secondary)
                            Button("重试") {
                                Task { await loadChapter(at: currentIndex) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity, minHeight: 240)
                    } else {
                        Text(chapterBody)
                            .font(.system(size: fontSize))
                            .lineSpacing(lineSpacing)
                            .foregroundStyle(theme.textColor)
                            .textSelection(.enabled)
                    }

                    HStack {
                        Button("上一章") {
                            Task { await loadChapter(at: currentIndex - 1) }
                        }
                        .disabled(currentIndex <= 0)
                        Spacer()
                        Text(chapters.isEmpty ? "" : "\(currentIndex + 1) / \(chapters.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("下一章") {
                            Task { await loadChapter(at: currentIndex + 1) }
                        }
                        .disabled(currentIndex + 1 >= chapters.count)
                    }
                    .padding(.vertical, 32)
                }
                .padding(.horizontal, horizontalMargin)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showChrome.toggle()
                }
            }

            if showChrome {
                chromeOverlay
            }

            if showTOCDrawer {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.2)) { showTOCDrawer = false }
                    }
                tocDrawer
                    .transition(.move(edge: .leading))
            }
        }
        .sheet(isPresented: $showSettingsSheet) {
            settingsSheet
        }
        .sheet(isPresented: $showSearchSheet) {
            fullBookSearchSheet
        }
        .task {
            currentIndex = book.currentChapterIndex
            await bootstrapChapters()
        }
        .onDisappear {
            speech.stop()
        }
    }

    private var chromeOverlay: some View {
        VStack {
            HStack(spacing: 16) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.headline)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let title = currentChapter?.title {
                        Text(title)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    showSearchSheet = true
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                Button {
                    Task { await addBookmark() }
                } label: {
                    Image(systemName: "bookmark")
                }
            }
            .padding()
            .background(.ultraThinMaterial)

            Spacer()

            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showChrome = false
                        showTOCDrawer = true
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "list.bullet")
                        Text("目录").font(.caption2)
                    }
                }
                Spacer()
                Button {
                    speech.toggle(text: chapterBody)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: speech.isSpeaking ? "stop.circle.fill" : "headphones")
                        Text(speech.isSpeaking ? "停止" : "朗读").font(.caption2)
                    }
                }
                Spacer()
                Button {
                    showSettingsSheet = true
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "textformat.size")
                        Text("排版").font(.caption2)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)
        }
    }

    private var tocDrawer: some View {
        let filtered: [PureReadChapter] = {
            let base = tocReversed ? Array(chapters.reversed()) : chapters
            let q = tocSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return base }
            return base.filter { $0.title.localizedCaseInsensitiveContains(q) }
        }()

        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("目录（\(chapters.count)）")
                    .font(.headline)
                Spacer()
                Button {
                    tocReversed.toggle()
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
            }
            .padding()

            TextField("搜索章节标题", text: $tocSearch)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal)
                .padding(.bottom, 8)

            List(filtered) { chapter in
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showTOCDrawer = false }
                    Task { await loadChapter(at: chapter.index) }
                } label: {
                    HStack {
                        Text(chapter.title)
                            .font(.subheadline)
                            .foregroundStyle(chapter.index == currentIndex ? Color.accentColor : Color.primary)
                            .lineLimit(1)
                        Spacer()
                        if chapter.index == currentIndex {
                            Text("正在阅读")
                                .font(.caption2)
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
        .frame(maxWidth: 340)
        .background(Color(uiColor: .systemBackground))
        .shadow(radius: 12)
    }

    private var settingsSheet: some View {
        NavigationView {
            Form {
                Section("字体与排版") {
                    HStack {
                        Text("字号 \(Int(fontSize))")
                        Slider(value: $fontSize, in: 13...30, step: 1)
                    }
                    HStack {
                        Text("行距 \(Int(lineSpacing))")
                        Slider(value: $lineSpacing, in: 2...20, step: 1)
                    }
                    HStack {
                        Text("边距 \(Int(horizontalMargin))")
                        Slider(value: $horizontalMargin, in: 10...48, step: 2)
                    }
                }
                Section("阅读主题") {
                    Picker("主题", selection: $themeRaw) {
                        ForEach(PureReadTheme.allCases) { item in
                            Text(item.rawValue).tag(item.rawValue)
                        }
                    }
                    .pickerStyle(.inline)
                }
            }
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showSettingsSheet = false }
                }
            }
        }
    }

    private var fullBookSearchSheet: some View {
        NavigationView {
            VStack {
                HStack {
                    TextField("全书 FTS5 检索（支持繁简与单字）", text: $ftsQuery)
                        .textFieldStyle(.roundedBorder)
                    Button("检索") {
                        Task { await performFTSSearch() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()

                List(ftsHits) { chapter in
                    Button {
                        showSearchSheet = false
                        Task { await loadChapter(at: chapter.index) }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(chapter.title).font(.subheadline.weight(.medium))
                            Text("第 \(chapter.index + 1) 章").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("全书搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showSearchSheet = false }
                }
            }
        }
    }

    private func bootstrapChapters() async {
        do {
            var stored = try await container.libraryStore.loadChapters(bookUrl: book.bookUrl)
            if stored.isEmpty,
               !book.kind.isLocal,
               let source = container.sources.first(where: { $0.bookSourceUrl == book.origin }) {
                stored = try await container.sourceService.fetchChapters(book: book, source: source)
                try await container.libraryStore.replaceChapters(stored, forBookUrl: book.bookUrl)
            }
            chapters = stored
            await loadChapter(at: min(currentIndex, max(0, stored.count - 1)))
        } catch {
            errorMessage = "加载目录失败：\(error.localizedDescription)"
            isLoading = false
        }
    }

    private func loadChapter(at index: Int) async {
        guard chapters.indices.contains(index) else {
            isLoading = false
            return
        }
        speech.stop()
        currentIndex = index
        isLoading = true
        errorMessage = nil
        let chapter = chapters[index]

        if let cached = await container.localBookStore.loadChapterContent(bookUrl: book.bookUrl, chapterIndex: index) {
            chapterBody = applyPurification(cached)
            isLoading = false
            await saveProgress(chapter: chapter)
            return
        }

        guard let source = container.sources.first(where: { $0.bookSourceUrl == book.origin }) else {
            errorMessage = "未找到对应书源，无法在线拉取本章正文。"
            isLoading = false
            return
        }

        do {
            let body = try await container.sourceService.fetchChapterContent(
                chapter: chapter,
                book: book,
                source: source,
                replaceRules: container.replaceRules
            )
            try? await container.localBookStore.saveChapterContent(body, bookUrl: book.bookUrl, chapterIndex: index)
            try? await container.libraryStore.fts.indexChapterContent(
                bookUrl: book.bookUrl,
                chapterUrl: chapter.url,
                chapterIndex: chapter.index,
                title: chapter.title,
                content: body
            )
            chapterBody = body
            isLoading = false
            await saveProgress(chapter: chapter)
        } catch {
            errorMessage = "正文拉取失败：\(error.localizedDescription)"
            isLoading = false
        }
    }

    private func applyPurification(_ raw: String) -> String {
        var text = raw
        for rule in container.replaceRules where rule.isEnabled && rule.scopeContent {
            if rule.matchesScope(bookName: book.name, sourceUrl: book.origin) {
                text = rule.apply(to: text)
            }
        }
        return text
    }

    private func saveProgress(chapter: PureReadChapter) async {
        try? await container.libraryStore.updateReadingProgress(
            bookUrl: book.bookUrl,
            chapterIndex: chapter.index,
            chapterPosition: 0,
            chapterTitle: chapter.title
        )
        await container.reloadAll()
    }

    private func addBookmark() async {
        guard let chapter = currentChapter else { return }
        let bookmark = PureReadBookmark(
            bookUrl: book.bookUrl,
            bookName: book.name,
            bookAuthor: book.author,
            chapterIndex: chapter.index,
            chapterTitle: chapter.title,
            excerpt: String(chapterBody.prefix(80))
        )
        try? await container.libraryStore.upsertBookmark(bookmark)
        PureReadDiagnostics.shared.record(.info, category: "reader", message: "已添加书签：\(chapter.title)")
    }

    private func performFTSSearch() async {
        let q = ftsQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            ftsHits = []
            return
        }
        let urls = (try? await container.libraryStore.fts.searchChapterURLs(
            bookUrl: book.bookUrl,
            query: q,
            limit: 100,
            maxChapterIndex: nil,
            orderByRelevance: false
        )) ?? []
        let urlSet = Set(urls)
        ftsHits = chapters.filter { urlSet.contains($0.url) }
    }
}
