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
    @AppStorage("sub.sourceSymbol") private var symbolChar: String = "◈"
    @AppStorage("sub.groupBySource") private var groupBySource = true
    @State private var showImport = false
    @State private var showDiag = false
    @State private var editTarget: SubSource?
    @State private var noteText = ""
    @State private var groupText = ""
    @State private var updateMsg = ""

    private var displaySymbol: String {
        let s = symbolChar.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "◈" : s
    }

    private var groupNames: [String] {
        var names: [String] = []
        for s in store.sources {
            if !names.contains(s.sourceGroup) { names.append(s.sourceGroup) }
        }
        return names
    }

    private var shouldGroup: Bool {
        groupBySource && (groupNames.count > 1 || !(groupNames.first ?? "").isEmpty)
    }

    private func groupSources(_ g: String) -> [SubSource] {
        store.sources.filter { $0.sourceGroup == g }
    }

    @ViewBuilder private func sourceRow(_ s: SubSource) -> some View {
        NavigationLink(destination: SubSourceView(source: s)) {
            HStack(spacing: 12) {
                Text(displaySymbol)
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
                    } else if !s.sourceGroup.isEmpty && !shouldGroup {
                        Text(s.sourceGroup).font(.caption).foregroundColor(.secondary).lineLimit(1)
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
                groupText = s.sourceGroup
                editTarget = s
            } label: {
                Label("备注与分组", systemImage: "square.and.pencil")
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
                if shouldGroup {
                    ForEach(groupNames, id: \.self) { g in
                        Section(header: Text(g.isEmpty ? "未分组" : g)) {
                            ForEach(groupSources(g)) { s in
                                sourceRow(s)
                            }
                        }
                    }
                } else {
                    ForEach(store.sources) { s in
                        sourceRow(s)
                    }
                    .onDelete { idx in
                        let urls = idx.map { store.sources[$0].sourceUrl }
                        for u in urls { store.remove(sourceUrl: u) }
                    }
                }
                Section(header: Text("显示与更新")) {
                    HStack {
                        Text("源图标符号").font(.subheadline)
                        Spacer()
                        TextField("◈", text: $symbolChar)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 100)
                            .multilineTextAlignment(.center)
                    }
                    Toggle("按分组归类显示源", isOn: $groupBySource)
                    Button(updateMsg.isEmpty ? "一键更新全部订阅源规则" : updateMsg) {
                        updateAllRules()
                    }
                    .disabled(updateMsg == "正在更新…")
                    Text("Build v15 · 点源内右上角小方格/横线可单独切换该源样式")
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
            .sheet(isPresented: $showDiag) { SubDiagView() }
            .sheet(item: $editTarget) { t in
                NavigationView {
                    Form {
                        Section(header: Text("备注")) {
                            TextField("给这个源写个备注", text: $noteText)
                        }
                        Section(header: Text("分组（同名分组会放在一起）")) {
                            TextField("例如：破解自用 / 短剧", text: $groupText)
                        }
                    }
                    .navigationTitle(t.sourceName)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Button("取消") { editTarget = nil }
                        }
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("保存") {
                                store.setNote(t, noteText)
                                store.setGroup(t, groupText)
                                editTarget = nil
                            }
                        }
                    }
                }
                .navigationViewStyle(.stack)
            }
        }
        .navigationViewStyle(.stack)
    }

    private func updateAllRules() {
        let snapshot = store.sources
        let withRepo = snapshot.filter { ($0.sourceRepoUrl ?? "").isEmpty == false }
        let missingCount = snapshot.count - withRepo.count
        guard !withRepo.isEmpty else {
            updateMsg = "旧源没有记录下载地址，重导一次后即可一键更新"
            return
        }
        updateMsg = "正在更新…"
        DispatchQueue.global(qos: .userInitiated).async {
            var toUpdate: [SubSource] = []
            for old in withRepo {
                guard let url = old.sourceRepoUrl, !url.isEmpty else { continue }
                let res = SubImporter.fetchRemote(from: url)
                if !res.sources.isEmpty {
                    let match = res.sources.first(where: { $0.sourceUrl == old.sourceUrl }) ?? res.sources.first!
                    var ns = match
                    ns.sourceRepoUrl = url
                    toUpdate.append(ns)
                }
            }
            DispatchQueue.main.async {
                store.add(toUpdate)
                let extra = missingCount > 0 ? "（另有 \(missingCount) 个早期源无下载地址，重导后可更新）" : ""
                updateMsg = "已更新 \(toUpdate.count) 个源\(extra)"
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                    if updateMsg.hasPrefix("已更新") { updateMsg = "" }
                }
            }
        }
    }
}

struct SubDiagView: View {
    @ObservedObject var diag = WasmDiag.shared
    @Environment(\.presentationMode) var pm
    @AppStorage("sub.diag.chunkLimit") private var chunkLimit: Int = 1800
    @State private var targetIdx = 0
    @State private var expandedIdx: Int? = 0
    @State private var toast = ""
    @State private var sysLogOn = false

    private func allLines() -> [String] {
        let iosVer = UIDevice.current.systemVersion
        let mangaSrcs = SourceManager.shared.sources
            .map { "\($0.manifest.info.id)=v\($0.manifest.info.version)" }
            .joined(separator: ", ")
        let subSrcs = SubStore.shared.sources.map { $0.sourceName }.joined(separator: ", ")
        var out: [String] = [
            "[ENV] Build v15 | iOS \(iosVer) | 漫画源版本: \(mangaSrcs.isEmpty ? "无" : mangaSrcs)",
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
            if self.toast.hasPrefix("已复制第 \(idx + 1)") { self.toast = "" }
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

                    Text("共 \(chunks.count) 块。流程：点下面「复制第 x/N 块」→ 去 QQ 粘贴发送 → 回来点「下一块 ›」→ 再复制发送。")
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
                    Toggle("同时写入系统日志（默认关，省电）", isOn: $sysLogOn)
                        .font(.caption)
                        .onChange(of: sysLogOn) { v in WasmDiag.shared.setSystemLog(v) }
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
            .navigationTitle("诊断日志 v15")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { sysLogOn = WasmDiag.shared.isSystemLogEnabled() }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { pm.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
