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

final class SubSourceHomeController: UITableViewController, UISearchResultsUpdating {
    private let store = SubStore.shared
    private let layout = SubLayoutSettings.shared
    private var bag = Set<AnyCancellable>()
    private lazy var searchController = UISearchController(searchResultsController: nil)
    private var shown: [SubSource] = []

    init() {
        super.init(style: .grouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "订阅源"
        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.hidesSearchBarWhenScrolling = false

        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        navigationItem.searchController = searchController

        tableView.register(SourceTableViewCell.self, forCellReuseIdentifier: "SourceTableViewCell")
        tableView.register(
            UITableViewHeaderFooterView.self,
            forHeaderFooterViewReuseIdentifier: String(describing: UITableViewHeaderFooterView.self)
        )
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 72
        tableView.sectionFooterHeight = 8
        tableView.separatorStyle = .none
        tableView.backgroundColor = .systemBackground

        updateNavbarButtons()
        store.$sources.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.refreshList()
            self?.updateNavbarButtons()
        }.store(in: &bag)
        refreshList()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshList()
    }

    private func updateNavbarButtons() {
        let importBtn = UIBarButtonItem(title: "导入", style: .plain, target: self, action: #selector(openImport))
        let layoutBtn = UIBarButtonItem(
            image: UIImage(systemName: layout.globalMode == "grid" ? "square.grid.2x2" : "list.bullet"),
            style: .plain,
            target: self,
            action: #selector(toggleGlobalLayout)
        )
        navigationItem.rightBarButtonItems = [importBtn, layoutBtn]
    }

    @objc private func toggleGlobalLayout() {
        layout.toggleGlobal()
        updateNavbarButtons()
    }

    @objc private func openImport() {
        present(UIHostingController(rootView: SubImportView()), animated: true)
    }

    private func refreshList() {
        let q = searchController.searchBar.text?.trimmingCharacters(in: .whitespaces) ?? ""
        let all = store.sources
        shown = q.isEmpty ? all : all.filter {
            $0.sourceName.localizedCaseInsensitiveContains(q)
                || ($0.note ?? "").localizedCaseInsensitiveContains(q)
                || ($0.sourceGroup ?? "").localizedCaseInsensitiveContains(q)
        }
        if sourcesEmptyViewShown() != shown.isEmpty || tableView.backgroundView == nil && shown.isEmpty {
            updateBackground()
        }
        tableView.reloadData()
    }

    private func sourcesEmptyViewShown() -> Bool {
        tableView.backgroundView != nil
    }

    private func updateBackground() {
        if shown.isEmpty {
            let lb = UILabel()
            let q = searchController.searchBar.text?.trimmingCharacters(in: .whitespaces) ?? ""
            lb.text = q.isEmpty ? "还没有订阅源" : "没有匹配的订阅源"
            lb.font = UIFont.systemFont(ofSize: 15)
            lb.textColor = .secondaryLabel
            lb.textAlignment = .center
            tableView.backgroundView = lb
        } else {
            tableView.backgroundView = nil
        }
    }

    func updateSearchResults(for searchController: UISearchController) {
        refreshList()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { shown.count }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard let cell = tableView.dequeueReusableHeaderFooterView(
            withIdentifier: String(describing: UITableViewHeaderFooterView.self)
        ) else { return nil }
        var config = SmallSectionHeaderConfiguration()
        config.title = NSLocalizedString("INSTALLED", comment: "")
        cell.contentConfiguration = config
        return cell
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: "SourceTableViewCell", for: indexPath
        ) as? SourceTableViewCell, shown.indices.contains(indexPath.row) else {
            return UITableViewCell()
        }
        let s = shown[indexPath.row]
        let ver = Int(s.str("version")) ?? 1
        let rating: SourceInfo2.ContentRating = (s.rawDict["nsfw"] as? Int == 0) ? .safe : .nsfw
        let info = SourceInfo2(
            sourceId: s.sourceUrl,
            iconUrl: nil,
            name: SubText.noEmoji(s.sourceName),
            lang: "zh",
            version: ver,
            contentRating: rating,
            externalInfo: nil
        )
        cell.setSourceInfo(info)
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard shown.indices.contains(indexPath.row) else { return }
        tableView.deselectRow(at: indexPath, animated: true)
        let s = shown[indexPath.row]
        navigationController?.pushViewController(UIHostingController(rootView: SubSourceView(source: s)), animated: true)
    }

    override func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard shown.indices.contains(indexPath.row) else { return nil }
        let s = shown[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self = self else { return nil }
            let pinTitle = (s.pinned ?? false) ? "取消置顶" : "置顶"
            let pinAction = UIAction(title: pinTitle, image: UIImage(systemName: "arrow.up")) { _ in
                self.store.togglePin(s)
            }
            let noteAction = UIAction(title: "备注", image: UIImage(systemName: "square.and.pencil")) { _ in
                self.showNoteEditor(for: s)
            }
            let delAction = UIAction(title: "卸载", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                self.store.remove(sourceUrl: s.sourceUrl)
            }
            return UIMenu(children: [pinAction, noteAction, delAction])
        }
    }

    private func showNoteEditor(for s: SubSource) {
        let alert = UIAlertController(title: "备注", message: nil, preferredStyle: .alert)
        alert.addTextField { tf in
            tf.placeholder = s.sourceName
            tf.text = s.note ?? ""
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            let txt = alert?.textFields?.first?.text ?? ""
            self?.store.setNote(s, txt)
        })
        present(alert, animated: true)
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
            "[ENV] Build v18 | iOS \(iosVer) | 漫画源版本: \(mangaSrcs.isEmpty ? "无" : mangaSrcs)",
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
