import SwiftUI
import PureReadFoundation
import PureReadModels
import PureReadRuleEngine

struct PureReadSourcesView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var showImportSheet = false
    @State private var showDebuggerSheet = false
    @State private var importText = ""
    @State private var importFeedback: String?

    @State private var debugSampleInput = "<div class=\"book\"><a>纯阅示例</a></div>"
    @State private var debugRuleExpr = "class.book@tag.a@text"
    @State private var debugOutput = ""

    var body: some View {
        NavigationView {
            List {
                if container.sources.isEmpty {
                    Section {
                        Text("暂无书源。纯阅不内置第三方书源，请点击右上角「+」导入你自己维护的书源 JSON。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section("已导入书源（\(container.sources.count)）") {
                        ForEach(container.sources) { source in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(source.bookSourceName).font(.headline)
                                    Text(source.bookSourceUrl)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { source.enabled },
                                    set: { _ in Task { await container.toggleSourceEnabled(source) } }
                                ))
                                .labelsHidden()
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    Task { await container.deleteSource(source) }
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("书源")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        showDebuggerSheet = true
                    } label: {
                        Image(systemName: "wrench.and.screwdriver")
                    }
                    Button {
                        showImportSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showImportSheet) {
                NavigationView {
                    VStack(spacing: 12) {
                        TextEditor(text: $importText)
                            .font(.system(.caption, design: .monospaced))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
                            .padding()
                        if let importFeedback {
                            Text(importFeedback)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal)
                        }
                    }
                    .navigationTitle("粘贴书源 JSON")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { showImportSheet = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("导入") {
                                Task {
                                    do {
                                        let count = try await container.importSourcesJSON(importText)
                                        importFeedback = "成功导入 \(count) 条书源"
                                        importText = ""
                                        showImportSheet = false
                                    } catch {
                                        importFeedback = "导入失败：\(error.localizedDescription)"
                                    }
                                }
                            }
                            .disabled(importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
            .sheet(isPresented: $showDebuggerSheet) {
                NavigationView {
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
        }
        .navigationViewStyle(.stack)
    }
}
