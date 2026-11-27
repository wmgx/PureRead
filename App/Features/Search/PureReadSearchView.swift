import SwiftUI
import PureReadModels

struct PureReadSearchView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var keyword = ""
    @State private var results: [PureReadSearchResult] = []
    @State private var isSearching = false
    @State private var selectedHit: PureReadSearchResult?

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    TextField("输入书名或作者…", text: $keyword)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await runSearch() } }
                    Button(isSearching ? "搜索中" : "搜索") {
                        Task { await runSearch() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSearching || keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding()

                if container.sources.filter(\.enabled).isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass.circle")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("尚未启用任何书源")
                            .font(.headline)
                        Text("请先在「书源」页导入你自己的书源 JSON 配置。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(results) { hit in
                        Button {
                            selectedHit = hit
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(hit.title)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text("\(hit.originCount) 源")
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.14))
                                        .clipShape(Capsule())
                                }
                                Text("\(hit.author) · \(hit.sourceName)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let intro = hit.intro, !intro.isEmpty {
                                    Text(intro)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("找书")
            .sheet(item: $selectedHit) { hit in
                NavigationView {
                    Form {
                        Section("书籍信息") {
                            PureReadLabeledRow("书名", value: hit.title)
                            PureReadLabeledRow("作者", value: hit.author.isEmpty ? "未知" : hit.author)
                            PureReadLabeledRow("主书源", value: hit.sourceName)
                            PureReadLabeledRow("聚合源数", value: "\(hit.originCount)")
                            if let latest = hit.latestChapter {
                                PureReadLabeledRow("最新章节", value: latest)
                            }
                        }
                        if let intro = hit.intro, !intro.isEmpty {
                            Section("简介") {
                                Text(intro).font(.footnote)
                            }
                        }
                        Section {
                            Button("加入书架") {
                                Task {
                                    await container.upsertBook(hit.toBook())
                                    selectedHit = nil
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .center)
                        }
                    }
                    .navigationTitle(hit.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { selectedHit = nil }
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func runSearch() async {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        defer { isSearching = false }
        results = await container.sourceService.searchAll(
            keyword: q,
            page: 1,
            sources: container.sources
        )
    }
}
