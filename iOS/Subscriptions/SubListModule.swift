// swiftlint:disable all
import Foundation
import SwiftUI
import UIKit
import Combine
import WebKit
import AVFoundation
import JavaScriptCore
import SwiftSoup
import CommonCrypto

struct SubOption: Identifiable {
    let id = UUID()
    let title: String
    let value: String
}

final class SubSourceModel: ObservableObject {
    @Published var channels: [SubChannel] = []
    @Published var items: [SubArticle] = []
    @Published var loading = false
    @Published var error = ""
    @Published var noMore = false
    @Published var searchMode = false
    @Published var subs: [SubOption] = []
    @Published var selectedSub = 0
    @Published private(set) var currentChannel: SubChannel?
    private var currentSub = ""
    private var lastKeyword = ""
    private var source: SubSource?
    private var page = 1
    private var token = 0

    func start(_ s: SubSource) {
        guard source == nil else { return }
        source = s
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let chs = SubParser(s).channels()
            DispatchQueue.main.async {
                var all = chs
                if !s.str("searchUrl").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    all.insert(SubChannel(title: "搜索", template: "", url: ""), at: all.isEmpty ? 0 : 1)
                }
                self.channels = all
                self.loading = false
                if let c = all.first { self.select(c) } else { self.error = "没有发现频道（sortUrl 为空）" }
            }
        }
    }

    func select(_ ch: SubChannel) {
        guard let s = source else { return }
        currentChannel = ch
        if ch.title == "搜索" && ch.template.isEmpty {
            searchMode = true
            token += 1
            page = 1
            items = []
            error = ""
            loading = false
            noMore = false
            var sopts: [SubOption] = []
            let sraw = s.str("subs")
            if let sd = sraw.data(using: .utf8), let so = try? JSONSerialization.jsonObject(with: sd) as? [String: Any],
               let sarr = so["搜索"] as? [[String: Any]] {
                for it in sarr {
                    if let t = it["t"] as? String, let v = it["v"] as? String { sopts.append(SubOption(title: t, value: v)) }
                }
            }
            subs = sopts
            selectedSub = 0
            currentSub = sopts.first?.value ?? ""
            return
        }
        searchMode = false
        var opts: [SubOption] = []
        let raw = s.str("subs")
        if let d = raw.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let arr = o[ch.title] as? [[String: Any]] {
            for it in arr {
                if let t = it["t"] as? String, let v = it["v"] as? String { opts.append(SubOption(title: t, value: v)) }
            }
        }
        subs = opts
        selectedSub = 0
        currentSub = opts.first?.value ?? ""
        let subVal = currentSub
        token += 1
        let my = token
        page = 1
        loading = true
        error = ""
        items = []
        noMore = false
        DispatchQueue.global(qos: .userInitiated).async {
            let res = SubParser(s).list(channel: ch, page: 1, sub: subVal)
            DispatchQueue.main.async {
                guard my == self.token else { return }
                self.items = res.items
                self.loading = false
                self.error = res.error ?? ""
            }
        }
    }

    func selectSub(_ idx: Int) {
        guard let s = source, let ch = currentChannel, idx >= 0, idx < subs.count else { return }
        selectedSub = idx
        currentSub = subs[idx].value
        let subVal = currentSub
        if searchMode {
            let kw = lastKeyword
            guard !kw.isEmpty else { return }
            token += 1
            let my = token
            page = 1
            loading = true
            error = ""
            items = []
            noMore = false
            DispatchQueue.global(qos: .userInitiated).async {
                let list = SubParser(s).search(keyword: kw, page: 1, sub: subVal)
                DispatchQueue.main.async {
                    guard my == self.token else { return }
                    self.items = list
                    self.loading = false
                    if list.isEmpty { self.error = "没有搜索结果" }
                }
            }
            return
        }
        token += 1
        let my = token
        page = 1
        loading = true
        error = ""
        items = []
        noMore = false
        DispatchQueue.global(qos: .userInitiated).async {
            let res = SubParser(s).list(channel: ch, page: 1, sub: subVal)
            DispatchQueue.main.async {
                guard my == self.token else { return }
                self.items = res.items
                self.loading = false
                self.error = res.error ?? ""
            }
        }
    }

    func doSearch(_ kw: String) {
        guard let s = source else { return }
        let k = kw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        lastKeyword = k
        searchMode = true
        token += 1
        let my = token
        page = 1
        loading = true
        error = ""
        items = []
        noMore = false
        let subVal = currentSub
        DispatchQueue.global(qos: .userInitiated).async {
            let list = SubParser(s).search(keyword: k, page: 1, sub: subVal)
            DispatchQueue.main.async {
                guard my == self.token else { return }
                self.items = list
                self.loading = false
                if list.isEmpty { self.error = "没有搜索结果" }
            }
        }
    }

    func loadMore(_ ch: SubChannel) {
        guard let s = source, !loading else { return }
        if searchMode {
            let kw = lastKeyword
            guard !kw.isEmpty else { return }
            token += 1
            let my = token
            loading = true
            let next = page + 1
            let subVal = currentSub
            DispatchQueue.global(qos: .userInitiated).async {
                let more = SubParser(s).search(keyword: kw, page: next, sub: subVal)
                DispatchQueue.main.async {
                    guard my == self.token else { return }
                    let links = Set(self.items.map { $0.link })
                    let added = more.filter { !links.contains($0.link) }
                    self.page = next
                    self.items.append(contentsOf: added)
                    self.loading = false
                    if added.isEmpty { self.noMore = true }
                }
            }
            return
        }
        token += 1
        let my = token
        loading = true
        let next = page + 1
        let subVal = currentSub
        DispatchQueue.global(qos: .userInitiated).async {
            let res = SubParser(s).list(channel: ch, page: next, sub: subVal)
            DispatchQueue.main.async {
                guard my == self.token else { return }
                let links = Set(self.items.map { $0.link })
                if let err = res.error, !err.isEmpty {
                    self.loading = false
                    self.error = err
                    return
                }
                let added = res.items.filter { !links.contains($0.link) }
                self.page = next
                self.items.append(contentsOf: added)
                self.loading = false
                if added.isEmpty { self.noMore = true }
            }
        }
    }
}


