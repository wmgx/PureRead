import SwiftUI
import PureReadFoundation
import PureReadModels
import PureReadRuleEngine

/// 书源管理页（无嵌套 NavigationView，可安全由「我的」「找书」「书架」推入）：
/// 支持搜索、状态筛选、统一导入入口（URL 链接 / JSON 文本 / 本地文件 / 手动编辑）与导入前新增/更新/已有预览确认。
struct PureReadSourcesView: View {
    enum StatusFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case enabled = "已启用"
        case disabled = "已停用"
        var id: String { rawValue }
    }

    @EnvironmentObject private var container: PureReadAppContainer

    @State private var searchText = ""
    @State private var statusFilter: StatusFilter = .all
    @State private var showURLImportSheet = false
    @State private var showJSONImportSheet = false
    @State private var showFileImportPicker = false
    @State private var showManualCreateSheet = false
    @State private var showDebuggerSheet = false

    @State private var importURLText = ""
    @State private var isFetchingURL = false
    @State private var importJSONText = ""
    @State private var importError: String? = nil

    @State private var reviewCandidates: [PureReadBookSource] = []
    @State private var selectedCandidateURLs: Set<String> = []
    @State private var showImportReview = false
    @State private var pendingDeleteSource: PureReadBookSource? = nil

    @State private var manualName = ""
    @State private var manualURL = ""
    @State private var manualGroup = ""

    @State private var debugSampleInput = "<div class=\"book\"><a>纯阅示例</a></div>"
    @State private var debugRuleExpr = "class.book@tag.a@text"
    @State private var debugOutput = ""

    private var filteredSources: [PureReadBookSource] {
        container.sources.filter { src in
            switch statusFilter {
            case .all: break
            case .enabled: guard src.enabled else { return false }
            case .disabled: guard !src.enabled else { return false }
            }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return true }
            return src.bookSourceName.localizedCaseInsensitiveContains(q)
                || src.bookSourceUrl.localizedCaseInsensitiveContains(q)
                || (src.bookSourceGroup?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchAndFilterHeader

            if container.sources.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "globe")
                        .font(.largeTitle)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Text("暂无书源")
                        .font(.headline)
                        .foregroundStyle(ReadingTheme.ink)
                    Text("纯阅不内置第三方书源，支持通过网络链接、JSON 文本或本地文件导入你维护的书源配置。")
                        .font(.footnote)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    HStack(spacing: 10) {
                        Button("链接导入") { showURLImportSheet = true }
                            .readingProminentButtonStyle()
                        Button("文件导入") { showFileImportPicker = true }
                            .readingSecondaryButtonStyle()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredSources.isEmpty {
                VStack(spacing: 8) {
                    Text("当前筛选下无匹配书源")
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Section {
                        ForEach(filteredSources) { source in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(source.bookSourceName)
                                            .font(.body)
                                            .foregroundStyle(source.enabled ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                                            .lineLimit(1)
                                        if let grp = source.bookSourceGroup, !grp.isEmpty {
                                            Text(grp)
                                                .font(.caption2)
                                                .foregroundStyle(ReadingTheme.secondaryInk)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(ReadingTheme.accentSoft, in: Capsule())
                                                .lineLimit(1)
                                        }
                                    }
                                    Text(source.bookSourceUrl)
                                        .font(.caption2)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Toggle("", isOn: Binding(
                                    get: { source.enabled },
                                    set: { _ in Task { await container.toggleSourceEnabled(source) } }
                                ))
                                .labelsHidden()
                            }
                            .padding(.vertical, 2)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    pendingDeleteSource = source
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        Text("共 \(filteredSources.count) 条书源（已启用 \(container.sources.filter(\.enabled).count)）")
                            .textCase(nil)
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationTitle("书源管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    showDebuggerSheet = true
                } label: {
                    Image(systemName: "wrench.and.screwdriver")
                }

                Menu {
                    Button {
                        importURLText = ""
                        importError = nil
                        showURLImportSheet = true
                    } label: {
                        Label("网络链接导入（URL）", systemImage: "link")
                    }
                    Button {
                        importJSONText = ""
                        importError = nil
                        showJSONImportSheet = true
                    } label: {
                        Label("粘贴 JSON 导入", systemImage: "doc.on.clipboard")
                    }
                    Button {
                        showFileImportPicker = true
                    } label: {
                        Label("本地文件导入（.json / .zip）", systemImage: "folder")
                    }
                    Divider()
                    Button {
                        manualName = ""
                        manualURL = ""
                        manualGroup = ""
                        showManualCreateSheet = true
                    } label: {
                        Label("高级手动新建", systemImage: "square.and.pencil")
                    }
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .confirmationDialog("删除书源", isPresented: Binding(
            get: { pendingDeleteSource != nil },
            set: { if !$0 { pendingDeleteSource = nil } }
        ), titleVisibility: .visible) {
            if let target = pendingDeleteSource {
                Button("删除「\(target.bookSourceName)」", role: .destructive) {
                    Task {
                        await container.deleteSource(target)
                        pendingDeleteSource = nil
                    }
                }
            }
            Button("取消", role: .cancel) { pendingDeleteSource = nil }
        }
        .sheet(isPresented: $showFileImportPicker) {
            PureReadDocumentPicker(
                contentTypes: PureReadDocumentPicker.allImportableTypes,
                allowsMultipleSelection: false
            ) { urls in
                guard let url = urls.first else { return }
                Task { await parseAndReviewFile(url: url) }
            }
        }
        .sheet(isPresented: $showURLImportSheet) { urlImportSheet }
        .sheet(isPresented: $showJSONImportSheet) { jsonImportSheet }
        .sheet(isPresented: $showImportReview) { importReviewSheet }
        .sheet(isPresented: $showManualCreateSheet) { manualCreateSheet }
        .sheet(isPresented: $showDebuggerSheet) { debuggerSheet }
    }

    private var searchAndFilterHeader: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(ReadingTheme.secondaryInk)
                TextField("搜索书源名称、域名或分组", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .padding(.horizontal, 16)

            HStack(spacing: 8) {
                ForEach(StatusFilter.allCases) { f in
                    let selected = statusFilter == f
                    let num: Int = {
                        switch f {
                        case .all: return container.sources.count
                        case .enabled: return container.sources.filter(\.enabled).count
                        case .disabled: return container.sources.filter { !$0.enabled }.count
                        }
                    }()
                    Button {
                        statusFilter = f
                    } label: {
                        Text("\(f.rawValue) \(num)")
                            .font(.caption.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? ReadingTheme.onAccent : ReadingTheme.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selected ? ReadingTheme.accentFill : ReadingTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 10)
    }

    private var urlImportSheet: some View {
        ReadingNavigationStack {
            Form {
                Section {
                    TextField(text: $importURLText, prompt: Text(verbatim: "输入书源 JSON 链接（https://...）")) {
                        Text("链接")
                    }
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    if let importError {
                        Text(importError).font(.caption).foregroundStyle(.red)
                    }
                } header: {
                    Text("远程书源链接").textCase(nil)
                } footer: {
                    Text("获取后将先展示新增 / 更新 / 已有预览，由你确认后再写入书源库。")
                }
            }
            .navigationTitle("链接导入书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showURLImportSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isFetchingURL ? "获取中…" : "获取预览") {
                        Task { await fetchURLForReview() }
                    }
                    .disabled(isFetchingURL || importURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var jsonImportSheet: some View {
        ReadingNavigationStack {
            VStack(spacing: 12) {
                TextEditor(text: $importJSONText)
                    .font(.system(.caption, design: .monospaced))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(ReadingTheme.separator))
                    .padding()
                if let importError {
                    Text(importError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                }
            }
            .navigationTitle("粘贴书源 JSON")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showJSONImportSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("解析预览") {
                        prepareReview(fromRawJSON: importJSONText, dismissSheet: { showJSONImportSheet = false })
                    }
                    .disabled(importJSONText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var importReviewSheet: some View {
        let existingMap = Dictionary(uniqueKeysWithValues: container.sources.map { ($0.bookSourceUrl, $0) })
        let newCount = reviewCandidates.filter { existingMap[$0.bookSourceUrl] == nil }.count
        let updateCount = reviewCandidates.count - newCount

        return ReadingNavigationStack {
            List {
                Section {
                    HStack {
                        Text("共解析 \(reviewCandidates.count) 条")
                        Spacer()
                        Text("新增 \(newCount) · 更新/已有 \(updateCount)")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                }
                Section("选择要导入的书源（已选 \(selectedCandidateURLs.count)）") {
                    ForEach(reviewCandidates) { src in
                        let isNew = existingMap[src.bookSourceUrl] == nil
                        let picked = selectedCandidateURLs.contains(src.bookSourceUrl)
                        Button {
                            if picked { selectedCandidateURLs.remove(src.bookSourceUrl) }
                            else { selectedCandidateURLs.insert(src.bookSourceUrl) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(ReadingTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(src.bookSourceName)
                                        .font(.subheadline)
                                        .foregroundStyle(ReadingTheme.ink)
                                    Text(src.bookSourceUrl)
                                        .font(.caption2)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(isNew ? "新增" : "更新")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(isNew ? ReadingTheme.onAccent : ReadingTheme.secondaryInk)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(isNew ? ReadingTheme.accentFill : ReadingTheme.accentSoft, in: Capsule())
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("导入确认")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showImportReview = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入所选") {
                        let chosen = reviewCandidates.filter { selectedCandidateURLs.contains($0.bookSourceUrl) }
                        Task {
                            try? await container.libraryStore.upsertSources(chosen)
                            await container.reloadAll()
                            showImportReview = false
                            Toast.show("已导入 \(chosen.count) 条书源")
                        }
                    }
                    .disabled(selectedCandidateURLs.isEmpty)
                }
            }
        }
    }

    private var manualCreateSheet: some View {
        ReadingNavigationStack {
            Form {
                Section("基础信息") {
                    TextField("书源名称", text: $manualName)
                    TextField(text: $manualURL, prompt: Text(verbatim: "书源主域名（https://example.com）")) {
                        Text("主域名")
                    }
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    TextField("分组（可选）", text: $manualGroup)
                }
            }
            .navigationTitle("新建书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showManualCreateSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let name = manualName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let url = manualURL.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty, !url.isEmpty else { return }
                        let src = PureReadBookSource(
                            bookSourceUrl: url,
                            bookSourceName: name,
                            bookSourceGroup: manualGroup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : manualGroup
                        )
                        Task {
                            try? await container.libraryStore.upsertSources([src])
                            await container.reloadAll()
                            showManualCreateSheet = false
                            Toast.show("已保存书源「\(name)」")
                        }
                    }
                    .disabled(manualName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || manualURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var debuggerSheet: some View {
        ReadingNavigationStack {
            Form {
                Section("样本输入（HTML / JSON）") {
                    TextEditor(text: $debugSampleInput)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 80)
                }
                Section("规则表达式（CSS / XPath / JSONPath / Regex / @js:）") {
                    TextField("规则", text: $debugRuleExpr)
                        .font(.system(.caption, design: .monospaced))
                    Button("执行调试") {
                        Task {
                            do {
                                let items = try await container.ruleEngine.evaluateList(
                                    rule: debugRuleExpr,
                                    input: debugSampleInput
                                )
                                debugOutput = items.isEmpty ? "(空结果)" : items.joined(separator: "\n")
                            } catch {
                                debugOutput = "错误：\(error.localizedDescription)"
                            }
                        }
                    }
                }
                Section("输出结果") {
                    Text(debugOutput.isEmpty ? "尚未执行" : debugOutput)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
                Section("引擎遥测") {
                    let planMetrics = PureReadRulePlanCache.shared.metrics
                    let vmMetrics = PureReadJSVMPool.shared.metrics
                    PureReadLabeledRow("AST 计划缓存", value: "\(planMetrics.count) 条（命中 \(planMetrics.hits)）")
                    PureReadLabeledRow("JS VM 池", value: "\(vmMetrics.vmAllocations) 实例 / \(vmMetrics.totalCheckouts) 次复用")
                }
            }
            .navigationTitle("规则调试台")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showDebuggerSheet = false }
                }
            }
        }
    }

    private func fetchURLForReview() async {
        let raw = importURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = raw.contains("://") ? raw : "https://\(raw)"
        guard let url = URL(string: normalized) else {
            importError = "链接格式无效"
            return
        }
        isFetchingURL = true
        importError = nil
        defer { isFetchingURL = false }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                importError = "服务器返回 HTTP \(http.statusCode)"
                return
            }
            let text = PureReadTextDecoder.decode(data: data)
            prepareReview(fromRawJSON: text, dismissSheet: { showURLImportSheet = false })
        } catch {
            importError = "拉取失败：\(error.localizedDescription)"
        }
    }

    private func parseAndReviewFile(url: URL) async {
        do {
            let data = try PureReadLocalBookStore.readCoordinatedData(from: url)
            let text = PureReadTextDecoder.decode(data: data)
            prepareReview(fromRawJSON: text, dismissSheet: {})
        } catch {
            Toast.show("读取文件失败：\(error.localizedDescription)", kind: .warning)
        }
    }

    private func prepareReview(fromRawJSON raw: String, dismissSheet: () -> Void) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8), !data.isEmpty else {
            importError = "内容为空"
            return
        }
        do {
            let decoder = JSONDecoder()
            let decoded: [PureReadBookSource]
            if trimmed.hasPrefix("[") {
                decoded = try decoder.decode([PureReadBookSource].self, from: data)
            } else {
                decoded = [try decoder.decode(PureReadBookSource.self, from: data)]
            }
            guard !decoded.isEmpty else {
                importError = "未解析到任何有效书源"
                return
            }
            reviewCandidates = decoded
            selectedCandidateURLs = Set(decoded.map(\.bookSourceUrl))
            importError = nil
            dismissSheet()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                showImportReview = true
            }
        } catch {
            importError = "JSON 解析失败：\(error.localizedDescription)"
        }
    }
}
