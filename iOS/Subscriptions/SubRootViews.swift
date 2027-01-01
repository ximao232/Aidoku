// swiftlint:disable all
import Foundation
import SwiftUI
import UIKit
import Combine

final class SubLayoutSettings: ObservableObject {
    static let shared = SubLayoutSettings()

    @Published var globalMode: String {
        didSet { UserDefaults.standard.set(globalMode, forKey: "sub.layout.global") }
    }
    @Published private(set) var overrides: [String: String] {
        didSet {
            UserDefaults.standard.set(overrides, forKey: "sub.layout.overrides")
        }
    }

    private init() {
        let g = UserDefaults.standard.string(forKey: "sub.layout.global") ?? "grid"
        self.globalMode = g
        self.overrides = (UserDefaults.standard.dictionary(forKey: "sub.layout.overrides") as? [String: String]) ?? [:]
    }

    func mode(for sourceUrl: String) -> String {
        overrides[sourceUrl] ?? globalMode
    }

    func toggleGlobal() {
        globalMode = globalMode == "grid" ? "list" : "grid"
        // 外面切换：清空各源单独设置，让所有订阅源都跟随
        overrides = [:]
    }

    func toggleFor(_ sourceUrl: String) {
        var cur = overrides[sourceUrl] ?? globalMode
        cur = cur == "grid" ? "list" : "grid"
        overrides[sourceUrl] = cur
    }
}

struct SubVideoCard: View {
    let image: String
    var decodeJS: String = ""
    var headers: [String: String] = [:]
    var xorKey: Int = 0
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay(
                    SubRemoteImage(url: image, decodeJS: decodeJS, headers: headers, xorKey: xorKey)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                )
                .clipped()
                .cornerRadius(8)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
            Text(subtitle.isEmpty ? " " : subtitle)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 15, maxHeight: 15, alignment: .leading)
        }
        .foregroundColor(.primary)
        .contentShape(Rectangle())
    }
}

struct SubscriptionRootView: View {
    @ObservedObject var store = SubStore.shared
    @ObservedObject var layout = SubLayoutSettings.shared
    @State private var showImport = false
    @State private var noteTarget: SubSource?
    @State private var noteText = ""

    @ViewBuilder private func sourceRow(_ s: SubSource) -> some View {
        NavigationLink(destination: SubSourceView(source: s)) {
            HStack(spacing: 12) {
                Text("◈")
                    .font(.system(size: 21))
                    .foregroundColor(.secondary)
                    .frame(width: 26, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        if (s.pinned ?? false) {
                            Image(systemName: "arrow.up").font(.caption2).foregroundColor(.orange)
                        }
                        Text(s.sourceName).lineLimit(1)
                    }
                    if let nt = s.note, !nt.isEmpty {
                        Text(nt).font(.caption).foregroundColor(.secondary).lineLimit(1)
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
                store.remove(sourceUrl: s.sourceUrl)
            } label: {
                Label("卸载", systemImage: "trash")
            }
        }
    }

    var body: some View {
        NavigationView {
            List {
                if store.sources.isEmpty {
                    Text("还没有订阅源，点右上角「导入」粘贴订阅源 JSON 链接").foregroundColor(.secondary)
                }
                ForEach(store.sources) { s in
                    sourceRow(s)
                }
                .onDelete { idx in
                    let urls = idx.map { store.sources[$0].sourceUrl }
                    for u in urls { store.remove(sourceUrl: u) }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("订阅源")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 14) {
                        Button {
                            layout.toggleGlobal()
                        } label: {
                            Image(systemName: layout.globalMode == "grid" ? "square.grid.2x2" : "list.bullet")
                        }
                        Button("导入") { showImport = true }
                    }
                }
            }
            .sheet(isPresented: $showImport) { SubImportView() }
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
            "[ENV] Build v16 | iOS \(iosVer) | 漫画源版本: \(mangaSrcs.isEmpty ? "无" : mangaSrcs)",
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
        toast = "已复制 \(idx + 1)"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if self.toast == "已复制 \(idx + 1)" { self.toast = "" }
        }
    }

    var body: some View {
        let chunks = makeChunks(allLines(), limit: chunkLimit)
        let safeIdx = min(max(0, targetIdx), max(0, chunks.count - 1))

        return NavigationView {
            List {
                Section {
                    Picker("单块字数", selection: $chunkLimit) {
                        Text("1500").tag(1500)
                        Text("1800").tag(1800)
                        Text("2500").tag(2500)
                        Text("3500").tag(3500)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: chunkLimit) { _ in targetIdx = 0 }

                    HStack(spacing: 10) {
                        Button {
                            copyChunk(safeIdx, chunks: chunks)
                        } label: {
                            Text(chunks.isEmpty ? "无日志" : "复制 \(safeIdx + 1)/\(chunks.count)")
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
                            }
                        }
                        .buttonStyle(.bordered)
                    }

                    HStack(spacing: 14) {
                        Button("上一块") {
                            if safeIdx > 0 {
                                targetIdx = safeIdx - 1
                                expandedIdx = safeIdx - 1
                            }
                        }.font(.caption)
                        Button("合并复制") {
                            UIPasteboard.general.string = allLines().joined(separator: "\n")
                            toast = "已复制全部"
                        }.font(.caption)
                        Button("清空") {
                            diag.clear()
                            targetIdx = 0
                            expandedIdx = 0
                        }.font(.caption).foregroundColor(.red)
                        Spacer()
                        if !toast.isEmpty {
                            Text(toast).font(.caption2).foregroundColor(.blue)
                        }
                    }
                }

                Section {
                    ForEach(Array(chunks.enumerated()), id: \.offset) { idx, text in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("\(idx + 1)/\(chunks.count) · \(text.count)字")
                                    .font(.subheadline)
                                    .foregroundColor(idx == safeIdx ? .blue : .primary)
                                Spacer()
                                Button("复制") {
                                    expandedIdx = nil
                                    copyChunk(idx, chunks: chunks)
                                }.font(.caption)
                            }
                            Button {
                                expandedIdx = (expandedIdx == idx) ? nil : idx
                            } label: {
                                Text(expandedIdx == idx ? "收起" : "查看")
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
            .navigationTitle("诊断日志")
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
