// swiftlint:disable all
import Foundation
import SwiftUI
import UIKit
import Combine

struct SubscriptionRootView: View {
    @ObservedObject var store = SubStore.shared
    @State private var showImport = false
    @State private var showDiag = false
    @State private var noteTarget: SubSource?
    @State private var noteText = ""

    var body: some View {
        NavigationView {
            List {
                if store.sources.isEmpty {
                    Text("还没有订阅源，点右上角「导入」粘贴订阅源 JSON 链接").foregroundColor(.secondary)
                }
                ForEach(store.sources) { s in
                    NavigationLink(destination: SubSourceView(source: s)) {
                        HStack(spacing: 12) {
                            SubRemoteImage(url: s.sourceIcon)
                                .frame(width: 40, height: 40)
                                .cornerRadius(8)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    if (s.pinned ?? false) {
                                        Image(systemName: "arrow.up").font(.caption2).foregroundColor(.orange)
                                    }
                                    Text(s.sourceName).lineLimit(1)
                                }
                                if let nt = s.note, !nt.isEmpty {
                                    Text(nt).font(.caption).foregroundColor(.secondary).lineLimit(1)
                                } else if !s.sourceGroup.isEmpty {
                                    Text(s.sourceGroup).font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                    .contextMenu {
                        Button {
                            store.togglePin(s)
                        } label: {
                            Label((s.pinned ?? false) ? "取消置顶" : "置顶", systemImage: "arrow.up")
                        }
                        Button {
                            noteText = s.note ?? ""
                            noteTarget = s
                        } label: {
                            Label("备注", systemImage: "square.and.pencil")
                        }
                        Button(role: .destructive) {
                            if let i = store.sources.firstIndex(where: { $0.sourceUrl == s.sourceUrl }) {
                                store.remove(at: IndexSet(integer: i))
                            }
                        } label: {
                            Label("卸载", systemImage: "trash")
                        }
                    }
                }
                .onDelete { store.remove(at: $0) }
                Section {
                    Text("Build v14 · 通用基础设施版（点左上角「诊断」可分块复制日志发给我）")
                        .font(.caption2).foregroundColor(.secondary)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("订阅源")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("诊断") { showDiag = true }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("导入") { showImport = true }
                }
            }
            .sheet(isPresented: $showImport) { SubImportView() }
            .sheet(isPresented: $showDiag) { SubDiagView() }
            .sheet(item: $noteTarget) { t in
                VStack(spacing: 16) {
                    Text("备注").font(.headline)
                    TextField("给这个源写个备注", text: $noteText)
                        .textFieldStyle(.roundedBorder)
                        .padding(.horizontal)
                    HStack(spacing: 12) {
                        Button("取消") { noteTarget = nil }
                        Button("保存") {
                            store.setNote(t, noteText)
                            noteTarget = nil
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.vertical, 24)
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct SubDiagView: View {
    @ObservedObject var diag = WasmDiag.shared
    @Environment(\.presentationMode) var pm
    @AppStorage("sub.diag.chunkLimit") private var chunkLimit: Int = 1800
    @State private var targetIdx = 0
    @State private var expandedIdx: Int? = 0
    @State private var toast = ""

    private func allLines() -> [String] {
        let iosVer = UIDevice.current.systemVersion
        let mangaSrcs = SourceManager.shared.sources
            .map { "\($0.manifest.info.id)=v\($0.manifest.info.version)" }
            .joined(separator: ", ")
        let subSrcs = SubStore.shared.sources.map { $0.sourceName }.joined(separator: ", ")
        var out: [String] = [
            "[ENV] Build v14 | iOS \(iosVer) | 漫画源版本: \(mangaSrcs.isEmpty ? "无" : mangaSrcs)",
            "[ENV] 订阅源: \(subSrcs.isEmpty ? "无" : subSrcs)",
            "[ENV] 日志条数: \(diag.snapshot().count)"
        ]
        out.append(contentsOf: diag.snapshot())
        return out
    }

    private func makeChunks(_ lines: [String], limit: Int) -> [String] {
        var chunks: [String] = []
        var cur = ""
        for line in lines {
            if line.count > limit {
                if !cur.isEmpty { chunks.append(cur); cur = "" }
                let chars = Array(line)
                var i = 0
                while i < chars.count {
                    let end = min(i + limit, chars.count)
                    chunks.append(String(chars[i..<end]))
                    i = end
                }
                continue
            }
            if cur.isEmpty {
                cur = line
            } else if cur.count + line.count + 1 <= limit {
                cur += "\n" + line
            } else {
                chunks.append(cur)
                cur = line
            }
        }
        if !cur.isEmpty { chunks.append(cur) }
        return chunks
    }

    private func copyChunk(_ idx: Int, chunks: [String]) {
        guard idx >= 0, idx < chunks.count else { return }
        UIPasteboard.general.string = chunks[idx]
        targetIdx = idx
        toast = "已复制第 \(idx + 1) 块（\(chunks[idx].count) 字）"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if self.toast == "已复制第 \(idx + 1) 块（\(chunks[idx].count) 字）" { self.toast = "" }
        }
    }

    var body: some View {
        let chunks = makeChunks(allLines(), limit: chunkLimit)
        let safeIdx = min(max(0, targetIdx), max(0, chunks.count - 1))

        return NavigationView {
            List {
                Section(header: Text("分块复制（避免 QQ 输入框字数上限截断）")) {
                    Picker("单块字数上限", selection: $chunkLimit) {
                        Text("1500 字").tag(1500)
                        Text("1800 字").tag(1800)
                        Text("2500 字").tag(2500)
                        Text("3500 字").tag(3500)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: chunkLimit) { _ in targetIdx = 0 }

                    Text("共 \(chunks.count) 块。流程：点下面「复制当前块」→ 去 QQ 粘贴发送 → 回来点「下一块 ›」→ 再复制发送。")
                        .font(.caption2).foregroundColor(.secondary)

                    HStack(spacing: 12) {
                        Button {
                            copyChunk(safeIdx, chunks: chunks)
                        } label: {
                            Text(chunks.isEmpty ? "没有日志" : "复制第 \(safeIdx + 1)/\(chunks.count) 块")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(chunks.isEmpty)

                        Button("下一块 ›") {
                            if safeIdx + 1 < chunks.count {
                                targetIdx = safeIdx + 1
                                expandedIdx = safeIdx + 1
                            } else {
                                targetIdx = 0
                                expandedIdx = 0
                                toast = "已回到第 1 块"
                            }
                        }
                        .buttonStyle(.bordered)
                    }

                    HStack(spacing: 14) {
                        Button("‹ 上一块") {
                            if safeIdx > 0 {
                                targetIdx = safeIdx - 1
                                expandedIdx = safeIdx - 1
                            }
                        }.font(.caption)
                        Button("全部合并复制(不分块)") {
                            UIPasteboard.general.string = allLines().joined(separator: "\n")
                            toast = "已合并复制全部日志"
                        }.font(.caption)
                        Spacer()
                        if !toast.isEmpty {
                            Text(toast).font(.caption2).foregroundColor(.blue)
                        }
                    }
                    Button("清空日志") {
                        diag.clear()
                        targetIdx = 0
                        expandedIdx = 0
                    }.font(.caption).foregroundColor(.red)
                }

                Section(header: Text("每一块（点右侧按钮可单独复制该块；点展开可查看内容）")) {
                    ForEach(Array(chunks.enumerated()), id: \.offset) { idx, text in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("第 \(idx + 1) 块 · \(text.count) 字")
                                    .font(.subheadline.weight(idx == safeIdx ? .semibold : .regular))
                                    .foregroundColor(idx == safeIdx ? .blue : .primary)
                                Spacer()
                                Button("复制第 \(idx + 1) 块") {
                                    expandedIdx = nil
                                    copyChunk(idx, chunks: chunks)
                                }.font(.caption)
                            }
                            Button {
                                expandedIdx = (expandedIdx == idx) ? nil : idx
                            } label: {
                                Text(expandedIdx == idx ? "收起内容" : "展开查看这一块内容")
                                    .font(.caption2).foregroundColor(.secondary)
                            }
                            if expandedIdx == idx {
                                Text(text)
                                    .font(.system(size: 10, design: .monospaced))
                                    .lineLimit(nil)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("诊断日志 v14")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { pm.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
