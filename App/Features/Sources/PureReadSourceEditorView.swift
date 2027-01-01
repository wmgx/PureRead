import PureReadFoundation
import PureReadModels
import PureReadRuleEngine
import SwiftUI
import WebKit

// MARK: - 书源高阶规则编辑器（规则表单 ↔ 原始 JSON 双向编辑 + 草稿态即改即测）

struct PureReadSourceEditorView: View {
    enum EditorTab: String, CaseIterable, Identifiable {
        case form = "规则表单"
        case rawJSON = "原始 JSON"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let originalSource: PureReadBookSource
    let isNew: Bool
    let initialCustomGroupOverride: String?
    let onSaved: ((PureReadBookSource) -> Void)?

    @State private var activeTab: EditorTab = .form
    @State private var baseSourceSnapshot: PureReadBookSource
    @State private var workingExtraFields: [String: PureJSONValue]

    @State private var name: String
    @State private var url: String
    @State private var group: String
    @State private var customGroupOverride: String
    @State private var weight: Int
    @State private var enabled: Bool
    @State private var enabledExplore: Bool
    @State private var bookSourceComment: String
    @State private var header: String
    @State private var concurrentRate: String
    @State private var jsLib: String
    @State private var loginUrl: String
    @State private var loginCheckJs: String
    @State private var searchUrl: String
    @State private var exploreUrl: String
    @State private var bookUrlPattern: String

    @State private var sBookList: String
    @State private var sName: String
    @State private var sAuthor: String
    @State private var sBookUrl: String
    @State private var sCoverUrl: String
    @State private var sIntro: String
    @State private var sLastChapter: String
    @State private var sKind: String
    @State private var sWordCount: String
    @State private var sCheckKeyWord: String

    @State private var showExploreRuleFields: Bool
    @State private var eBookList: String
    @State private var eName: String
    @State private var eAuthor: String
    @State private var eBookUrl: String
    @State private var eCoverUrl: String
    @State private var eIntro: String
    @State private var eLastChapter: String
    @State private var eKind: String
    @State private var eWordCount: String

    @State private var iInit: String
    @State private var iName: String
    @State private var iAuthor: String
    @State private var iIntro: String
    @State private var iCoverUrl: String
    @State private var iTocUrl: String
    @State private var iKind: String
    @State private var iLastChapter: String

    @State private var tChapterList: String
    @State private var tChapterName: String
    @State private var tChapterUrl: String
    @State private var tIsVolume: String
    @State private var tNextTocUrl: String
    @State private var tFormatJs: String

    @State private var cContent: String
    @State private var cTitle: String
    @State private var cNextContentUrl: String
    @State private var cReplaceRegex: String
    @State private var cSourceRegex: String
    @State private var cWebJs: String

    @State private var rawJSONText: String = ""
    @State private var rawJSONError: String? = nil

    @State private var liveDebugDraft: PureReadBookSource? = nil
    @State private var loginDraft: PureReadBookSource? = nil
    @State private var isSaving = false

