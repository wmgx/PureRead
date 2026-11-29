import PureReadModels
import PureReadRuleEngine
import PureReadSearch
import SwiftUI

/// 「找书」发现与聚合搜索页：支持精准搜索、分组/单源作用域筛选、多源选择器、分页加载、真实「按书源浏览」分类频道与常逛榜单、OPDS 书库。
struct PureReadSearchView: View {
    enum ResultSort: String, CaseIterable, Identifiable {
        case relevance = "综合"
        case sourceCount = "源数"
        case title = "书名"
        var id: String { rawValue }
    }

    enum SearchScope: Hashable {
        case allEnabled
        case group(String)
        case single(String)

        func label(sources: [PureReadBookSource]) -> String {
            switch self {
            case .allEnabled: return "全部启用源"
            case .group(let g): return "分组：\(g)"
            case .single(let url):
                return sources.first(where: { $0.bookSourceUrl == url })?.bookSourceName ?? "单书源"
            }
        }
    }

    @EnvironmentObject private var container: PureReadAppContainer
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.pureReadRootEdgeBack) private var parentRootEdgeBack
    @AppStorage("pureread.searchHistoryJSON") private var historyJSON: String = "[]"
    @AppStorage("pureread.pinnedExploreChannelsJSON") private var pinnedChannelsJSON: String = "[]"

    @State private var keyword = ""
    @State private var isSearchActive = false
    @State private var originsByKey: [String: [PureReadSearchResult]] = [:]
    @State private var seenOriginKeys: Set<String> = []
    @State private var groupedResults: [PureReadSearchResult] = []
    @State private var hasSearched = false
    @State private var isSearching = false
    @State private var currentPage = 1
    @State private var preciseMatch = false
    @State private var scope: SearchScope = .allEnabled
    @State private var sortMode: ResultSort = .relevance
    @State private var searchTask: Task<Void, Never>? = nil
    @State private var searchGeneration = UUID()
    @State private var searchDoneCount = 0
    @State private var searchTotalCount = 0
    @State private var searchHitSourceCount = 0
    @State private var sourceLatenciesMs: [String: Int] = [:]
    @State private var showScopeSheet = false
    @State private var scopeSearch = ""
    @State private var cachedExploreReadyCount = 0
    @State private var sourcePickerTarget: (title: String, author: String, origins: [PureReadSearchResult])? = nil
    @State private var pendingDirectBook: PureReadBook? = nil
    @State private var directSelectedBook: PureReadBook? = nil
    @FocusState private var searchFocused: Bool

    private static let concurrencyPresets: [(value: Int, shortLabel: String, menuLabel: String)] = [
        (4, "省流", "省流（4 路）"),
        (8, "均衡", "均衡（8 路）"),
        (16, "快速", "快速（16 路）"),
        (24, "极速", "极速（24 路）")
    ]

    private var speedLabel: String {
        Self.concurrencyPresets.first(where: { $0.value == container.searchConcurrency })?.shortLabel
            ?? "\(container.searchConcurrency) 路"
    }

    private var speedIconName: String {
        if #available(iOS 16.0, *) {
            return "gauge.medium"
        }
        return "gauge"
    }

    private var enabledSources: [PureReadBookSource] {
        container.sources.filter(\.enabled)
    }

    private var searchableScopedSources: [PureReadBookSource] {
        scopedSources.filter { $0.enabled && !($0.searchUrl ?? "").isEmpty }
    }

    private var scopedSources: [PureReadBookSource] {
        switch scope {
        case .allEnabled:
            return enabledSources
        case .group(let g):
            return enabledSources.filter { ($0.bookSourceGroup ?? "").contains(g) }
        case .single(let url):
            return container.sources.filter { $0.bookSourceUrl == url }
        }
    }

    private var searchHistory: [String] {
        guard let data = historyJSON.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return arr
    }

    private var pinnedChannels: [PureReadPinnedExploreChannel] {
        guard let data = pinnedChannelsJSON.data(using: .utf8),
              let arr = try? JSONDecoder().decode([PureReadPinnedExploreChannel].self, from: data) else {
            return []
        }
        return arr
    }

    private var displayedResults: [PureReadSearchResult] {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = groupedResults
        if preciseMatch && !q.isEmpty {
            list = list.filter {
                $0.title.localizedCaseInsensitiveContains(q) || $0.author.localizedCaseInsensitiveContains(q)
            }
        }
        switch sortMode {
        case .relevance:
            return list
        case .sourceCount:
            return list.sorted { $0.originCount > $1.originCount }
        case .title:
            return list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    private func collapseSearchToDiscoveryHome() {
        searchGeneration = UUID()
        searchTask?.cancel()
        isSearching = false
        isSearchActive = false
        hasSearched = false
        keyword = ""
        originsByKey = [:]
        seenOriginKeys = []
        groupedResults = []
        sourceLatenciesMs = [:]
        searchDoneCount = 0
        searchTotalCount = 0
        searchHitSourceCount = 0
        searchFocused = false
    }

    private func handleSearchEdgeBack() {
        if isSearchActive || hasSearched || isSearching || searchFocused {
            collapseSearchToDiscoveryHome()
        } else {
            parentRootEdgeBack?()
        }
    }

    var body: some View {
        ReadingNavigationStack(onRootEdgeBack: { handleSearchEdgeBack() }) {
            VStack(spacing: 0) {
                PureReadPageHeader(title: "找书") {
                    EmptyView()
                }

                if isSearchActive || hasSearched {
                    activeSearchBar
                    searchFilterStrip
                } else {
                    idleSearchEntryCard
                }

                if isSearching {
                    VStack(spacing: 6) {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("正在检索 \(searchDoneCount)/\(searchTotalCount) 源 · 已命中 \(searchHitSourceCount) 源")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                            Spacer()
                            Button("停止") {
                                searchTask?.cancel()
                                isSearching = false
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.accent)
                        }
                        ProgressView(
                            value: Double(min(searchDoneCount, max(1, searchTotalCount))),
                            total: Double(max(1, searchTotalCount))
                        )
                        .progressViewStyle(.linear)
                        .tint(ReadingTheme.accent)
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
            .readingHideNavBar(when: horizontalSizeClass != .regular)
            .task {
                refreshExploreReadyCount()
            }
            .onChange(of: enabledSources.count) { _ in
                refreshExploreReadyCount()
            }
            .onChange(of: container.sources.count) { _ in
                refreshExploreReadyCount()
            }
            .sheet(isPresented: $showScopeSheet) {
                scopePickerSheet
            }
            .sheet(isPresented: Binding(
                get: { sourcePickerTarget != nil },
                set: { if !$0 { sourcePickerTarget = nil } }
            ), onDismiss: {
                if let next = pendingDirectBook {
                    pendingDirectBook = nil
                    directSelectedBook = next
                }
            }) {
                if let target = sourcePickerTarget {
                    let sortedOrigins = target.origins.sorted { lhs, rhs in
                        let lMs = sourceLatenciesMs[lhs.sourceID] ?? Int.max
                        let rMs = sourceLatenciesMs[rhs.sourceID] ?? Int.max
                        if lMs != rMs { return lMs < rMs }
                        return lhs.sourceName.localizedStandardCompare(rhs.sourceName) == .orderedAscending
                    }
                    ReadingNavigationStack {
                        List(sortedOrigins) { origin in
                            Button {
                                pendingDirectBook = origin.toBook()
                                sourcePickerTarget = nil
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(origin.sourceName)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(ReadingTheme.ink)
                                            .lineLimit(1)
                                        Spacer()
                                        if let ms = sourceLatenciesMs[origin.sourceID] {
                                            let latencyText = ms < 1_000
                                                ? "\(ms)ms"
                                                : String(format: "%.1fs", Double(ms) / 1_000.0)
                                            let fgColor: Color = ms < 1_500
                                                ? ReadingTheme.statusHealthy
                                                : (ms < 3_500 ? ReadingTheme.secondaryInk : ReadingTheme.statusWarning)
                                            let bgColor: Color = ms < 1_500
                                                ? ReadingTheme.statusHealthy.opacity(0.12)
                                                : (ms < 3_500 ? ReadingTheme.accentSoft : ReadingTheme.statusWarning.opacity(0.14))
                                            Text(latencyText)
                                                .font(.caption2.monospacedDigit().weight(.medium))
                                                .foregroundStyle(fgColor)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(bgColor, in: Capsule())
                                        }
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                    }
                                    if let latest = origin.latestChapter, !latest.isEmpty {
                                        Text("最新：\(latest)")
                                            .font(.caption)
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .navigationTitle("\(target.title)（\(sortedOrigins.count) 源）")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("关闭") { sourcePickerTarget = nil }
                            }
                        }
                    }
                    .readingScrollableHalfSheet(fraction: 0.56)
                }
            }
            .sheet(item: $directSelectedBook) { chosen in
                ReadingNavigationStack {
                    PureReadBookDetailView(book: chosen)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { directSelectedBook = nil }
                            }
                        }
                }
                .environmentObject(container)
            }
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
                    .onSubmit { triggerSearch(reset: true) }
                if !keyword.isEmpty {
                    Button {
                        searchGeneration = UUID()
                        searchTask?.cancel()
                        isSearching = false
                        keyword = ""
                        originsByKey = [:]
                        seenOriginKeys = []
                        groupedResults = []
                        sourceLatenciesMs = [:]
                        searchDoneCount = 0
                        searchTotalCount = 0
                        searchHitSourceCount = 0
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
                collapseSearchToDiscoveryHome()
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(ReadingTheme.ink)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private var searchFilterStrip: some View {
        HStack(spacing: 8) {
            Button {
                showScopeSheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.caption)
                    Text(scope.label(sources: container.sources))
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(ReadingTheme.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(ReadingTheme.flatCard, in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                preciseMatch.toggle()
            } label: {
                HStack(spacing: 4) {
                    if preciseMatch {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                    }
                    Text("精准搜索")
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(preciseMatch ? ReadingTheme.onAccent : ReadingTheme.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(preciseMatch ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            Menu {
                ForEach(Self.concurrencyPresets, id: \.value) { preset in
                    Button {
                        container.searchConcurrency = preset.value
                    } label: {
                        if container.searchConcurrency == preset.value {
                            Label(preset.menuLabel, systemImage: "checkmark")
                        } else {
                            Text(preset.menuLabel)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: speedIconName)
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Text(speedLabel)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(ReadingTheme.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(ReadingTheme.flatCard, in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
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
                                        triggerSearch(reset: true)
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

                if !pinnedChannels.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("常逛榜单")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(pinnedChannels) { ch in
                                    if let src = container.sources.first(where: { $0.bookSourceUrl == ch.sourceURL }) {
                                        NavigationLink {
                                            PureReadExploreCategoryFeedView(
                                                source: src,
                                                initialCategory: PureReadBookSourceService.ExploreCategory(title: ch.title, url: ch.categoryURL)
                                            )
                                        } label: {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(ch.title)
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(ReadingTheme.ink)
                                                Text(src.bookSourceName)
                                                    .font(.caption2)
                                                    .foregroundStyle(ReadingTheme.secondaryInk)
                                            }
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.bottom, 2)
                }

                // 扁平主发现卡 1：按书源浏览（空书源时直接导流去导入书源）
                NavigationLink {
                    if enabledSources.isEmpty {
                        PureReadSourcesView()
                    } else {
                        PureReadExploreSourcesView()
                    }
                } label: {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("按书源浏览")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(ReadingTheme.ink)
                            Text(cachedExploreReadyCount == 0
                                 ? (enabledSources.isEmpty ? "尚未导入书源 · 点击前往导入" : "\(enabledSources.count) 个启用书源 · 浏览分类榜单")
                                 : "\(cachedExploreReadyCount) 个含分类榜单书源 · 排行榜与频道发现")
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
        let results = displayedResults
        let shelfBookURLs = Set(container.books.map(\.bookUrl))
        let shelfBookKeys = Set(container.books.map {
            "\($0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())|\($0.author.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
        })

        return VStack(spacing: 0) {
            if !results.isEmpty {
                HStack {
                    Text("找到 \(results.count) 本")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Spacer()
                    Picker("排序", selection: $sortMode) {
                        ForEach(ResultSort.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 230)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }

            if results.isEmpty && !isSearching {
                VStack(spacing: 12) {
                    Image(systemName: enabledSources.isEmpty ? "globe" : "doc.text.magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    if enabledSources.isEmpty {
                        Text("暂无已启用的书源")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ReadingTheme.ink)
                        Text("请先导入或启用至少一条书源后再进行聚合搜索")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        NavigationLink {
                            PureReadSourcesView()
                        } label: {
                            Label("前往管理书源", systemImage: "globe")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ReadingTheme.onAccent)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(ReadingTheme.accentFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    } else if searchableScopedSources.isEmpty {
                        Text("当前范围内无支持搜索的启用书源")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ReadingTheme.ink)
                        Text("可切换搜索范围，或检查书源是否已启用并配置搜索规则")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        Button("切换搜索范围") { showScopeSheet = true }
                            .readingSecondaryButtonStyle()
                    } else {
                        Text("未找到与「\(keyword)」相关的书籍")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ReadingTheme.ink)
                        Button("重新搜索") { triggerSearch(reset: true) }
                            .readingSecondaryButtonStyle()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { idx, hit in
                            let onShelf = shelfBookURLs.contains(hit.bookUrl)
                                || shelfBookKeys.contains(Self.mergeKey(for: hit))
                            let matchingOrigins = originsFor(hit)
                            HStack(alignment: .top, spacing: 10) {
                                NavigationLink {
                                    PureReadBookDetailView(book: hit.toBook(), originCount: max(hit.originCount, matchingOrigins.count))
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
                                                if onShelf {
                                                    Text("已在书架")
                                                        .font(.caption2.weight(.medium))
                                                        .foregroundStyle(ReadingTheme.onAccent)
                                                        .padding(.horizontal, 7)
                                                        .padding(.vertical, 2)
                                                        .background(ReadingTheme.accentFill, in: Capsule())
                                                }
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
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    sourcePickerTarget = (hit.title, hit.author, matchingOrigins)
                                } label: {
                                    Text("\(max(hit.originCount, matchingOrigins.count)) 源")
                                        .font(.caption2.monospacedDigit().weight(.medium))
                                        .foregroundStyle(ReadingTheme.ink)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(ReadingTheme.flatCard, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .padding(.top, 2)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)

                            if idx < results.count - 1 {
                                Rectangle()
                                    .fill(ReadingTheme.separator)
                                    .frame(height: 0.5)
                                    .padding(.leading, 90)
                                    .padding(.trailing, 20)
                            }
                        }

                        if !isSearching && !results.isEmpty {
                            Button {
                                triggerSearch(reset: false)
                            } label: {
                                Text("加载下一页结果（第 \(currentPage + 1) 页）")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(ReadingTheme.accent)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, container.audioController.hasActiveSession ? 96 : 24)
                }
                .readingDismissKeyboardOnScroll()
            }
        }
    }

    private var scopePickerSheet: some View {
        let q = scopeSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let allGroups = Array(Set(enabledSources.flatMap { PureReadSourcesView.parseGroupTokens(from: $0.bookSourceGroup) })).sorted()
        let groups = q.isEmpty ? allGroups : allGroups.filter { $0.localizedCaseInsensitiveContains(q) }
        let matchedSources = q.isEmpty ? enabledSources : enabledSources.filter {
            $0.bookSourceName.localizedCaseInsensitiveContains(q)
                || ($0.bookSourceGroup?.localizedCaseInsensitiveContains(q) ?? false)
        }
        return ReadingNavigationStack {
            List {
                if q.isEmpty {
                    Section("默认") {
                        Button {
                            scope = .allEnabled
                            showScopeSheet = false
                        } label: {
                            HStack {
                                Text("全部已启用书源（\(enabledSources.count)）")
                                Spacer()
                                if scope == .allEnabled { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
                if !groups.isEmpty {
                    Section("按书源分组") {
                        ForEach(groups, id: \.self) { g in
                            Button {
                                scope = .group(g)
                                showScopeSheet = false
                            } label: {
                                HStack {
                                    Text(g)
                                    Spacer()
                                    if scope == .group(g) { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    }
                }
                Section("指定单个书源（\(matchedSources.count)）") {
                    ForEach(matchedSources) { src in
                        Button {
                            scope = .single(src.bookSourceUrl)
                            showScopeSheet = false
                        } label: {
                            HStack {
                                Text(src.bookSourceName)
                                Spacer()
                                if scope == .single(src.bookSourceUrl) { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            }
            .searchable(text: $scopeSearch, prompt: "筛选书源名或分组")
            .navigationTitle("选择搜索范围")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showScopeSheet = false }
                }
            }
        }
    }

    private func refreshExploreReadyCount() {
        cachedExploreReadyCount = enabledSources.filter { !PureReadBookSourceService.exploreCategories(for: $0).isEmpty }.count
    }

    private static func mergeKey(for hit: PureReadSearchResult) -> String {
        "\(hit.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())|\(hit.author.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    private func originsFor(_ hit: PureReadSearchResult) -> [PureReadSearchResult] {
        originsByKey[Self.mergeKey(for: hit)] ?? [hit]
    }

    private func triggerSearch(reset: Bool) {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        saveSearchHistory(q)
        let gen = UUID()
        searchGeneration = gen
        searchTask?.cancel()

        if reset {
            currentPage = 1
            originsByKey = [:]
            seenOriginKeys = []
            groupedResults = []
            sourceLatenciesMs = [:]
        } else {
            currentPage += 1
        }

        let targetPage = currentPage
        let targets = searchableScopedSources
        let baseGrouped = reset ? [] : groupedResults
        let baseOrigins = reset ? [:] : originsByKey
        let baseSeenOrigins = reset ? Set<String>() : seenOriginKeys
        let baseLatencies = reset ? [:] : sourceLatenciesMs

        hasSearched = true
        searchDoneCount = 0
        searchTotalCount = targets.count
        searchHitSourceCount = 0

        guard !targets.isEmpty else {
            isSearching = false
            return
        }

        isSearching = true
        let service = container.sourceService
        let maxConcurrency = container.searchConcurrency

        searchTask = Task { @MainActor in
            defer {
                if searchGeneration == gen {
                    isSearching = false
                }
            }

            var mergedList = baseGrouped
            var bucketMap = baseOrigins
            var seenOrigins = baseSeenOrigins
            var keyToGroupIndex: [String: Int] = [:]
            keyToGroupIndex.reserveCapacity(mergedList.count)
            for (idx, item) in mergedList.enumerated() {
                keyToGroupIndex[Self.mergeKey(for: item)] = idx
            }
            var sourceIDsByKey: [String: Set<String>] = [:]
            sourceIDsByKey.reserveCapacity(bucketMap.count)
            for (key, origins) in bucketMap {
                sourceIDsByKey[key] = Set(origins.map(\.sourceID))
            }

            var latencies = baseLatencies
            var doneCount = 0
            var hitSourceCount = 0
            var hasDirtyChanges = false
            var hasFlushedFirstHit = !baseGrouped.isEmpty
            var lastFlushTime = Date.distantPast
            let flushInterval: TimeInterval = 0.14

            @MainActor
            func flushToState() {
                guard searchGeneration == gen else { return }
                originsByKey = bucketMap
                seenOriginKeys = seenOrigins
                groupedResults = mergedList
                searchDoneCount = doneCount
                searchHitSourceCount = hitSourceCount
                sourceLatenciesMs = latencies
                hasDirtyChanges = false
                lastFlushTime = Date()
            }

            let stream = service.searchStream(
                keyword: q,
                page: targetPage,
                sources: targets,
                maxConcurrency: maxConcurrency,
                perSourceTimeoutSeconds: 10
            )

            for await outcome in stream {
                if Task.isCancelled || searchGeneration != gen { break }
                doneCount += 1
                if outcome.latencySeconds > 0 {
                    latencies[outcome.sourceID] = max(1, Int((outcome.latencySeconds * 1000.0).rounded()))
                }
                var shouldFlushImmediately = false
                if !outcome.payload.isEmpty {
                    hitSourceCount += 1
                    var addedNewHit = false
                    for hit in outcome.payload {
                        let originKey = "\(hit.sourceID)|\(hit.bookUrl)"
                        guard seenOrigins.insert(originKey).inserted else { continue }
                        addedNewHit = true
                        let key = Self.mergeKey(for: hit)
                        if let existingIdx = keyToGroupIndex[key] {
                            bucketMap[key, default: []].append(hit)
                            if sourceIDsByKey[key, default: []].insert(hit.sourceID).inserted {
                                mergedList[existingIdx].originCount = sourceIDsByKey[key]?.count ?? mergedList[existingIdx].originCount
                            }
                        } else {
                            var representative = hit
                            representative.originCount = 1
                            keyToGroupIndex[key] = mergedList.count
                            mergedList.append(representative)
                            bucketMap[key] = [hit]
                            sourceIDsByKey[key] = [hit.sourceID]
                        }
                    }
                    if addedNewHit && !hasFlushedFirstHit {
                        hasFlushedFirstHit = true
                        shouldFlushImmediately = true
                    }
                }
                hasDirtyChanges = true

                let now = Date()
                if shouldFlushImmediately || now.timeIntervalSince(lastFlushTime) >= flushInterval {
                    flushToState()
                }
            }

            if searchGeneration == gen && hasDirtyChanges {
                flushToState()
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

// MARK: - 常逛发现频道模型

struct PureReadPinnedExploreChannel: Identifiable, Codable, Hashable {
    var id: String { "\(sourceURL)|\(categoryURL)" }
    var sourceURL: String
    var sourceName: String
    var title: String
    var categoryURL: String
}

// MARK: - 按书源浏览（发现列表页）

struct PureReadExploreSourcesView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var search = ""

    private var exploreSources: [(source: PureReadBookSource, categories: [PureReadBookSourceService.ExploreCategory])] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return container.sources
            .filter(\.enabled)
            .compactMap { src -> (PureReadBookSource, [PureReadBookSourceService.ExploreCategory])? in
                let cats = PureReadBookSourceService.exploreCategories(for: src)
                guard !cats.isEmpty else { return nil }
                if !q.isEmpty && !src.bookSourceName.localizedCaseInsensitiveContains(q)
                    && !(src.bookSourceGroup?.localizedCaseInsensitiveContains(q) ?? false) {
                    return nil
                }
                return (src, cats)
            }
    }

    var body: some View {
        List {
            if exploreSources.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "safari")
                            .font(.title2)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Text("当前已启用书源暂未配置发现分类规则")
                            .font(.subheadline.weight(.medium))
                        NavigationLink("前往书源管理导入或启用更多书源") {
                            PureReadSourcesView()
                        }
                        .font(.caption)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            } else {
                ForEach(exploreSources, id: \.source.bookSourceUrl) { item in
                    Section {
                        NavigationLink {
                            PureReadExploreCategoryFeedView(source: item.source, initialCategory: item.categories.first)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(item.source.bookSourceName)
                                        .font(.headline)
                                    Spacer()
                                    Text("\(item.categories.count) 个分类")
                                        .font(.caption)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                }
                                Text(item.categories.prefix(6).map(\.title).joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                                    .lineLimit(2)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "筛选发现书源")
        .navigationTitle("按书源浏览")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 单个书源分类频道分页发现流

struct PureReadExploreCategoryFeedView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @AppStorage("pureread.pinnedExploreChannelsJSON") private var pinnedChannelsJSON: String = "[]"

    let source: PureReadBookSource
    let initialCategory: PureReadBookSourceService.ExploreCategory?

    @State private var categories: [PureReadBookSourceService.ExploreCategory] = []
    @State private var selectedCategory: PureReadBookSourceService.ExploreCategory? = nil
    @State private var books: [PureReadSearchResult] = []
    @State private var page = 1
    @State private var isLoading = false
    @State private var errorMessage: String? = nil

    private var pinnedChannels: [PureReadPinnedExploreChannel] {
        guard let data = pinnedChannelsJSON.data(using: .utf8),
              let arr = try? JSONDecoder().decode([PureReadPinnedExploreChannel].self, from: data) else {
            return []
        }
        return arr
    }

    private var isCurrentPinned: Bool {
        guard let cat = selectedCategory else { return false }
        return pinnedChannels.contains { $0.sourceURL == source.bookSourceUrl && $0.categoryURL == cat.url }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !categories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(categories) { cat in
                            let active = selectedCategory == cat
                            Button {
                                selectedCategory = cat
                                Task { await loadPage(reset: true) }
                            } label: {
                                Text(cat.title)
                                    .font(.caption.weight(active ? .semibold : .regular))
                                    .foregroundStyle(active ? ReadingTheme.onAccent : ReadingTheme.ink)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(active ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
            }

            if isLoading && books.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在拉取分类榜单…")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, books.isEmpty {
                VStack(spacing: 10) {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button("重试") { Task { await loadPage(reset: true) } }
                        .readingSecondaryButtonStyle()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(books) { item in
                        NavigationLink {
                            PureReadBookDetailView(book: item.toBook())
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                PureReadBookCoverView(
                                    title: item.title,
                                    author: item.author,
                                    coverURL: item.coverURL,
                                    cornerRadius: 4
                                )
                                .frame(width: 48, height: 66)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Text(item.author.isEmpty ? source.bookSourceName : item.author)
                                        .font(.caption)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                    if let intro = item.intro, !intro.isEmpty {
                                        Text(intro)
                                            .font(.caption2)
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                            .lineLimit(2)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    if !books.isEmpty {
                        Button {
                            Task { await loadPage(reset: false) }
                        } label: {
                            HStack {
                                Spacer()
                                if isLoading {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("加载更多（第 \(page + 1) 页）")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(ReadingTheme.accent)
                                }
                                Spacer()
                            }
                        }
                        .disabled(isLoading)
                    }
                }
                .listStyle(.plain)
                .refreshable {
                    await loadPage(reset: true)
                }
            }
        }
        .navigationTitle(source.bookSourceName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if selectedCategory != nil {
                    Button {
                        togglePinCurrentChannel()
                    } label: {
                        Image(systemName: isCurrentPinned ? "pin.fill" : "pin")
                    }
                }
            }
        }
        .task {
            categories = PureReadBookSourceService.exploreCategories(for: source)
            selectedCategory = initialCategory ?? categories.first
            await loadPage(reset: true)
        }
    }

    private func loadPage(reset: Bool) async {
        guard let cat = selectedCategory else { return }
        isLoading = true
        errorMessage = nil
        if reset {
            page = 1
            books = []
        } else {
            page += 1
        }
        defer { isLoading = false }
        do {
            let fetched = try await container.sourceService.fetchExploreBooks(
                categoryURL: cat.url,
                page: page,
                source: source
            )
            if reset {
                books = fetched
            } else {
                let existing = Set(books.map(\.bookUrl))
                books.append(contentsOf: fetched.filter { !existing.contains($0.bookUrl) })
            }
            if books.isEmpty {
                errorMessage = "该分类暂未解析到书籍条目"
            }
        } catch {
            errorMessage = "加载失败：\(error.localizedDescription)"
        }
    }

    private func togglePinCurrentChannel() {
        guard let cat = selectedCategory else { return }
        var list = pinnedChannels
        if let idx = list.firstIndex(where: { $0.sourceURL == source.bookSourceUrl && $0.categoryURL == cat.url }) {
            list.remove(at: idx)
            Toast.show("已取消常逛固定")
        } else {
            list.insert(PureReadPinnedExploreChannel(
                sourceURL: source.bookSourceUrl,
                sourceName: source.bookSourceName,
                title: cat.title,
                categoryURL: cat.url
            ), at: 0)
            Toast.show("已固定到「常逛榜单」")
        }
        if let data = try? JSONEncoder().encode(list),
           let raw = String(data: data, encoding: .utf8) {
            pinnedChannelsJSON = raw
        }
    }
}
