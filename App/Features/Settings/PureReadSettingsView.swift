import SwiftUI
import PureReadFoundation
import PureReadModels
import PureReadRuleEngine

struct PureReadSettingsView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var storageHealth: PureReadStorageHealth?
    @State private var compactStatus: String?
    @State private var newRuleName = ""
    @State private var newRulePattern = ""
    @State private var newRuleReplacement = ""

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack(spacing: 14) {
                        Image("BrandIcon")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("纯阅 PureRead")
                                .font(.headline)
                            Text("模块化 Swift 6 原生阅读器")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("阅读工具与知识管理") {
                    NavigationLink {
                        PureReadStatisticsView()
                    } label: {
                        Label("阅读统计 2.5（热力图 · 趋势 · 排行）", systemImage: "chart.bar.xaxis")
                    }
                    NavigationLink {
                        PureReadKnowledgeHubView()
                    } label: {
                        Label("知识库（划线 · 批注 · 金句卡片）", systemImage: "highlighter")
                    }
                    NavigationLink {
                        PureReadAISettingsAndUsageView()
                    } label: {
                        Label("AI 3.0 伴读配置与 Token 账本", systemImage: "sparkles")
                    }
                    NavigationLink {
                        PureReadTTSSettingsView()
                    } label: {
                        Label("朗读与在线语音（TTS · 白噪音）", systemImage: "waveform.and.mic")
                    }
                    NavigationLink {
                        PureReadSyncAndBackupView()
                    } label: {
                        Label("云同步与备份（WebDAV · iCloud · ZIP）", systemImage: "icloud.and.arrow.up")
                    }
                    NavigationLink {
                        PureReadWiFiTransferView()
                    } label: {
                        Label("Wi-Fi 局域网传书", systemImage: "wifi")
                    }
                    NavigationLink {
                        PureReadOPDSBrowserView()
                    } label: {
                        Label("OPDS 在线书库", systemImage: "books.vertical.circle")
                    }
                    Button {
                        Task {
                            await container.chapterCacheStore.clearTemporaryCache()
                            Toast.show("已清理临时阅读缓存（离线下载已保留）")
                        }
                    } label: {
                        Label("清理临时阅读缓存（保留离线下载）", systemImage: "trash.slash")
                    }
                }

                Section("显示与主题") {
                    Toggle("OLED 纯黑深色背景", isOn: $container.useOLEDPureBlack)
                }

                Section("WAL 存储健康透视") {
                    if let health = storageHealth {
                        PureReadLabeledRow("WAL 读写分离", value: health.walEnabled ? "已开启" : "未开启")
                        PureReadLabeledRow("并发读连接池", value: "\(health.readerPoolSize) 条 Reader")
                        PureReadLabeledRow("数据库版本", value: "v\(health.schemaVersion)")
                        PureReadLabeledRow("主库 / WAL 大小", value: "\(formatBytes(health.databaseBytes)) / \(formatBytes(health.walBytes))")
                    }
                    Button("压缩数据库（WAL Checkpoint + VACUUM）") {
                        Task {
                            do {
                                try await container.libraryStore.pool.compact()
                                compactStatus = "数据库压缩完成"
                                await refreshHealth()
                            } catch {
                                compactStatus = "压缩失败：\(error.localizedDescription)"
                            }
                        }
                    }
                    if let compactStatus {
                        Text(compactStatus).font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("正文净化规则（\(container.replaceRules.count)）") {
                    TextField("规则名称", text: $newRuleName)
                    TextField("匹配正则", text: $newRulePattern)
                        .font(.system(.caption, design: .monospaced))
                    TextField("替换为（留空即删除）", text: $newRuleReplacement)
                    Button("添加净化规则") {
                        let name = newRuleName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let pattern = newRulePattern.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty, !pattern.isEmpty else { return }
                        let rule = PureReadReplaceRule(name: name, pattern: pattern, replacement: newRuleReplacement)
                        newRuleName = ""
                        newRulePattern = ""
                        newRuleReplacement = ""
                        Task { await container.saveReplaceRule(rule) }
                    }
                    ForEach(container.replaceRules) { rule in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.name).font(.subheadline.weight(.medium))
                            Text(rule.pattern)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                Task { await container.deleteReplaceRule(rule) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }

                Section("诊断与开源说明") {
                    NavigationLink("运行诊断日志") {
                        List(PureReadDiagnostics.shared.recentEvents()) { event in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("[\(event.category)]").font(.caption.weight(.semibold))
                                    Spacer()
                                    Text(event.date, style: .time).font(.caption2).foregroundStyle(.secondary)
                                }
                                Text(event.message).font(.caption)
                            }
                        }
                        .navigationTitle("诊断日志")
                    }
                    PureReadLabeledRow("第三方解析库", value: "SwiftSoup (MIT) · Kanna (MIT)")
                    PureReadLabeledRow("Bundle ID", value: Bundle.main.bundleIdentifier ?? "top.wmgx.purereader")
                }
            }
            .navigationTitle("我的")
            .task {
                await refreshHealth()
            }
        }
        .navigationViewStyle(.stack)
    }

    private func refreshHealth() async {
        storageHealth = try? await container.libraryStore.pool.healthSnapshot()
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