struct SubSourceView: View {
    let source: SubSource
    @StateObject private var model = SubSourceModel()
    @ObservedObject var layout = SubLayoutSettings.shared
    @State private var searchText = ""
    @State private var localFilter = ""

    private var isGrid: Bool {
        layout.mode(for: source.sourceUrl) == "grid"
    }

    private var shownItems: [SubArticle] {
        let k = localFilter.trimmingCharacters(in: .whitespaces)
        if k.isEmpty { return model.items }
        return model.items.filter {
            $0.title.range(of: k, options: .caseInsensitive) != nil ||
            $0.desc.range(of: k, options: .caseInsensitive) != nil
        }
    }

    private var cardColumns: [GridItem] {
        [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
    }

    private func card(for item: SubArticle) -> SubVideoCard {
        let subText = item.desc.isEmpty ? item.pubDate : item.desc
        return SubVideoCard(
            image: item.image,
            decodeJS: source.str("coverDecodeJs"),
            headers: SubParser.defaultHeaders(source),
            xorKey: Int(source.str("coverXor")) ?? 0,
            title: item.title,
            subtitle: subText
        )
    }

    private var footerView: some View {
        Group {
            if let ch = model.currentChannel {
                if model.noMore {
                    Text("没有更多了").font(.caption).foregroundColor(.secondary).padding()
                } else {
                    ZStack {
                        Text("上拉加载更多").font(.caption).foregroundColor(.secondary)
                        if model.loading { ProgressView() }
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                    .onAppear { model.loadMore(ch) }
                }
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.searchMode {
                HStack(spacing: 8) {
                    TextField("输入关键词搜索", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.search)
                    Button("搜索") { model.doSearch(searchText) }
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
                Divider()
            }
            if !model.channels.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.channels) { ch in
                            Button(ch.title) { model.select(ch); localFilter = "" }
                                .font(.subheadline)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(model.currentChannel?.id == ch.id ? Color.pink : Color.gray.opacity(0.2))
                                .foregroundColor(model.currentChannel?.id == ch.id ? .white : .primary)
                                .cornerRadius(14)
                        }
                    }.padding(.horizontal).padding(.vertical, 8)
                }
                Divider()
            }
            if !model.subs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(model.subs.enumerated()), id: \.offset) { idx, sub in
                            Button(sub.title) { model.selectSub(idx); localFilter = "" }
                                .font(.footnote)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(model.selectedSub == idx ? Color.pink.opacity(0.85) : Color.gray.opacity(0.15))
                                .foregroundColor(model.selectedSub == idx ? .white : .primary)
                                .cornerRadius(12)
                        }
                    }.padding(.horizontal).padding(.vertical, 6)
                }
                Divider()
            }
            if !model.items.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease.circle").font(.caption).foregroundColor(.secondary)
                    TextField("本页快速筛选（不联网）", text: $localFilter).font(.footnote)
                    if !localFilter.isEmpty {
                        Button("清空") { localFilter = "" }.font(.caption)
                    }
                }
                .padding(.horizontal).padding(.vertical, 5)
                .background(Color.gray.opacity(0.06))
                Divider()
            }
            if model.loading && model.items.isEmpty {
                Spacer(); ProgressView("加载中…"); Spacer()
            } else if model.items.isEmpty {
                Spacer(); Text(model.error.isEmpty ? "暂无内容" : model.error).foregroundColor(.secondary).padding(); Spacer()
            } else if shownItems.isEmpty {
                Spacer(); Text("本页没有标题包含「\(localFilter)」的条目").foregroundColor(.secondary); Spacer()
            } else if isGrid {
                ScrollView {
                    VStack(spacing: 8) {
                        LazyVGrid(columns: cardColumns, spacing: 10) {
                            ForEach(shownItems) { item in
                                NavigationLink(destination: SubDetailView(source: source, item: item)) {
                                    card(for: item)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                        footerView
                    }
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(shownItems) { item in
                            NavigationLink(destination: SubDetailView(source: source, item: item)) {
                                HStack(spacing: 10) {
                                    SubRemoteImage(
                                        url: item.image,
                                        decodeJS: source.str("coverDecodeJs"),
                                        headers: SubParser.defaultHeaders(source),
                                        xorKey: Int(source.str("coverXor")) ?? 0
                                    ).frame(width: 80, height: 110).cornerRadius(6)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title).font(.body).lineLimit(3)
                                        if !item.pubDate.isEmpty { Text(item.pubDate).font(.caption).foregroundColor(.secondary) }
                                        if !item.desc.isEmpty { Text(item.desc).font(.caption).foregroundColor(.secondary).lineLimit(2) }
                                    }
                                    Spacer()
                                }.padding(.horizontal)
                            }
                            Divider().padding(.leading)
                        }
                        footerView
                    }
                }
            }
        }
        .navigationTitle(SubText.noEmoji(source.sourceName))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarItems(trailing:
            Button {
                layout.toggleFor(source.sourceUrl)
            } label: {
                Image(systemName: isGrid ? "square.grid.2x2" : "list.bullet")
            }
        )
        .onAppear { model.start(source) }
    }
}

struct SubPlayRequest: Identifiable {
    let id = UUID()
    let episode: Int
    let baseHTML: String
    let eps: [Int]
}

