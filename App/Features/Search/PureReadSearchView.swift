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
    @State private var activeSearchKeyword = ""
    @State private var isSearchActive = false
    @State private var originsByKey: [String: [PureReadSearchResult]] = [:]
    @State private var seenOriginKeys: Set<String> = []
    @State private var searchAggregator = PureReadSearchAggregator<PureReadSearchResult>()
    @State private var relevantResults: [PureReadSearchResult] = []
    @State private var unrelatedResults: [PureReadSearchResult] = []
    @State private var showUnrelatedResults = false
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
            return enabledSources.filter { src in
                let effectiveGroup = container.sourceManager.effectiveGroupText(for: src)
                return PureReadSourcesView.parseGroupTokens(from: effectiveGroup).contains(g)
            }
        case .single(let url):
            return container.sources.filter { $0.bookSourceUrl == url }
        }
    }

    private var exploreConfigSignature: Int {
        var hasher = Hasher()
        for src in container.sources where src.enabled {
            hasher.combine(src.bookSourceUrl)
            hasher.combine(src.enabledExplore)
            hasher.combine(src.exploreUrl)
        }
        return hasher.finalize()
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

    private var effectiveKeyword: String {
        let active = activeSearchKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        return active.isEmpty ? keyword.trimmingCharacters(in: .whitespacesAndNewlines) : active
    }

    private var displayedResults: [PureReadSearchResult] {
        let q = effectiveKeyword
        let preparedQuery = PureReadSearchQuery(keyword: q)
        var list = relevantResults
        if preciseMatch && !preparedQuery.normalized.isEmpty {
            list = list.filter {
                PureReadSearchAggregator<PureReadSearchResult>.evaluateRelevance(hit: $0, query: preparedQuery).isPreciseMatch
            }
        }
        switch sortMode {
        case .relevance:
            // relevantResults 已由 PureReadSearchAggregator 按关联度档位、多源命中数与书源权重排好序
            return list
        case .sourceCount:
            return list.map { hit in
                (
                    hit: hit,
                    count: max(hit.originCount, originsFor(hit).count),
                    rel: PureReadSearchAggregator<PureReadSearchResult>.evaluateRelevance(hit: hit, query: preparedQuery)
                )
            }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                if lhs.rel.tier != rhs.rel.tier { return lhs.rel.tier < rhs.rel.tier }
                return lhs.rel.detailScore > rhs.rel.detailScore
            }
            .map(\.hit)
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
        activeSearchKeyword = ""
        originsByKey = [:]
        seenOriginKeys = []
        searchAggregator = PureReadSearchAggregator()
        relevantResults = []
        unrelatedResults = []
        showUnrelatedResults = false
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
            .onChange(of: exploreConfigSignature) { _ in
                refreshExploreReadyCount()
            }
            .onChange(of: scope) { _ in
                if hasSearched && !effectiveKeyword.isEmpty {
                    triggerSearch(reset: true)
                }
            }
            .onDisappear {
                if isSearching {
                    searchTask?.cancel()
                    searchTask = nil
                    isSearching = false
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                if isSearching {
                    searchTask?.cancel()
                    searchTask = nil
                    isSearching = false
                }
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
                            let originHost = PureReadSourceDeduplication.extractHost(from: origin.sourceID)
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
                                    if !originHost.isEmpty {
                                        Text(originHost)
                                            .font(.caption2)
                                            .foregroundStyle(ReadingTheme.tertiaryInk)
                                            .lineLimit(1)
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
                    .foregroundStyle(ReadingTheme.accent)
                Text("搜索书名或作者")
                    .font(.body)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                Spacer()
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 54)
            .background(ReadingTheme.accentSoft, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(PureReadPressStyle(scale: 0.99))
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
                        activeSearchKeyword = ""
                        originsByKey = [:]
                        seenOriginKeys = []
                        searchAggregator = PureReadSearchAggregator()
                        relevantResults = []
                        unrelatedResults = []
                        showUnrelatedResults = false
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

                let visiblePinnedChannels: [(channel: PureReadPinnedExploreChannel, source: PureReadBookSource)] = pinnedChannels.compactMap { ch in
                    guard let src = container.sources.first(where: {
                        $0.bookSourceUrl == ch.sourceURL && $0.enabled && $0.enabledExplore
                    }) else {
                        return nil
                    }
                    return (ch, src)
                }
                if !visiblePinnedChannels.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("常逛榜单")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(visiblePinnedChannels, id: \.channel.id) { item in
                                    NavigationLink {
                                        PureReadExploreCategoryFeedView(
                                            source: item.source,
                                            initialCategory: PureReadBookSourceService.ExploreCategory(
                                                title: item.channel.title,
                                                url: item.channel.categoryURL
                                            )
                                        )
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.channel.title)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(ReadingTheme.ink)
                                            Text(item.source.bookSourceName)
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
                    .padding(.bottom, 2)
                }

                PureReadSettingsSection(title: "书库") {
                    NavigationLink {
                        if enabledSources.isEmpty {
                            PureReadSourcesView()
                        } else {
                            PureReadExploreSourcesView()
                        }
                    } label: {
                        PureReadSettingsRow(
                            title: "按书源浏览",
                            icon: "books.vertical",
                            subtitle: enabledSources.isEmpty ? "添加书源后浏览分类和榜单"
                                : (cachedExploreReadyCount > 0
                                   ? "\(cachedExploreReadyCount) 个书源提供分类和榜单"
                                   : "\(enabledSources.count) 个启用书源")
                        )
                    }
                    .buttonStyle(PureReadPressStyle())

                    NavigationLink {
                        PureReadOPDSBrowserView()
                    } label: {
                        PureReadSettingsRow(
                            title: "OPDS 书库",
                            icon: "server.rack",
                            subtitle: "连接个人或公版书库",
                            showsSeparator: false
                        )
                    }
                    .buttonStyle(PureReadPressStyle())
                }

                PureReadSettingsSection(title: "导入与管理") {
                    NavigationLink {
                        PureReadSourcesView()
                    } label: {
                        PureReadSettingsRow(
                            title: "管理书源",
                            icon: "globe",
                            value: container.sources.isEmpty ? nil : "\(container.sources.count) 条"
                        )
                    }
                    .buttonStyle(PureReadPressStyle())

                    NavigationLink {
                        PureReadWiFiTransferView()
                    } label: {
                        PureReadSettingsRow(
                            title: "Wi-Fi 局域网传书",
                            icon: "wifi",
                            showsSeparator: false
                        )
                    }
                    .buttonStyle(PureReadPressStyle())
                }
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(.bottom, container.audioController.hasActiveSession ? 96 : 24)
        }
    }


    private var resultsBody: some View {
        let results = displayedResults
        let queryLabel = effectiveKeyword
        let shelfBookURLs = Set(container.books.map(\.bookUrl))
        let shelfBookKeys = Set(container.books.map {
            PureReadSearchAggregator<PureReadSearchResult>.mergeKey(title: $0.name, author: $0.author)
        })
        let showingFilteredOnly = results.isEmpty && !isSearching && !preciseMatch && showUnrelatedResults && !unrelatedResults.isEmpty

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

            if results.isEmpty && isSearching {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在检索与「\(queryLabel)」相关的书籍…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                    if !preciseMatch && !unrelatedResults.isEmpty {
                        Text("已自动过滤 \(unrelatedResults.count) 本无关书源结果")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 32)
            } else if results.isEmpty && !isSearching && !showingFilteredOnly {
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
                    } else if preciseMatch && !relevantResults.isEmpty {
                        Text("暂无精准匹配「\(queryLabel)」的书籍")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ReadingTheme.ink)
                        Text("另有 \(relevantResults.count) 本关联度较高的模糊匹配结果")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        Button("关闭精准搜索（查看 \(relevantResults.count) 本）") {
                            preciseMatch = false
                        }
                        .readingSecondaryButtonStyle()
                    } else if !preciseMatch && !unrelatedResults.isEmpty {
                        Text("未找到与「\(queryLabel)」直接关联的书籍")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ReadingTheme.ink)
                        Text("已自动过滤书源返回的 \(unrelatedResults.count) 本无关推荐结果")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        Button("重新搜索") { triggerSearch(reset: true) }
                            .readingSecondaryButtonStyle()
                        Button("查看已过滤的 \(unrelatedResults.count) 条结果") {
                            showUnrelatedResults = true
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                    } else {
                        Text("未找到与「\(queryLabel)」相关的书籍")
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
                            searchResultRow(
                                hit: hit,
                                shelfBookURLs: shelfBookURLs,
                                shelfBookKeys: shelfBookKeys,
                                showSeparator: idx < results.count - 1
                            )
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

                        if !preciseMatch && !unrelatedResults.isEmpty {
                            VStack(spacing: 0) {
                                Button {
                                    showUnrelatedResults.toggle()
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "line.3.horizontal.decrease")
                                            .font(.caption2)
                                        Text(
                                            showingFilteredOnly
                                                ? "以下 \(unrelatedResults.count) 本未命中「\(queryLabel)」"
                                                : "已过滤 \(unrelatedResults.count) 本低关联结果"
                                        )
                                        .font(.caption)
                                        Spacer()
                                        Text(showUnrelatedResults ? "收起" : "展开查看")
                                            .font(.caption.weight(.medium))
                                        Image(systemName: showUnrelatedResults ? "chevron.up" : "chevron.down")
                                            .font(.caption2)
                                    }
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .padding(.horizontal, 20)
                                .padding(.top, results.isEmpty ? 4 : 10)
                                .padding(.bottom, showUnrelatedResults ? 6 : 8)

                                if showUnrelatedResults {
                                    ForEach(Array(unrelatedResults.enumerated()), id: \.element.id) { idx, hit in
                                        searchResultRow(
                                            hit: hit,
                                            shelfBookURLs: shelfBookURLs,
                                            shelfBookKeys: shelfBookKeys,
                                            showSeparator: idx < unrelatedResults.count - 1
                                        )
                                        .opacity(0.85)
                                    }
                                }
                            }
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

    @ViewBuilder
    private func searchResultRow(
        hit: PureReadSearchResult,
        shelfBookURLs: Set<String>,
        shelfBookKeys: Set<String>,
        showSeparator: Bool
    ) -> some View {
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

        if showSeparator {
            Rectangle()
                .fill(ReadingTheme.separator)
                .frame(height: 0.5)
                .padding(.leading, 90)
                .padding(.trailing, 20)
        }
    }

    private var scopePickerSheet: some View {
        let q = scopeSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let allGroups = Array(Set(enabledSources.flatMap { src in
            PureReadSourcesView.parseGroupTokens(from: container.sourceManager.effectiveGroupText(for: src))
        })).sorted()
        let groups = q.isEmpty ? allGroups : allGroups.filter { $0.localizedCaseInsensitiveContains(q) }
        let matchedSources = q.isEmpty ? enabledSources : enabledSources.filter { src in
            let effectiveGroup = container.sourceManager.effectiveGroupText(for: src)
            return src.bookSourceName.localizedCaseInsensitiveContains(q)
                || src.bookSourceUrl.localizedCaseInsensitiveContains(q)
                || PureReadSourceDeduplication.displayHost(for: src).localizedCaseInsensitiveContains(q)
                || (effectiveGroup?.localizedCaseInsensitiveContains(q) ?? false)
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
                        let hostText = PureReadSourceDeduplication.displayHost(for: src)
                        Button {
                            scope = .single(src.bookSourceUrl)
                            showScopeSheet = false
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(src.bookSourceName)
                                        .foregroundStyle(ReadingTheme.ink)
                                        .lineLimit(1)
                                    if !hostText.isEmpty {
                                        Text(hostText)
                                            .font(.caption2)
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                            .lineLimit(1)
                                    }
                                }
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
        cachedExploreReadyCount = enabledSources.filter {
            $0.enabledExplore && PureReadBookSourceService.supportsExplore(for: $0)
        }.count
    }

    private static func mergeKey(for hit: PureReadSearchResult) -> String {
        PureReadSearchAggregator<PureReadSearchResult>.mergeKey(title: hit.title, author: hit.author)
    }

    private func originsFor(_ hit: PureReadSearchResult) -> [PureReadSearchResult] {
        originsByKey[Self.mergeKey(for: hit)] ?? [hit]
    }

    private func triggerSearch(reset: Bool) {
        let trimmedInput = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = reset
            ? (trimmedInput.isEmpty ? effectiveKeyword : trimmedInput)
            : effectiveKeyword
        guard !q.isEmpty else { return }
        if reset {
            saveSearchHistory(q)
        }
        let gen = UUID()
        searchGeneration = gen
        searchTask?.cancel()

        let targets = searchableScopedSources
        let qualityScores = Dictionary(
            targets.map { ($0.bookSourceUrl, $0.weight) },
            uniquingKeysWith: { first, _ in first }
        )

        if reset {
            activeSearchKeyword = q
            currentPage = 1
            originsByKey = [:]
            seenOriginKeys = []
            searchAggregator = PureReadSearchAggregator(qualityScores: qualityScores)
            relevantResults = []
            unrelatedResults = []
            showUnrelatedResults = false
            sourceLatenciesMs = [:]
        } else {
            currentPage += 1
        }

        let targetPage = currentPage
        let baseAggregator = reset ? PureReadSearchAggregator<PureReadSearchResult>(qualityScores: qualityScores) : searchAggregator
        let baseRelevantEmpty = reset ? true : relevantResults.isEmpty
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

            var aggregator = baseAggregator
            if !reset {
                aggregator.ingest([], updatedQualityScores: qualityScores)
            }
            let preparedQuery = PureReadSearchQuery(keyword: q)
            var bucketMap = baseOrigins
            var seenOrigins = baseSeenOrigins
            var latencies = baseLatencies
            var doneCount = 0
            var hitSourceCount = 0
            var hasDirtyChanges = false
            var hasFlushedFirstRelevantHit = !baseRelevantEmpty
            var lastFlushTime = Date.distantPast
            let flushInterval: TimeInterval = 0.14

            @MainActor
            func flushToState() {
                guard searchGeneration == gen else { return }
                let partition = aggregator.rankedPartition(for: preparedQuery)
                originsByKey = bucketMap
                seenOriginKeys = seenOrigins
                searchAggregator = aggregator
                relevantResults = partition.relevant
                unrelatedResults = partition.unrelated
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
                perSourceTimeoutSeconds: 25
            )

            for await outcome in stream {
                if Task.isCancelled || searchGeneration != gen { break }
                doneCount += 1
                if outcome.latencySeconds > 0 {
                    latencies[outcome.sourceID] = max(1, Int((outcome.latencySeconds * 1000.0).rounded()))
                }
                var shouldFlushImmediately = false
                if !outcome.payload.isEmpty {
                    var newHits: [PureReadSearchResult] = []
                    var sourceHasRelevantHit = false
                    var addedNewRelevantHit = false
                    for hit in outcome.payload {
                        let isRel = PureReadSearchAggregator<PureReadSearchResult>.evaluateRelevance(
                            hit: hit,
                            query: preparedQuery
                        ).isRelevant
                        if isRel {
                            sourceHasRelevantHit = true
                        }
                        let originKey = "\(hit.sourceID)|\(hit.bookUrl)"
                        guard seenOrigins.insert(originKey).inserted else { continue }
                        newHits.append(hit)
                        let key = Self.mergeKey(for: hit)
                        bucketMap[key, default: []].append(hit)
                        if isRel {
                            addedNewRelevantHit = true
                        }
                    }
                    if sourceHasRelevantHit {
                        hitSourceCount += 1
                    }
                    if !newHits.isEmpty {
                        aggregator.ingest(newHits)
                    }
                    if addedNewRelevantHit && !hasFlushedFirstRelevantHit {
                        hasFlushedFirstRelevantHit = true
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

    private struct ExploreSourceItem: Identifiable {
        var id: String { source.bookSourceUrl }
        let source: PureReadBookSource
        let categories: [PureReadBookSourceService.ExploreCategory]
        let isDynamic: Bool
    }

    private var exploreSources: [ExploreSourceItem] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return container.sources
            .filter { $0.enabled && $0.enabledExplore }
            .compactMap { src -> ExploreSourceItem? in
                guard PureReadBookSourceService.supportsExplore(for: src) else { return nil }
                let cats = PureReadBookSourceService.exploreCategories(for: src)
                let isDynamic = cats.isEmpty && PureReadBookSourceService.hasDynamicExploreCategories(for: src)
                guard !cats.isEmpty || isDynamic else { return nil }
                let effectiveGroup = container.sourceManager.effectiveGroupText(for: src)
                if !q.isEmpty
                    && !src.bookSourceName.localizedCaseInsensitiveContains(q)
                    && !PureReadSourceDeduplication.displayHost(for: src).localizedCaseInsensitiveContains(q)
                    && !(effectiveGroup?.localizedCaseInsensitiveContains(q) ?? false) {
                    return nil
                }
                return ExploreSourceItem(source: src, categories: cats, isDynamic: isDynamic)
            }
    }

    var body: some View {
        let items = exploreSources
        List {
            if items.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "safari")
                            .font(.title2)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Text("当前已启用书源暂未开启或配置发现分类规则")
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
                ForEach(items) { item in
                    Section {
                        NavigationLink {
                            PureReadExploreCategoryFeedView(source: item.source, initialCategory: item.categories.first)
                        } label: {
                            let hostText = PureReadSourceDeduplication.displayHost(for: item.source)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.source.bookSourceName)
                                            .font(.headline)
                                        if !hostText.isEmpty {
                                            Text(hostText)
                                                .font(.caption2)
                                                .foregroundStyle(ReadingTheme.tertiaryInk)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Text(item.isDynamic ? "动态分类" : "\(item.categories.count) 个分类")
                                        .font(.caption)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                }
                                Text(
                                    item.isDynamic
                                        ? "进入后动态解析发现分类"
                                        : item.categories.prefix(6).map(\.title).joined(separator: " · ")
                                )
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
    @State private var layoutItems: [PureReadBookSourceService.ExploreCategory] = []
    @State private var showCategoryGrid = false
    @State private var selectedCategory: PureReadBookSourceService.ExploreCategory? = nil
    @State private var books: [PureReadSearchResult] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var isLoadingCategories = false
    @State private var isLoading = false
    @State private var errorMessage: String? = nil
    @State private var paginationErrorMessage: String? = nil
    @State private var loadTask: Task<Void, Never>? = nil
    @State private var loadGeneration = UUID()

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
                HStack(spacing: 0) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(categories) { cat in
                                let active = selectedCategory == cat
                                Button {
                                    showCategoryGrid = false
                                    guard selectedCategory != cat else { return }
                                    selectedCategory = cat
                                    startLoad(reset: true)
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
                        .padding(.leading, 16)
                        .padding(.trailing, 8)
                        .padding(.vertical, 10)
                    }

                    if categories.count > 5 || layoutItems.contains(where: \.isGroupHeader) {
                        Button {
                            withAnimation(PRMotion.snappy) {
                                showCategoryGrid.toggle()
                            }
                        } label: {
                            Image(systemName: showCategoryGrid ? "chevron.up" : "square.grid.2x2")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(showCategoryGrid ? ReadingTheme.accent : ReadingTheme.secondaryInk)
                                .frame(width: 34, height: 32)
                                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showCategoryGrid ? "收起全部分类网格" : "展开全部分类网格")
                        .padding(.trailing, 12)
                    }
                }
                Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)

                if showCategoryGrid {
                    exploreFlexGridPanel
                    Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
                }
            }

            if isLoadingCategories {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在解析发现分类…")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isLoading && books.isEmpty {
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
                    if selectedCategory != nil {
                        Button("重试") { startLoad(reset: true) }
                            .readingSecondaryButtonStyle()
                    }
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

                    if let paginationErrorMessage, !books.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.statusWarning)
                            Text(paginationErrorMessage)
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(2)
                            Spacer(minLength: 4)
                            Button("重试") {
                                startLoad(reset: false)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ReadingTheme.accent)
                            .buttonStyle(.plain)
                            .disabled(isLoading)
                        }
                        .padding(.vertical, 4)
                    }

                    if !books.isEmpty {
                        if hasMore {
                            Button {
                                startLoad(reset: false)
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
                        } else {
                            HStack {
                                Spacer()
                                Text("已加载全部内容")
                                    .font(.caption)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                                Spacer()
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable {
                    startLoad(reset: true)
                    await loadTask?.value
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
            let staticLayout = PureReadBookSourceService.exploreLayoutItems(for: source)
            if !staticLayout.isEmpty {
                layoutItems = staticLayout
                categories = staticLayout.filter { !$0.isGroupHeader }
            } else if PureReadBookSourceService.hasDynamicExploreCategories(for: source) {
                isLoadingCategories = true
                let dynamicLayout = await container.sourceService.exploreLayoutItemsAsync(for: source)
                guard !Task.isCancelled else { return }
                isLoadingCategories = false
                layoutItems = dynamicLayout
                categories = dynamicLayout.filter { !$0.isGroupHeader }
            } else {
                layoutItems = []
                categories = []
            }

            if let initialCategory {
                if let matched = categories.first(where: { $0.url == initialCategory.url }) {
                    selectedCategory = matched
                } else if source.enabledExplore {
                    selectedCategory = initialCategory
                } else {
                    selectedCategory = nil
                }
            } else {
                selectedCategory = categories.first
            }

            if selectedCategory != nil {
                startLoad(reset: true)
            } else {
                errorMessage = source.enabledExplore ? "未解析到可用的发现分类" : "该书源已关闭发现功能"
            }
        }
        .onDisappear {
            loadTask?.cancel()
        }
    }

    private struct ExploreLayoutSection: Identifiable {
        let id: String
        let header: String?
        let columns: Int
        let items: [PureReadBookSourceService.ExploreCategory]
    }

    private var groupedExploreSections: [ExploreLayoutSection] {
        let sourceItems = layoutItems.isEmpty ? categories : layoutItems
        var sections: [ExploreLayoutSection] = []
        var currentHeader: String? = nil
        var bucket: [PureReadBookSourceService.ExploreCategory] = []

        func inferColumns(for items: [PureReadBookSourceService.ExploreCategory]) -> Int {
            let bases = items.compactMap(\.flexBasisPercent).filter { $0 > 0 && $0 < 0.95 }
            guard !bases.isEmpty else {
                return items.contains(where: { $0.title.count > 6 }) ? 3 : 4
            }
            let avg = bases.reduce(0, +) / Double(bases.count)
            if avg <= 0.28 { return 4 }
            if avg <= 0.37 { return 3 }
            if avg <= 0.55 { return 2 }
            return 1
        }

        func flushBucket() {
            guard !bucket.isEmpty else { return }
            sections.append(ExploreLayoutSection(
                id: "sec-\(sections.count)-\(currentHeader ?? "root")",
                header: currentHeader,
                columns: inferColumns(for: bucket),
                items: bucket
            ))
            bucket = []
        }

        for item in sourceItems {
            if item.isGroupHeader {
                flushBucket()
                currentHeader = item.title
            } else if let basis = item.flexBasisPercent, basis >= 0.85, item.url.isEmpty {
                flushBucket()
                currentHeader = item.title
            } else {
                bucket.append(item)
            }
        }
        flushBucket()
        return sections
    }

    private var exploreFlexGridPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(groupedExploreSections) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        if let header = section.header, !header.isEmpty {
                            Text(header)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .padding(.top, 2)
                        }
                        let cols = Array(
                            repeating: GridItem(.flexible(), spacing: 8),
                            count: max(1, section.columns)
                        )
                        LazyVGrid(columns: cols, spacing: 8) {
                            ForEach(section.items) { cat in
                                let active = selectedCategory == cat
                                Button {
                                    withAnimation(PRMotion.snappy) {
                                        showCategoryGrid = false
                                    }
                                    guard selectedCategory != cat else { return }
                                    selectedCategory = cat
                                    startLoad(reset: true)
                                } label: {
                                    Text(cat.title)
                                        .font(.caption.weight(active ? .semibold : .regular))
                                        .foregroundStyle(active ? ReadingTheme.onAccent : ReadingTheme.ink)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 8)
                                        .background(
                                            active ? ReadingTheme.accentFill : ReadingTheme.flatCard,
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(maxHeight: 280)
        .background(ReadingTheme.surface)
    }

    @MainActor
    private func startLoad(reset: Bool) {
        if !reset && (isLoading || !hasMore) { return }
        guard let cat = selectedCategory else { return }

        loadTask?.cancel()
        let generation = UUID()
        loadGeneration = generation
        let targetPage = reset ? 1 : (page + 1)

        isLoading = true
        paginationErrorMessage = nil
        if reset {
            errorMessage = nil
            hasMore = true
            page = 1
            books = []
        }

        let sourceService = container.sourceService
        let currentSource = source

        loadTask = Task { @MainActor in
            defer {
                if loadGeneration == generation {
                    isLoading = false
                }
            }
            do {
                let fetched = try await sourceService.fetchExploreBooks(
                    categoryURL: cat.url,
                    page: targetPage,
                    source: currentSource
                )
                guard !Task.isCancelled, loadGeneration == generation else { return }

                if reset {
                    var seen = Set<String>()
                    let unique = fetched.filter { seen.insert($0.bookUrl).inserted }
                    books = unique
                    page = 1
                    hasMore = !unique.isEmpty
                    if books.isEmpty {
                        errorMessage = "该分类暂未解析到书籍条目"
                    }
                } else {
                    let existing = Set(books.map(\.bookUrl))
                    var seenNew = Set<String>()
                    let newUniqueBooks = fetched.filter {
                        !existing.contains($0.bookUrl) && seenNew.insert($0.bookUrl).inserted
                    }
                    page = targetPage
                    if fetched.isEmpty || newUniqueBooks.isEmpty {
                        hasMore = false
                    } else {
                        books.append(contentsOf: newUniqueBooks)
                    }
                }
            } catch {
                guard !Task.isCancelled, loadGeneration == generation else { return }
                if books.isEmpty {
                    errorMessage = "加载失败：\(error.localizedDescription)"
                } else {
                    let pageError = "第 \(targetPage) 页加载失败：\(error.localizedDescription)"
                    paginationErrorMessage = pageError
                    Toast.show(pageError, kind: .warning)
                }
            }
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
