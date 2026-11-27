import SwiftUI

/// OPDS 在线书库浏览与一键下载导入视图。
struct PureReadOPDSBrowserView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @StateObject private var store = OPDSCatalogStore()
    @State private var showAddSheet = false
    @State private var draftName = ""
    @State private var draftURL = ""
    @State private var draftUser = ""
    @State private var draftPass = ""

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
                                Text(catalog.name).font(.headline)
                                Text(catalog.url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                store.removeCatalog(catalog)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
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
                Button { showAddSheet = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $showAddSheet) {
            ReadingNavigationStack {
                Form {
                    Section("添加 OPDS 目录") {
                        TextField("名称（如：Calibre 家庭书库）", text: $draftName)
                        TextField("OPDS URL（https://…）", text: $draftURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("用户名（可选）", text: $draftUser)
                            .textInputAutocapitalization(.never)
                        SecureField("密码（可选，存入系统钥匙串）", text: $draftPass)
                    }
                }
                .navigationTitle("添加 OPDS 书库")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showAddSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            _ = store.addCatalog(
                                name: draftName.isEmpty ? draftURL : draftName,
                                url: draftURL,
                                username: draftUser,
                                password: draftPass
                            )
                            draftName = ""
                            draftURL = ""
                            draftUser = ""
                            draftPass = ""
                            showAddSheet = false
                            Toast.show("OPDS 书库已添加")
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

    @State private var feed: OPDSFeed? = nil
    @State private var isLoading = true
    @State private var errorMessage: String? = nil
    @State private var downloadingID: String? = nil

    private let client = OPDSClient()

    var body: some View {
        Group {
            if isLoading {
                ProgressView("正在加载 OPDS 目录…")
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Text(errorMessage).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                    Button("重试") { Task { await load() } }.buttonStyle(.borderedProminent)
                }
                .padding()
            } else if let feed {
                List(feed.entries) { entry in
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
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.title).font(.headline)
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
                                        Text("下载").font(.caption.weight(.semibold))
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(downloadingID != nil)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .navigationTitle(title)
        .task { await load() }
    }

    private func load() async {
        guard let url = URL(string: urlString) else {
            errorMessage = "OPDS 地址无效"
            isLoading = false
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            feed = try await client.fetchFeed(
                url: url,
                trustedOriginURL: trustedOriginURL,
                username: (username?.isEmpty == false) ? username : nil,
                password: password
            )
        } catch {
            errorMessage = error.localizedDescription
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
            await container.importLocalFile(at: localURL)
            Toast.show("《\(entry.title)》已下载并加入书架")
        } catch {
            Toast.show("下载失败：\(error.localizedDescription)", kind: .warning)
        }
    }
}