    init(
        source: PureReadBookSource,
        isNew: Bool = false,
        initialCustomGroupOverride: String? = nil,
        onSaved: ((PureReadBookSource) -> Void)? = nil
    ) {
        self.originalSource = source
        self.isNew = isNew
        self.initialCustomGroupOverride = initialCustomGroupOverride
        self.onSaved = onSaved

        _baseSourceSnapshot = State(initialValue: source)
        _workingExtraFields = State(initialValue: source.extraFields)
        _name = State(initialValue: source.bookSourceName)
        _url = State(initialValue: source.bookSourceUrl)
        _group = State(initialValue: source.bookSourceGroup ?? "")
        _customGroupOverride = State(initialValue: initialCustomGroupOverride ?? "")
        _weight = State(initialValue: source.weight)
        _enabled = State(initialValue: source.enabled)
        _enabledExplore = State(initialValue: source.enabledExplore)
        _bookSourceComment = State(initialValue: source.bookSourceComment ?? "")
        _header = State(initialValue: source.header ?? "")
        _concurrentRate = State(initialValue: source.concurrentRate ?? "")
        _jsLib = State(initialValue: source.jsLib ?? "")
        _loginUrl = State(initialValue: source.loginUrl ?? "")
        _loginCheckJs = State(initialValue: source.loginCheckJs ?? "")
        _searchUrl = State(initialValue: source.searchUrl ?? "")
        _exploreUrl = State(initialValue: source.exploreUrl ?? "")
        _bookUrlPattern = State(initialValue: source.bookUrlPattern ?? "")

        _sBookList = State(initialValue: source.ruleSearch?.bookList ?? "")
        _sName = State(initialValue: source.ruleSearch?.name ?? "")
        _sAuthor = State(initialValue: source.ruleSearch?.author ?? "")
        _sBookUrl = State(initialValue: source.ruleSearch?.bookUrl ?? "")
        _sCoverUrl = State(initialValue: source.ruleSearch?.coverUrl ?? "")
        _sIntro = State(initialValue: source.ruleSearch?.intro ?? "")
        _sLastChapter = State(initialValue: source.ruleSearch?.lastChapter ?? "")
        _sKind = State(initialValue: source.ruleSearch?.kind ?? "")
        _sWordCount = State(initialValue: source.ruleSearch?.wordCount ?? "")
        _sCheckKeyWord = State(initialValue: source.ruleSearch?.checkKeyWord ?? "")

        let hasExploreRule = source.ruleExplore != nil
        _showExploreRuleFields = State(initialValue: hasExploreRule)
        _eBookList = State(initialValue: source.ruleExplore?.bookList ?? "")
        _eName = State(initialValue: source.ruleExplore?.name ?? "")
        _eAuthor = State(initialValue: source.ruleExplore?.author ?? "")
        _eBookUrl = State(initialValue: source.ruleExplore?.bookUrl ?? "")
        _eCoverUrl = State(initialValue: source.ruleExplore?.coverUrl ?? "")
        _eIntro = State(initialValue: source.ruleExplore?.intro ?? "")
        _eLastChapter = State(initialValue: source.ruleExplore?.lastChapter ?? "")
        _eKind = State(initialValue: source.ruleExplore?.kind ?? "")
        _eWordCount = State(initialValue: source.ruleExplore?.wordCount ?? "")

        _iInit = State(initialValue: source.ruleBookInfo?.initializeRule ?? "")
        _iName = State(initialValue: source.ruleBookInfo?.name ?? "")
        _iAuthor = State(initialValue: source.ruleBookInfo?.author ?? "")
        _iIntro = State(initialValue: source.ruleBookInfo?.intro ?? "")
        _iCoverUrl = State(initialValue: source.ruleBookInfo?.coverUrl ?? "")
        _iTocUrl = State(initialValue: source.ruleBookInfo?.tocUrl ?? "")
        _iKind = State(initialValue: source.ruleBookInfo?.kind ?? "")
        _iLastChapter = State(initialValue: source.ruleBookInfo?.lastChapter ?? "")

        _tChapterList = State(initialValue: source.ruleToc?.chapterList ?? "")
        _tChapterName = State(initialValue: source.ruleToc?.chapterName ?? "")
        _tChapterUrl = State(initialValue: source.ruleToc?.chapterUrl ?? "")
        _tIsVolume = State(initialValue: source.ruleToc?.isVolume ?? "")
        _tNextTocUrl = State(initialValue: source.ruleToc?.nextTocUrl ?? "")
        _tFormatJs = State(initialValue: source.ruleToc?.formatJs ?? "")

        _cContent = State(initialValue: source.ruleContent?.content ?? "")
        _cTitle = State(initialValue: source.ruleContent?.title ?? "")
        _cNextContentUrl = State(initialValue: source.ruleContent?.nextContentUrl ?? "")
        _cReplaceRegex = State(initialValue: source.ruleContent?.replaceRegex ?? "")
        _cSourceRegex = State(initialValue: source.ruleContent?.sourceRegex ?? "")
        _cWebJs = State(initialValue: source.ruleContent?.webJs ?? "")
    }

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 0) {
                Picker("编辑模式", selection: Binding(
                    get: { activeTab },
                    set: { next in switchTab(to: next) }
                )) {
                    ForEach(EditorTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, PRSpacing.md)
                .padding(.vertical, PRSpacing.xs)
                .background(ReadingTheme.surface)

                if activeTab == .form {
                    formEditorBody
                } else {
                    rawJSONEditorBody
                }
            }
            .background(ReadingTheme.canvas.ignoresSafeArea())
            .navigationTitle(isNew ? "新建书源" : "编辑解析规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItemGroup(placement: .confirmationAction) {
                    Button {
                        if let draft = resolveCurrentDraftForAction() {
                            liveDebugDraft = draft
                        }
                    } label: {
                        Label("测试", systemImage: "ladybug")
                            .labelStyle(.titleOnly)
                    }

                    Button(isSaving ? "保存中…" : "保存") {
                        saveDraft()
                    }
                    .font(.body.weight(.semibold))
                    .disabled(isSaving || !canAttemptSave)
                }
            }
            .sheet(item: $liveDebugDraft) { draft in
                PureReadSourceDebugSheet(source: draft, isDraft: true)
                    .environmentObject(container)
            }
            .sheet(item: $loginDraft) { draft in
                PureReadSourceLoginSheet(source: draft) { cookieHeader in
                    let merged = PureReadSourceHeaderSanitizer.mergingHeaders(
                        remoteRaw: header,
                        localRaw: PureReadSourceHeaderSanitizer.encodeHeaders(["Cookie": cookieHeader])
                    )
                    header = merged ?? ""
                    if activeTab == .rawJSON {
                        syncRawJSONFromForm()
                    }
                    Toast.show("已将登录 Cookie 写入当前草稿")
                }
            }
        }
    }

    private var canAttemptSave: Bool {
        if activeTab == .rawJSON {
            return !rawJSONText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var formEditorBody: some View {
        Form {
            Section {
                HStack(spacing: PRSpacing.sm) {
                    Button {
                        if let draft = resolveCurrentDraftForAction() {
                            liveDebugDraft = draft
                        }
                    } label: {
                        Label("草稿 4 步联调", systemImage: "ladybug")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .readingSecondaryButtonStyle()

                    Button {
                        if let draft = resolveCurrentDraftForAction() {
                            loginDraft = draft
                        }
                    } label: {
                        Label("登录取 Cookie", systemImage: "person.badge.key")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .readingSecondaryButtonStyle()
                }
            } footer: {
                Text("支持在未保存草稿状态下直接运行 4 步端到端测试，验证通过后再保存。")
            }

            Section("基本信息") {
                TextField("书源名称", text: $name)
                TextField("书源唯一地址（bookSourceUrl）", text: $url)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("本地自定义分组（同步不覆盖，可选）", text: $customGroupOverride)
                TextField("原始分组（bookSourceGroup）", text: $group)
                TextField("书源备注（bookSourceComment）", text: $bookSourceComment)
                Stepper("排序权重：\(weight)", value: $weight, in: -100...9999)
                Toggle("启用该书源", isOn: $enabled).tint(ReadingTheme.toggleTint)
                Toggle("启用发现页", isOn: $enabledExplore).tint(ReadingTheme.toggleTint)
            }

            Section("网络与登录") {
                ruleField("搜索地址模板 (searchUrl)", text: $searchUrl)
                ruleField("发现地址 (exploreUrl)", text: $exploreUrl)
                ruleField("书籍链接匹配 (bookUrlPattern)", text: $bookUrlPattern)
                ruleField("登录/验证地址 (loginUrl)", text: $loginUrl)
                ruleField("登录校验脚本 (loginCheckJs)", text: $loginCheckJs)
                ruleField("并发限流 (concurrentRate)", text: $concurrentRate)
                ruleField("公共 JS 库 (jsLib)", text: $jsLib)
                ruleField("请求头 JSON (header)", text: $header)
            }

            Section("搜索规则（ruleSearch）") {
                ruleField("书籍列表 (bookList)", text: $sBookList)
                ruleField("书名 (name)", text: $sName)
                ruleField("作者 (author)", text: $sAuthor)
                ruleField("详情链接 (bookUrl)", text: $sBookUrl)
                ruleField("封面 (coverUrl)", text: $sCoverUrl)
                ruleField("简介 (intro)", text: $sIntro)
                ruleField("最新章节 (lastChapter)", text: $sLastChapter)
                ruleField("分类 (kind)", text: $sKind)
                ruleField("字数 (wordCount)", text: $sWordCount)
                ruleField("校验关键词 (checkKeyWord)", text: $sCheckKeyWord)
            }

            Section("发现规则（ruleExplore，留空复用搜索规则）") {
                DisclosureGroup("展开独立发现列表规则", isExpanded: $showExploreRuleFields) {
                    ruleField("书籍列表 (bookList)", text: $eBookList)
                    ruleField("书名 (name)", text: $eName)
                    ruleField("作者 (author)", text: $eAuthor)
                    ruleField("详情链接 (bookUrl)", text: $eBookUrl)
                    ruleField("封面 (coverUrl)", text: $eCoverUrl)
                    ruleField("简介 (intro)", text: $eIntro)
                    ruleField("最新章节 (lastChapter)", text: $eLastChapter)
                    ruleField("分类 (kind)", text: $eKind)
                    ruleField("字数 (wordCount)", text: $eWordCount)
                }
            }

            Section("详情规则（ruleBookInfo）") {
                ruleField("预处理 (init)", text: $iInit)
                ruleField("书名 (name)", text: $iName)
                ruleField("作者 (author)", text: $iAuthor)
                ruleField("简介 (intro)", text: $iIntro)
                ruleField("封面 (coverUrl)", text: $iCoverUrl)
                ruleField("目录链接 (tocUrl)", text: $iTocUrl)
                ruleField("分类 (kind)", text: $iKind)
                ruleField("最新章节 (lastChapter)", text: $iLastChapter)
            }

            Section("目录规则（ruleToc）") {
                ruleField("章节列表 (chapterList)", text: $tChapterList)
                ruleField("章节名 (chapterName)", text: $tChapterName)
                ruleField("章节链接 (chapterUrl)", text: $tChapterUrl)
                ruleField("卷标题判断 (isVolume)", text: $tIsVolume)
                ruleField("下一页目录 (nextTocUrl)", text: $tNextTocUrl)
                ruleField("目录格式化脚本 (formatJs)", text: $tFormatJs)
            }

            Section("正文规则（ruleContent）") {
                ruleField("正文内容 (content)", text: $cContent)
                ruleField("章节标题 (title)", text: $cTitle)
                ruleField("正文下一页 (nextContentUrl)", text: $cNextContentUrl)
                ruleField("正文替换正则 (replaceRegex)", text: $cReplaceRegex)
                ruleField("资源嗅探正则 (sourceRegex)", text: $cSourceRegex)
                ruleField("WebView 注入脚本 (webJs)", text: $cWebJs)
            }

            if !workingExtraFields.isEmpty {
                Section("保留的扩展字段（\(workingExtraFields.count)）") {
                    Text("已自动保留 \(workingExtraFields.keys.sorted().joined(separator: "、"))，编辑与导出均不会丢失；可切到「原始 JSON」直接修改。")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }
        }
        .readingDismissKeyboardOnScroll()
    }

    private var rawJSONEditorBody: some View {
        VStack(spacing: 0) {
            HStack(spacing: PRSpacing.sm) {
                Button {
                    formatRawJSON()
                } label: {
                    Label("格式化", systemImage: "text.alignleft")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    UIPasteboard.general.string = rawJSONText
                    Toast.show("已复制书源 JSON")
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                if rawJSONError == nil {
                    Label("JSON 有效", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(ReadingTheme.statusHealthy)
                }
            }
            .padding(.horizontal, PRSpacing.md)
            .padding(.vertical, PRSpacing.xs)
            .background(ReadingTheme.surface)

            if let rawJSONError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(ReadingTheme.statusDanger)
                    Text(rawJSONError)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.statusDanger)
                        .lineLimit(3)
                    Spacer()
                }
                .padding(.horizontal, PRSpacing.md)
                .padding(.vertical, PRSpacing.xs)
                .background(ReadingTheme.statusDanger.opacity(0.08))
            }

            TextEditor(text: $rawJSONText)
                .font(.system(.caption, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, PRSpacing.sm)
                .onChange(of: rawJSONText) { _ in
                    validateRawJSONLive()
                }
        }
    }

    private func ruleField(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(ReadingTheme.secondaryInk)
            TextField(label, text: text)
                .font(.system(.caption, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    private func switchTab(to next: EditorTab) {
        guard next != activeTab else { return }
        if next == .rawJSON {
            syncRawJSONFromForm()
            activeTab = .rawJSON
        } else {
            do {
                let parsed = try decodeRawJSONSource()
                applySourceToForm(parsed)
                rawJSONError = nil
                activeTab = .form
            } catch {
                rawJSONError = "无法切回表单：\(error.localizedDescription)"
            }
        }
    }

    private func syncRawJSONFromForm() {
        let draft = buildSourceFromForm()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(draft),
           let str = String(data: data, encoding: .utf8) {
            rawJSONText = str
            rawJSONError = nil
        }
    }

    private func validateRawJSONLive() {
        do {
            _ = try decodeRawJSONSource()
            rawJSONError = nil
        } catch {
            rawJSONError = error.localizedDescription
        }
    }

    private func formatRawJSON() {
        do {
            let parsed = try decodeRawJSONSource()
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(parsed),
               let str = String(data: data, encoding: .utf8) {
                rawJSONText = str
                rawJSONError = nil
                Toast.show("已格式化 JSON")
            }
        } catch {
            rawJSONError = "格式化失败：\(error.localizedDescription)"
        }
    }

    private func decodeRawJSONSource() throws -> PureReadBookSource {
        let trimmed = rawJSONText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8), !data.isEmpty else {
            throw PureReadRuleError.invalidJSON("JSON 内容不能为空")
        }
        let decoded = try JSONDecoder().decode(PureReadBookSource.self, from: data)
        if decoded.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw PureReadRuleError.invalidJSON("缺少有效的 bookSourceUrl 字段")
        }
        return decoded
    }

    private func resolveCurrentDraftForAction() -> PureReadBookSource? {
        if activeTab == .rawJSON {
            do {
                let parsed = try decodeRawJSONSource()
                applySourceToForm(parsed)
                rawJSONError = nil
                return parsed
            } catch {
                rawJSONError = "草稿 JSON 有误：\(error.localizedDescription)"
                Toast.show("请先修正 JSON 语法错误", kind: .warning)
                return nil
            }
        }
        return buildSourceFromForm()
    }

    private func saveDraft() {
        guard let finalSource = resolveCurrentDraftForAction() else { return }
        let trimmedURL = finalSource.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = finalSource.bookSourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty, !trimmedName.isEmpty else {
            Toast.show("请填写书源名称和唯一地址", kind: .warning)
            return
        }

        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await container.sourceManager.saveEditedSource(
                    finalSource,
                    previousSourceURL: isNew ? nil : originalSource.bookSourceUrl,
                    isNew: isNew,
                    customGroupOverride: customGroupOverride,
                    updateCustomGroupOverride: true
                )
                onSaved?(finalSource)
                Toast.show("书源「\(finalSource.bookSourceName)」已保存")
                dismiss()
            } catch {
                Toast.show("保存失败：\(error.localizedDescription)", kind: .warning)
            }
        }
    }

    private func nonEmpty(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private func applySourceToForm(_ src: PureReadBookSource) {
        baseSourceSnapshot = src
        workingExtraFields = src.extraFields
        name = src.bookSourceName
        url = src.bookSourceUrl
        group = src.bookSourceGroup ?? ""
        weight = src.weight
        enabled = src.enabled
        enabledExplore = src.enabledExplore
        bookSourceComment = src.bookSourceComment ?? ""
        header = src.header ?? ""
        concurrentRate = src.concurrentRate ?? ""
        jsLib = src.jsLib ?? ""
        loginUrl = src.loginUrl ?? ""
        loginCheckJs = src.loginCheckJs ?? ""
        searchUrl = src.searchUrl ?? ""
        exploreUrl = src.exploreUrl ?? ""
        bookUrlPattern = src.bookUrlPattern ?? ""

        sBookList = src.ruleSearch?.bookList ?? ""
        sName = src.ruleSearch?.name ?? ""
        sAuthor = src.ruleSearch?.author ?? ""
        sBookUrl = src.ruleSearch?.bookUrl ?? ""
        sCoverUrl = src.ruleSearch?.coverUrl ?? ""
        sIntro = src.ruleSearch?.intro ?? ""
        sLastChapter = src.ruleSearch?.lastChapter ?? ""
        sKind = src.ruleSearch?.kind ?? ""
        sWordCount = src.ruleSearch?.wordCount ?? ""
        sCheckKeyWord = src.ruleSearch?.checkKeyWord ?? ""

        eBookList = src.ruleExplore?.bookList ?? ""
        eName = src.ruleExplore?.name ?? ""
        eAuthor = src.ruleExplore?.author ?? ""
        eBookUrl = src.ruleExplore?.bookUrl ?? ""
        eCoverUrl = src.ruleExplore?.coverUrl ?? ""
        eIntro = src.ruleExplore?.intro ?? ""
        eLastChapter = src.ruleExplore?.lastChapter ?? ""
        eKind = src.ruleExplore?.kind ?? ""
        eWordCount = src.ruleExplore?.wordCount ?? ""
        if src.ruleExplore != nil {
            showExploreRuleFields = true
        }

        iInit = src.ruleBookInfo?.initializeRule ?? ""
        iName = src.ruleBookInfo?.name ?? ""
        iAuthor = src.ruleBookInfo?.author ?? ""
        iIntro = src.ruleBookInfo?.intro ?? ""
        iCoverUrl = src.ruleBookInfo?.coverUrl ?? ""
        iTocUrl = src.ruleBookInfo?.tocUrl ?? ""
        iKind = src.ruleBookInfo?.kind ?? ""
        iLastChapter = src.ruleBookInfo?.lastChapter ?? ""

        tChapterList = src.ruleToc?.chapterList ?? ""
        tChapterName = src.ruleToc?.chapterName ?? ""
        tChapterUrl = src.ruleToc?.chapterUrl ?? ""
        tIsVolume = src.ruleToc?.isVolume ?? ""
        tNextTocUrl = src.ruleToc?.nextTocUrl ?? ""
        tFormatJs = src.ruleToc?.formatJs ?? ""

        cContent = src.ruleContent?.content ?? ""
        cTitle = src.ruleContent?.title ?? ""
        cNextContentUrl = src.ruleContent?.nextContentUrl ?? ""
        cReplaceRegex = src.ruleContent?.replaceRegex ?? ""
        cSourceRegex = src.ruleContent?.sourceRegex ?? ""
        cWebJs = src.ruleContent?.webJs ?? ""
    }

    private func buildSourceFromForm() -> PureReadBookSource {
        var copy = baseSourceSnapshot
        copy.bookSourceName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.bookSourceUrl = url.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.bookSourceGroup = nonEmpty(group)
        copy.bookSourceComment = nonEmpty(bookSourceComment)
        copy.weight = weight
        copy.enabled = enabled
        copy.enabledExplore = enabledExplore
        copy.header = nonEmpty(header)
        copy.concurrentRate = nonEmpty(concurrentRate)
        copy.jsLib = nonEmpty(jsLib)
        copy.loginUrl = nonEmpty(loginUrl)
        copy.loginCheckJs = nonEmpty(loginCheckJs)
        copy.searchUrl = nonEmpty(searchUrl)
        copy.exploreUrl = nonEmpty(exploreUrl)
        copy.bookUrlPattern = nonEmpty(bookUrlPattern)
        copy.extraFields = workingExtraFields

        var rs = copy.ruleSearch ?? PureReadSearchRule()
        rs.bookList = nonEmpty(sBookList)
        rs.name = nonEmpty(sName)
        rs.author = nonEmpty(sAuthor)
        rs.bookUrl = nonEmpty(sBookUrl)
        rs.coverUrl = nonEmpty(sCoverUrl)
        rs.intro = nonEmpty(sIntro)
        rs.lastChapter = nonEmpty(sLastChapter)
        rs.kind = nonEmpty(sKind)
        rs.wordCount = nonEmpty(sWordCount)
        rs.checkKeyWord = nonEmpty(sCheckKeyWord)
        copy.ruleSearch = rs

        let hasAnyExploreRuleField = [
            eBookList, eName, eAuthor, eBookUrl, eCoverUrl, eIntro, eLastChapter, eKind, eWordCount
        ].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if hasAnyExploreRuleField || copy.ruleExplore != nil {
            var re = copy.ruleExplore ?? PureReadSearchRule()
            re.bookList = nonEmpty(eBookList)
            re.name = nonEmpty(eName)
            re.author = nonEmpty(eAuthor)
            re.bookUrl = nonEmpty(eBookUrl)
            re.coverUrl = nonEmpty(eCoverUrl)
            re.intro = nonEmpty(eIntro)
            re.lastChapter = nonEmpty(eLastChapter)
            re.kind = nonEmpty(eKind)
            re.wordCount = nonEmpty(eWordCount)
            copy.ruleExplore = hasAnyExploreRuleField ? re : nil
        }

        var ri = copy.ruleBookInfo ?? PureReadBookInfoRule()
        ri.initializeRule = nonEmpty(iInit)
        ri.name = nonEmpty(iName)
        ri.author = nonEmpty(iAuthor)
        ri.intro = nonEmpty(iIntro)
        ri.coverUrl = nonEmpty(iCoverUrl)
        ri.tocUrl = nonEmpty(iTocUrl)
        ri.kind = nonEmpty(iKind)
        ri.lastChapter = nonEmpty(iLastChapter)
        copy.ruleBookInfo = ri

        var rt = copy.ruleToc ?? PureReadTocRule()
        rt.chapterList = nonEmpty(tChapterList)
        rt.chapterName = nonEmpty(tChapterName)
        rt.chapterUrl = nonEmpty(tChapterUrl)
        rt.isVolume = nonEmpty(tIsVolume)
        rt.nextTocUrl = nonEmpty(tNextTocUrl)
        rt.formatJs = nonEmpty(tFormatJs)
        copy.ruleToc = rt

        var rc = copy.ruleContent ?? PureReadContentRule()
        rc.content = nonEmpty(cContent)
        rc.title = nonEmpty(cTitle)
        rc.nextContentUrl = nonEmpty(cNextContentUrl)
        rc.replaceRegex = nonEmpty(cReplaceRegex)
        rc.sourceRegex = nonEmpty(cSourceRegex)
        rc.webJs = nonEmpty(cWebJs)
        copy.ruleContent = rc

        return copy
    }
}

// MARK: - 4 步端到端书源联调器（支持草稿直测 + 直通表达式调试台）

struct PureReadSourceDebugSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let source: PureReadBookSource
    var isDraft: Bool = false

    @State private var keyword: String
    @State private var isRunning = false
    @State private var logs: [String] = []
    @State private var capturedSampleText: String = ""
    @State private var showExpressionDebugger = false

    init(source: PureReadBookSource, isDraft: Bool = false) {
        self.source = source
        self.isDraft = isDraft
        let defaultKeyword = source.ruleSearch?.checkKeyWord?.trimmingCharacters(in: .whitespacesAndNewlines)
        _keyword = State(initialValue: (defaultKeyword?.isEmpty == false) ? defaultKeyword! : "青山行记")
    }

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section {
                    TextField("搜索测试关键词", text: $keyword)
                    Button {
                        Task { await runPipeline() }
                    } label: {
                        HStack {
                            Text(isRunning ? "正在联调…" : "开始 4 步端到端测试")
                            Spacer()
                            if isRunning { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isRunning || keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if !capturedSampleText.isEmpty {
                        Button {
                            showExpressionDebugger = true
                        } label: {
                            Label("将提取样本送入表达式调试台", systemImage: "wrench.and.screwdriver")
                        }
                    }
                } header: {
                    Text(isDraft ? "当前草稿联调参数（未保存）" : "端到端联调参数").textCase(nil)
                }

                Section("执行日志（\(logs.count)）") {
                    if logs.isEmpty {
                        Text("将依次测试：1. 搜索列表 → 2. 书籍详情 → 3. 章节目录 → 4. 首章正文提取。")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    } else {
                        ForEach(Array(logs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("书源调试 · \(source.bookSourceName.isEmpty ? "草稿" : source.bookSourceName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showExpressionDebugger) {
                PureReadExpressionDebuggerSheet(
                    initialSample: capturedSampleText,
                    initialRule: source.ruleContent?.content ?? "class.book@tag.a@text",
                    baseURL: source.bookSourceUrl
                )
                .environmentObject(container)
            }
        }
    }

    private func runPipeline() async {
        isRunning = true
        logs = []
        capturedSampleText = ""
        defer { isRunning = false }
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let t0 = Date()
            logs.append("[1/4] 搜索「\(q)」…")
            let hits = try await container.sourceService.search(keyword: q, source: source)
            logs.append("✓ 搜索命中 \(hits.count) 条（\(Int(Date().timeIntervalSince(t0) * 1000))ms）")
            guard let first = hits.first else {
                logs.append("× 未命中任何书籍，流程终止。")
                return
            }
            logs.append("  首条：《\(first.title)》- \(first.author)\n  URL: \(first.bookUrl)")

            let t1 = Date()
            logs.append("[2/4] 拉取书籍详情…")
            let detail = try await container.sourceService.fetchBookDetail(book: first.toBook(), source: source)
            logs.append("✓ 详情解析完成（\(Int(Date().timeIntervalSince(t1) * 1000))ms），tocUrl: \(detail.tocUrl)")

            let t2 = Date()
            logs.append("[3/4] 拉取章节目录…")
            let chapters = try await container.sourceService.fetchChapters(book: detail, source: source)
            logs.append("✓ 目录解析完成（\(Int(Date().timeIntervalSince(t2) * 1000))ms），共 \(chapters.count) 章")
            guard let ch = chapters.first(where: { !$0.isVolume }) ?? chapters.first else {
                logs.append("× 目录为空，流程终止。")
                return
            }
            logs.append("  首章：\(ch.title)")

            let t3 = Date()
            logs.append("[4/4] 提取首章正文…")
            let body = try await container.sourceService.fetchChapterContent(chapter: ch, book: detail, source: source)
            capturedSampleText = String(body.prefix(4_000))
            logs.append("✓ 正文提取完成（\(Int(Date().timeIntervalSince(t3) * 1000))ms），共 \(body.count) 字")
            logs.append("  节选：\(String(body.prefix(160)))…")
        } catch {
            logs.append("× 失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - 表达式规则调试台

struct PureReadExpressionDebuggerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    @State private var sampleInput: String
    @State private var ruleExpr: String
    @State private var baseURL: String
    @State private var output: String = ""

    init(
        initialSample: String = "<div class=\"book\"><a>纯阅示例</a></div>",
        initialRule: String = "class.book@tag.a@text",
        baseURL: String = "https://example.com"
    ) {
        _sampleInput = State(initialValue: initialSample)
        _ruleExpr = State(initialValue: initialRule)
        _baseURL = State(initialValue: baseURL)
    }

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section("输入片段（HTML / JSON / 文本）") {
                    TextEditor(text: $sampleInput)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 120)
                }
                Section("规则表达式") {
                    TextField("例如：class.book@tag.a@text", text: $ruleExpr)
                        .font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("运行规则") {
                        Task {
                            do {
                                let res = try await container.ruleEngine.evaluateString(
                                    rule: ruleExpr,
                                    input: sampleInput,
                                    context: PureReadJSContext(baseUrl: baseURL)
                                )
                                output = res.isEmpty ? "（空结果）" : res
                            } catch {
                                output = "解析失败：\(error.localizedDescription)"
                            }
                        }
                    }
                }
                Section("输出结果") {
                    Text(output.isEmpty ? "点击「运行规则」查看解析结果" : output)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(output.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                }
            }
            .navigationTitle("表达式规则调试台")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 书源登录弹窗（支持 Legado `loginUi` 动态表单 + `loginUrl` 网页/Cookie 捕获）

struct PureReadSourceLoginSheet: View {
    private enum LoginTab: String, CaseIterable, Identifiable {
        case form = "表单 / Token"
        case web = "网页 / Cookie"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    let source: PureReadBookSource
    let onCaptureCookies: (String) -> Void

    @State private var activeTab: LoginTab = .web
    @State private var loginFields: [PureReadSourceLoginField] = []
    @State private var formValues: [String: String] = [:]
    @State private var isLoadingFields = false
    @State private var isRunningAction = false
    @State private var statusMessage: String? = nil
    @State private var webViewRef: WKWebView? = nil
    @State private var overrideWebURL: URL? = nil

    private var targetURL: URL {
        if let overrideWebURL { return overrideWebURL }
        if let webURL = PureReadSourceAuthStore.webLoginURL(for: source) {
            return webURL
        }
        let cleanBase = source.bookSourceUrl.split(separator: "#", maxSplits: 1).first.map(String.init) ?? source.bookSourceUrl
        return URL(string: cleanBase) ?? URL(string: "https://example.com")!
    }

    private var hasFormFields: Bool {
        !loginFields.isEmpty
    }

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 0) {
                if hasFormFields {
                    Picker("登录方式", selection: $activeTab) {
                        ForEach(LoginTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }

                if activeTab == .form && hasFormFields {
                    loginFormBody
                } else {
                    PureReadLoginWebView(url: targetURL, webViewRef: $webViewRef)
                }
            }
            .navigationTitle("登录 / 验证 · \(source.bookSourceName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if activeTab == .form && hasFormFields {
                        Button("保存表单") {
                            PureReadSourceAuthStore.shared.putLoginInfo(formValues, for: source.bookSourceUrl)
                            Toast.show("已保存书源登录信息")
                            dismiss()
                        }
                    } else {
                        Button("保存 Cookie") {
                            captureWebViewCookies()
                        }
                    }
                }
            }
            .task {
                await loadLoginFormIfNeeded()
            }
        }
    }

    private var loginFormBody: some View {
        Form {
            let inputFields = loginFields.filter { $0.type == .text || $0.type == .password }
            if !inputFields.isEmpty {
                Section("账号 / Token 凭证") {
                    ForEach(inputFields) { field in
                        let binding = Binding<String>(
                            get: { formValues[field.name] ?? "" },
                            set: { formValues[field.name] = $0 }
                        )
                        if field.type == .password {
                            SecureField(field.name, text: binding)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                        } else {
                            TextField(field.name, text: binding)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                        }
                    }
                }
            }

            let actionButtons = loginFields.filter { $0.type == .button }
            if !actionButtons.isEmpty {
                Section("书源登录操作") {
                    ForEach(actionButtons) { btn in
                        Button {
                            runFormAction(btn.action, label: btn.name)
                        } label: {
                            HStack {
                                Text(btn.name)
                                Spacer()
                                if isRunningAction {
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .disabled(isRunningAction)
                    }
                }
            }

            if let statusMessage, !statusMessage.isEmpty {
                Section("执行反馈") {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }

            if PureReadSourceAuthStore.shared.hasSavedAuth(for: source.bookSourceUrl) {
                Section {
                    Button(role: .destructive) {
                        PureReadSourceAuthStore.shared.clearAuth(for: source.bookSourceUrl)
                        formValues = [:]
                        statusMessage = "已清除此书源的登录凭证与动态请求头"
                        Toast.show("已清除书源登录态")
                    } label: {
                        Label("清除已保存登录态", systemImage: "trash")
                    }
                }
            }
        }
    }

    private func loadLoginFormIfNeeded() async {
        guard !isLoadingFields else { return }
        isLoadingFields = true
        defer { isLoadingFields = false }

        let saved = PureReadSourceAuthStore.shared.loginInfoMap(for: source.bookSourceUrl)
        formValues = saved

        let parsed = await PureReadSourceAuthStore.parseLoginUI(
            for: source,
            ruleEngine: PureReadRuleEngine()
        )
        loginFields = parsed
        if !parsed.isEmpty {
            activeTab = .form
        }
    }

    private func runFormAction(_ action: String?, label: String) {
        isRunningAction = true
        statusMessage = nil
        Task {
            do {
                let result = try await PureReadSourceAuthStore.executeLoginAction(
                    action: action,
                    source: source,
                    formValues: formValues,
                    ruleEngine: PureReadRuleEngine()
                )
                if let url = URL(string: result),
                   let scheme = url.scheme?.lowercased(),
                   scheme == "http" || scheme == "https" {
                    overrideWebURL = url
                    activeTab = .web
                    statusMessage = "已切换到网页完成「\(label)」"
                } else {
                    statusMessage = result
                    Toast.show("已执行「\(label)」")
                }
            } catch {
                statusMessage = "执行失败：\(error.localizedDescription)"
            }
            isRunningAction = false
        }
    }

    private func captureWebViewCookies() {
        webViewRef?.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
            let currentURL = webViewRef?.url ?? targetURL
            let cleanBaseStr = source.bookSourceUrl.split(separator: "#", maxSplits: 1).first.map(String.init) ?? source.bookSourceUrl
            let sourceBaseURL = URL(string: cleanBaseStr)
            let sourceHost = sourceBaseURL?.host?.lowercased() ?? ""
            let currentHost = currentURL.host?.lowercased() ?? ""

            func hostMatches(_ host: String, cookieDomain: String) -> Bool {
                guard !host.isEmpty && !cookieDomain.isEmpty else { return false }
                return host == cookieDomain || host.hasSuffix(".\(cookieDomain)") || cookieDomain.hasSuffix(".\(host)")
            }

            // 按域名分组写入当前书源隔离的 CookieJar，不污染全局 HTTPCookieStorage.shared，同时兼顾跨域 SSO 登录（如小米账号跳转多看）
            var byDomain: [String: [HTTPCookie]] = [:]
            var sourceMatched: [HTTPCookie] = []
            var currentMatched: [HTTPCookie] = []
            for cookie in cookies {
                let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                if !domain.isEmpty {
                    byDomain[domain, default: []].append(cookie)
                }
                if hostMatches(sourceHost, cookieDomain: domain) {
                    sourceMatched.append(cookie)
                }
                if hostMatches(currentHost, cookieDomain: domain) {
                    currentMatched.append(cookie)
                }
            }

            let primaryList: [HTTPCookie]
            if !sourceMatched.isEmpty {
                primaryList = sourceMatched
            } else if !currentMatched.isEmpty {
                primaryList = currentMatched
            } else {
                primaryList = cookies
            }
            let primaryHeader = primaryList.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")

            Task {
                if let jar = PureReadNetworkRegistry.shared.cookieJar {
                    for (domain, domainCookies) in byDomain {
                        let domainHeader = domainCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                        if !domainHeader.isEmpty, let domainURL = URL(string: "https://\(domain)") {
                            await jar.setManualCookieHeader(domainHeader, for: domainURL, scopeID: source.bookSourceUrl)
                        }
                    }
                    if !primaryHeader.isEmpty {
                        await jar.setManualCookieHeader(primaryHeader, for: currentURL, scopeID: source.bookSourceUrl)
                        if let sourceBaseURL {
                            await jar.setManualCookieHeader(primaryHeader, for: sourceBaseURL, scopeID: source.bookSourceUrl)
                        }
                    }
                }
                if !primaryHeader.isEmpty,
                   let headerJSONData = try? JSONSerialization.data(withJSONObject: ["Cookie": primaryHeader]),
                   let headerJSON = String(data: headerJSONData, encoding: .utf8) {
                    PureReadSourceAuthStore.shared.putLoginHeader(headerJSON, for: source.bookSourceUrl)
                }
                await MainActor.run {
                    onCaptureCookies(primaryHeader)
                    dismiss()
                }
            }
        }
    }
}

struct PureReadLoginWebView: UIViewRepresentable {
    let url: URL
    @Binding var webViewRef: WKWebView?

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        wv.load(URLRequest(url: url))
        DispatchQueue.main.async { webViewRef = wv }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if uiView.url == nil {
            uiView.load(URLRequest(url: url))
        }
    }
}
