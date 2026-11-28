import SwiftUI
import PureReadModels

/// 「找书」发现与聚合搜索页：搜索历史、快捷发现入口、真封面卡片、排序切换与直达书籍详情页。
struct PureReadSearchView: View {
    enum ResultSort: String, CaseIterable, Identifiable {
        case relevance = "综合"
        case sourceCount = "源数优先"
        case title = "书名"
        var id: String { rawValue }
    }

    @EnvironmentObject private var container: PureReadAppContainer
    @AppStorage("pureread.searchHistoryJSON") private var historyJSON: String = "[]"

    @State private var keyword = ""
    @State private var results: [PureReadSearchResult] = []
    @State private var hasSearched = false
    @State private var isSearching = false
    @State private var sortMode: ResultSort = .relevance
    @State private var searchTask: Task<Void, Never>? = nil

    private var enabledSources: [PureReadBookSource] {
        container.sources.filter(\.enabled)
    }

    private var searchHistory: [String] {
        guard let data = historyJSON.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return arr
    }

    private var sortedResults: [PureReadSearchResult] {
        switch sortMode {
        case .relevance:
            return results
        case .sourceCount:
            return results.sorted { $0.originCount > $1.originCount }
        case .title:
            return results.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 0) {
                PureReadPageHeader(title: "找书") {
                    NavigationLink {
                        PureReadSourcesView()
                    } label: {
                        PureReadToolbarIcon(systemName: "globe")
                    }
                    .buttonStyle(.plain)
                }

                searchInputBar

                if isSearching {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在检索 \(enabledSources.count) 条已启用书源…")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Spacer()
                        Button("停止") {
                            searchTask?.cancel()
                            isSearching = false
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReadingTheme.accent)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                }

                if hasSearched {
                    resultsBody
                } else {
                    discoveryHomeBody
                }
            }
            .background(ReadingTheme.canvas.ignoresSafeArea())
            .navigationBarHidden(true)
        }
    }

    private var searchInputBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(ReadingTheme.secondaryInk)
                TextField("搜索书名或作者", text: $keyword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { triggerSearch() }
                if !keyword.isEmpty {
                    Button {
                        keyword = ""
                        results = []
                        hasSearched = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button("搜索") {
                triggerSearch()
            }
            .font(.subheadline.weight(.medium))
            .readingProminentButtonStyle()
            .disabled(isSearching || keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || enabledSources.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private var discoveryHomeBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !searchHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("最近搜索")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                            Spacer()
                            Button("清空") { historyJSON = "[]" }
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(searchHistory, id: \.self) { term in
                                    Button {
                                        keyword = term
                                        triggerSearch()
                                    } label: {
                                        Text(term)
                                            .font(.subheadline)
                                            .foregroundStyle(ReadingTheme.ink)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(ReadingTheme.accentSoft, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                PureReadSettingsSection(title: "发现与扩展书库") {
                    NavigationLink {
                        PureReadSourcesView()
                    } label: {
                        PureReadSettingsRow(
                            title: "书源管理",
                            icon: "globe",
                            value: enabledSources.isEmpty ? "未配置" : "\(enabledSources.count) 条已启用"
                        )
                    }
                    .buttonStyle(.plain)

                    NavigationLink {
                        PureReadOPDSBrowserView()
                    } label: {
                        PureReadSettingsRow(title: "OPDS 在线书库", icon: "books.vertical")
                    }
                    .buttonStyle(.plain)

                    NavigationLink {
                        PureReadWiFiTransferView()
                    } label: {
                        PureReadSettingsRow(title: "Wi-Fi 局域网传书", icon: "wifi", showsSeparator: false)
                    }
                    .buttonStyle(.plain)
                }

                if enabledSources.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.title2)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Text("尚未启用任何书源")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ReadingTheme.ink)
                        Text("点击上方「书源管理」通过链接、JSON 或本地文件导入书源后即可搜索全网书籍。")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
                    }
                }
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(.bottom, container.audioController.hasActiveSession ? 96 : 24)
        }
    }

    private var resultsBody: some View {
        VStack(spacing: 0) {
            if !results.isEmpty {
                HStack {
                    Text("找到 \(results.count) 本相关书籍")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Spacer()
                    Picker("排序", selection: $sortMode) {
                        ForEach(ResultSort.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 210)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }

            if results.isEmpty && !isSearching {
                VStack(spacing: 12) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Text("未找到与「\(keyword)」相关的书籍")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                    Button("重新搜索") { triggerSearch() }
                        .readingSecondaryButtonStyle()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(sortedResults.enumerated()), id: \.element.id) { idx, hit in
                            let onShelf = container.books.contains { $0.bookUrl == hit.bookUrl || ($0.name == hit.title && $0.author == hit.author) }
                            NavigationLink {
                                PureReadBookDetailView(book: hit.toBook(), originCount: hit.originCount)
                            } label: {
                                HStack(alignment: .top, spacing: 14) {
                                    PureReadBookCoverView(
                                        title: hit.title,
                                        author: hit.author,
                                        coverURL: hit.coverURL,
                                        cornerRadius: 7
                                    )
                                    .frame(width: 56, height: 78)

                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack(spacing: 6) {
                                            Text(hit.title)
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(ReadingTheme.ink)
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                            if onShelf {
                                                Text("已在书架")
                                                    .font(.caption2.weight(.medium))
                                                    .foregroundStyle(ReadingTheme.onAccent)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 2)
                                                    .background(ReadingTheme.accentFill, in: Capsule())
                                            }
                                            Text("\(hit.originCount) 源")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(ReadingTheme.secondaryInk)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(ReadingTheme.accentSoft, in: Capsule())
                                        }

                                        Text("\(hit.author.isEmpty ? "未知作者" : hit.author) · \(hit.sourceName)")
                                            .font(.caption)
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                            .lineLimit(1)

                                        if let latest = hit.latestChapter, !latest.isEmpty {
                                            Text("最新：\(latest)")
                                                .font(.caption2)
                                                .foregroundStyle(ReadingTheme.secondaryInk)
                                                .lineLimit(1)
                                        }

                                        if let intro = hit.intro?.trimmingCharacters(in: .whitespacesAndNewlines), !intro.isEmpty {
                                            Text(intro)
                                                .font(.caption)
                                                .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.85))
                                                .lineLimit(2)
                                        }
                                    }
                                }
                                .padding(.horizontal, 20)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if idx < sortedResults.count - 1 {
                                Rectangle()
                                    .fill(ReadingTheme.separator)
                                    .frame(height: 0.5)
                                    .padding(.leading, 90)
                                    .padding(.trailing, 20)
                            }
                        }
                    }
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, container.audioController.hasActiveSession ? 96 : 24)
                }
            }
        }
    }

    private func triggerSearch() {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        saveSearchHistory(q)
        searchTask?.cancel()
        searchTask = Task {
            isSearching = true
            hasSearched = true
            defer { isSearching = false }
            let hits = await container.sourceService.searchAll(
                keyword: q,
                page: 1,
                sources: container.sources
            )
            if !Task.isCancelled {
                results = hits
            }
        }
    }

    private func saveSearchHistory(_ term: String) {
        var list = searchHistory.filter { $0 != term }
        list.insert(term, at: 0)
        if list.count > 12 { list = Array(list.prefix(12)) }
        if let data = try? JSONEncoder().encode(list),
           let str = String(data: data, encoding: .utf8) {
            historyJSON = str
        }
    }
}
