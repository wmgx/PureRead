import SwiftUI
import PureReadModels

/// 「找书」发现与聚合搜索页：与原版对齐的极简大标题、54pt 扁平大搜索卡、双扁平发现卡片（按书源浏览 + OPDS 书库）与发丝线次级行。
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
    @State private var isSearchActive = false
    @State private var results: [PureReadSearchResult] = []
    @State private var hasSearched = false
    @State private var isSearching = false
    @State private var sortMode: ResultSort = .relevance
    @State private var searchTask: Task<Void, Never>? = nil
    @FocusState private var searchFocused: Bool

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
                    EmptyView()
                }

                if isSearchActive || hasSearched {
                    activeSearchBar
                } else {
                    idleSearchEntryCard
                }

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

    private var idleSearchEntryCard: some View {
        Button {
            isSearchActive = true
            searchFocused = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(ReadingTheme.ink)
                Text("搜索书名或作者")
                    .font(.body)
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.65))
            }
            .padding(.horizontal, 18)
            .frame(height: 54)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
    }

    private var activeSearchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(ReadingTheme.secondaryInk)
                TextField("搜索书名或作者", text: $keyword)
                    .focused($searchFocused)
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
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button("取消") {
                searchTask?.cancel()
                isSearching = false
                isSearchActive = false
                hasSearched = false
                keyword = ""
                results = []
                searchFocused = false
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(ReadingTheme.ink)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
    }

    private var discoveryHomeBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !searchHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("最近搜索")
                                .font(.footnote.weight(.medium))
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
                                        isSearchActive = true
                                        triggerSearch()
                                    } label: {
                                        Text(term)
                                            .font(.subheadline)
                                            .foregroundStyle(ReadingTheme.ink)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(ReadingTheme.flatCard, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 4)
                }

                // 扁平主发现卡 1：按书源浏览
                NavigationLink {
                    PureReadSourcesView()
                } label: {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("按书源浏览")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(ReadingTheme.ink)
                            Text(enabledSources.isEmpty ? "尚未启用书源 · 点击导入与管理书源规则" : "\(enabledSources.count) 个已启用来源 · 查看与管理各书源规则")
                                .font(.footnote)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.65))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 18)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)

                // 扁平主发现卡 2：OPDS 书库
                NavigationLink {
                    PureReadOPDSBrowserView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "server.rack")
                            .font(.system(size: 18, weight: .regular))
                            .foregroundStyle(ReadingTheme.ink)
                            .frame(width: 40, height: 40)
                            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("OPDS 书库")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(ReadingTheme.ink)
                            Text("连接 Calibre、Komga、Kavita 或公版书库")
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.65))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(ReadingTheme.separator)
                    .frame(height: 0.5)
                    .padding(.vertical, 6)

                // 无框极简次级功能行（匹配原版风格）
                NavigationLink {
                    PureReadSourcesView()
                } label: {
                    flatSecondaryRow(title: "管理书源", icon: "globe", value: enabledSources.isEmpty ? nil : "\(container.sources.count) 条")
                }
                .buttonStyle(.plain)

                NavigationLink {
                    PureReadWiFiTransferView()
                } label: {
                    flatSecondaryRow(title: "Wi-Fi 局域网传书", icon: "wifi", value: nil)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(.bottom, container.audioController.hasActiveSession ? 96 : 24)
        }
    }

    private func flatSecondaryRow(title: String, icon: String, value: String?) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(ReadingTheme.ink)
                .frame(width: 24)
            Text(title)
                .font(.body)
                .foregroundStyle(ReadingTheme.ink)
            Spacer()
            if let value {
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.medium))
                .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.65))
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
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
                    Text(enabledSources.isEmpty ? "请先导入并启用书源后再搜索" : "未找到与「\(keyword)」相关的书籍")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                    if !enabledSources.isEmpty {
                        Button("重新搜索") { triggerSearch() }
                            .readingSecondaryButtonStyle()
                    }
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
                                        cornerRadius: 5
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
                                                .background(ReadingTheme.flatCard, in: Capsule())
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
