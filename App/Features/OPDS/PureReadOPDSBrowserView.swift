import SwiftUI

/// OPDS 在线书库浏览与一键下载导入视图（支持编辑书库与本地密码更新/清除、HTTPS 自动补全、站内搜索、分页加载、下拉刷新与已导入状态徽标）。
struct PureReadOPDSBrowserView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @StateObject private var store = OPDSCatalogStore()
    @State private var showEditorSheet = false
    @State private var editingCatalog: OPDSCatalogBookmark? = nil
    @State private var draftName = ""
    @State private var draftURL = ""
    @State private var draftUser = ""
    @State private var draftPass = ""
    @State private var clearSavedPassword = false

    var body: some View {
        List {
            Section("我的 OPDS 书库（\(store.catalogs.count)）") {
                if store.catalogs.isEmpty {
                    Text("可添加 Calibre-Web、Komga、Standard Ebooks 等任意 OPDS 1.2 / 2.0 书库地址。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.catalogs) { catalog in
                        NavigationLink {
                            PureReadOPDSFeedView(
                                title: catalog.name,
                                urlString: catalog.url,
                                trustedOriginURL: URL(string: catalog.url),
                                username: catalog.username,
                                password: store.password(for: catalog.id)
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(catalog.name).font(.headline)
                                    if catalog.hasPassword {
                                        Image(systemName: "lock.fill")
                                            .font(.caption2)
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                    }
                                }
                                Text(catalog.url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                store.removeCatalog(catalog)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            Button {
                                editingCatalog = catalog
                                draftName = catalog.name
                                draftURL = catalog.url
                                draftUser = catalog.username ?? ""
                                draftPass = ""
                                clearSavedPassword = false
                                showEditorSheet = true
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            .tint(.blue)
                        }
                    }
                }
            }

            Section("公开书库预设") {
                ForEach(OPDSCatalogBookmark.recommendedPresets) { preset in
                    Button {
                        _ = store.addCatalog(name: preset.name, url: preset.url)
                        Toast.show("已添加 \(preset.name)")
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.name).font(.subheadline.weight(.medium))
                            Text(preset.subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("OPDS 在线书库")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    editingCatalog = nil
                    draftName = ""
                    draftURL = ""
                    draftUser = ""
                    draftPass = ""
                    clearSavedPassword = false
                    showEditorSheet = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showEditorSheet) {
            ReadingNavigationStack {
                Form {
                    Section(editingCatalog == nil ? "添加 OPDS 目录" : "编辑 OPDS 目录") {
                        TextField("名称（如：Calibre 家庭书库）", text: $draftName)
                        TextField("OPDS 地址（仅填域名默认 https://）", text: $draftURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("用户名（可选）", text: $draftUser)
                            .textInputAutocapitalization(.never)
                        SecureField(editingCatalog?.hasPassword == true ? "已保存本地密码（留空保持不变）" : "密码（可选，保存在本机配置）", text: $draftPass)
                        if editingCatalog?.hasPassword == true {
                            Toggle("清除已保存密码", isOn: $clearSavedPassword)
                                .tint(ReadingTheme.toggleTint)
                        }
                    }
                }
                .navigationTitle(editingCatalog == nil ? "添加 OPDS 书库" : "编辑 OPDS 书库")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showEditorSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            let cleanURL = OPDSCatalogStore.normalizedURL(draftURL)
                            if var existing = editingCatalog {
                                existing.name = draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? cleanURL : draftName.trimmingCharacters(in: .whitespacesAndNewlines)
                                existing.url = cleanURL
                                let trimmedUser = draftUser.trimmingCharacters(in: .whitespacesAndNewlines)
                                existing.username = trimmedUser.isEmpty ? nil : trimmedUser
                                store.updateCatalog(
                                    existing,
                                    newPassword: draftPass.isEmpty ? nil : draftPass,
                                    clearPassword: clearSavedPassword
                                )
                                Toast.show("OPDS 书库已更新")
                            } else {
                                _ = store.addCatalog(
                                    name: draftName.isEmpty ? cleanURL : draftName,
                                    url: cleanURL,
                                    username: draftUser,
                                    password: draftPass
                                )
                                Toast.show("OPDS 书库已添加")
                            }
                            showEditorSheet = false
                        }
                        .disabled(draftURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }
}

private struct PureReadOPDSFeedView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    let title: String
    let urlString: String
    let trustedOriginURL: URL?
    let username: String?
    let password: String?

    @State private var entries: [OPDSEntry] = []
    @State private var nextPageURL: String? = nil
    @State private var searchTemplateURL: String? = nil
    @State private var searchQuery = ""
    @State private var isShowingRemoteSearch = false
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var errorMessage: String? = nil
    @State private var downloadingID: String? = nil

    private let client = OPDSClient()

    private var displayedEntries: [OPDSEntry] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard searchTemplateURL == nil, !q.isEmpty else { return entries }
        return entries.filter { entry in
            entry.title.localizedCaseInsensitiveContains(q)
                || entry.authorDisplay.localizedCaseInsensitiveContains(q)
                || (entry.summary?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        Group {
            if isLoading && entries.isEmpty {
                ProgressView("正在加载 OPDS 目录…")
            } else if let errorMessage, entries.isEmpty {
                VStack(spacing: 12) {
                    Text(errorMessage).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                    Button("重试") { Task { await load(urlOverride: nil, append: false) } }.readingProminentButtonStyle()
                }
                .padding()
            } else {
                List {
                    if displayedEntries.isEmpty && !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("未找到与「\(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines))」匹配的条目")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(displayedEntries) { entry in
                        if entry.isNavigationItem, let nav = entry.navigationLink {
                            NavigationLink {
                                PureReadOPDSFeedView(
                                    title: entry.title,
                                    urlString: nav.href,
                                    trustedOriginURL: trustedOriginURL,
                                    username: username,
                                    password: password
                                )
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.title).font(.headline)
                                    if let summary = entry.summary, !summary.isEmpty {
                                        Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                            }
                        } else {
                            let imported = container.books.contains { $0.name.localizedCaseInsensitiveCompare(entry.title) == .orderedSame }
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(entry.title).font(.headline)
                                        if imported {
                                            Text("已导入")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(ReadingTheme.onAccent)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(ReadingTheme.accentFill, in: Capsule())
                                        }
                                    }
                                    if !entry.authorDisplay.isEmpty {
                                        Text(entry.authorDisplay).font(.caption).foregroundStyle(.secondary)
                                    }
                                    if let summary = entry.summary, !summary.isEmpty {
                                        Text(summary).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                                Spacer()
                                if let link = entry.preferredAcquisitionLink {
                                    Button {
                                        Task { await downloadAndImport(entry: entry, link: link) }
                                    } label: {
                                        if downloadingID == entry.id {
                                            ProgressView().controlSize(.small)
                                        } else {
                                            Text(imported ? "重下" : "下载").font(.caption.weight(.semibold))
                                        }
                                    }
                                    .readingProminentButtonStyle()
                                    .controlSize(.small)
                                    .disabled(downloadingID != nil)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    if let next = nextPageURL, !next.isEmpty {
                        Button {
                            Task { await load(urlOverride: next, append: true) }
                        } label: {
                            HStack {
                                Spacer()
                                if isLoadingMore {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("加载下一页").font(.subheadline.weight(.medium)).foregroundStyle(ReadingTheme.accent)
                                }
                                Spacer()
                            }
                        }
                        .disabled(isLoadingMore)
                    }
                }
                .refreshable {
                    await load(urlOverride: nil, append: false)
                }
            }
        }
        .navigationTitle(title)
        .searchable(text: $searchQuery, prompt: searchTemplateURL == nil ? "筛选当前目录" : "搜索 OPDS 书库")
        .onSubmit(of: .search) {
            let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty, let tpl = searchTemplateURL, !tpl.isEmpty else { return }
            guard let targetURL = OPDSParser.buildSearchURL(
                template: tpl,
                query: q,
                baseURL: URL(string: urlString)
            ) else { return }
            isShowingRemoteSearch = true
            Task { await load(urlOverride: targetURL.absoluteString, append: false) }
        }
        .onChange(of: searchQuery) { newValue in
            if isShowingRemoteSearch && newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                isShowingRemoteSearch = false
                Task { await load(urlOverride: nil, append: false) }
            }
        }
        .task { await load(urlOverride: nil, append: false) }
    }

    private func load(urlOverride: String?, append: Bool) async {
        let targetStr = urlOverride ?? urlString
        guard let url = URL(string: targetStr) else {
            errorMessage = "OPDS 地址无效"
            isLoading = false
            return
        }
        if append {
            isLoadingMore = true
        } else {
            isLoading = true
            errorMessage = nil
        }
        defer {
            isLoading = false
            isLoadingMore = false
        }
        do {
            let resolvedUser = (username?.isEmpty == false) ? username : nil
            let fetched = try await client.fetchFeed(
                url: url,
                trustedOriginURL: trustedOriginURL,
                username: resolvedUser,
                password: password
            )
            if append {
                let existing = Set(entries.map(\.id))
                entries.append(contentsOf: fetched.entries.filter { !existing.contains($0.id) })
            } else {
                entries = fetched.entries
            }
            nextPageURL = fetched.nextPageURL
            if let tpl = fetched.searchTemplateURL, !tpl.isEmpty {
                searchTemplateURL = tpl
            } else if fetched.searchDescriptionURL != nil {
                if let resolvedTpl = await client.resolveSearchTemplate(
                    for: fetched,
                    trustedOriginURL: trustedOriginURL,
                    username: resolvedUser,
                    password: password
                ), !resolvedTpl.isEmpty {
                    searchTemplateURL = resolvedTpl
                }
            }
        } catch {
            if !append {
                errorMessage = error.localizedDescription
            } else {
                Toast.show("加载下一页失败：\(error.localizedDescription)", kind: .warning)
            }
        }
    }

    private func downloadAndImport(entry: OPDSEntry, link: OPDSLink) async {
        guard let url = URL(string: link.href) else { return }
        downloadingID = entry.id
        defer { downloadingID = nil }
        do {
            let localURL = try await client.downloadBook(
                from: url,
                suggestedTitle: entry.title,
                preferredExtension: link.fileExtension,
                trustedOriginURL: trustedOriginURL,
                username: (username?.isEmpty == false) ? username : nil,
                password: password
            )
            defer {
                try? FileManager.default.removeItem(at: localURL.deletingLastPathComponent())
            }
            let importedOK = await container.importLocalFile(at: localURL)
            if importedOK {
                Toast.show("《\(entry.title)》已下载并加入书架")
            }
        } catch {
            Toast.show("下载失败：\(error.localizedDescription)", kind: .warning)
        }
    }
}
