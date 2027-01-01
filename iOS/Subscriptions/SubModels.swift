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

struct SubError: Error {
    let message: String
    init(_ m: String) { self.message = m }
}

enum SubText {
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 15_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.0 Mobile/15E148 Safari/604.1"

    static func decode(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let s = String(data: data, encoding: String.Encoding(rawValue: gb)) { return s }
        return ""
    }

    static func jsQuote(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\u{2028}": out += "\\u2028"
            case "\u{2029}": out += "\\u2029"
            default:
                if ch.value < 32 { out += String(format: "\\u%04x", ch.value) } else { out.unicodeScalars.append(ch) }
            }
        }
        out += "\""
        return out
    }

    static func clean(_ s: String) -> String {
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func noEmoji(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            let v = u.value
            if v >= 0x1F000 && v <= 0x1FAFF { continue }
            if v >= 0x2600 && v <= 0x27BF { continue }
            if v == 0xFE0F || v == 0x200D { continue }
            out.unicodeScalars.append(u)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// ---------- 模型 & 存储 ----------

struct SubSource: Codable, Identifiable, Equatable {
    var sourceUrl: String
    var sourceName: String
    var sourceIcon: String
    var sourceGroup: String
    var sourceComment: String
    var rawJSON: String
    var enabled: Bool
    var pinned: Bool? = nil
    var note: String? = nil
    var sourceRepoUrl: String? = nil

    var id: String { sourceUrl }

    var rawDict: [String: Any] {
        SubSourceCache.shared.dict(sourceUrl, rawJSON)
    }

    func str(_ key: String) -> String {
        guard let v = rawDict[key] else { return "" }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    static func make(from dict: [String: Any]) -> SubSource? {
        guard let url = dict["sourceUrl"] as? String, !url.isEmpty else { return nil }
        let looksRss = dict["ruleArticles"] != nil || dict["ruleContent"] != nil || dict["sortUrl"] != nil || dict["searchUrl"] != nil
        guard looksRss else { return nil }
        guard dict["bookSourceUrl"] == nil else { return nil }
        let data = (try? JSONSerialization.data(withJSONObject: dict, options: [])) ?? Data()
        let raw = String(data: data, encoding: .utf8) ?? "{}"
        let name = (dict["sourceName"] as? String) ?? ""
        return SubSource(
            sourceUrl: url,
            sourceName: name.isEmpty ? url : name,
            sourceIcon: (dict["sourceIcon"] as? String) ?? "",
            sourceGroup: (dict["sourceGroup"] as? String) ?? "",
            sourceComment: (dict["sourceComment"] as? String) ?? "",
            rawJSON: raw,
            enabled: true
        )
    }
}

final class SubStore: ObservableObject {
    static let shared = SubStore()
    @Published var sources: [SubSource] = []
    private let key = "Subs.sources.v1"

    init() { load() }

    func load() {
        if let data = UserDefaults.standard.data(forKey: key),
           let arr = try? JSONDecoder().decode([SubSource].self, from: data) {
            sources = arr
        }
    }

    func save() {
        if let data = try? JSONEncoder().encode(sources) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    @discardableResult
    func add(_ list: [SubSource]) -> Int {
        var added = 0
        for var s in list {
            SubSourceCache.shared.remove(s.sourceUrl)
            if let i = sources.firstIndex(where: { $0.sourceUrl == s.sourceUrl }) {
                s.enabled = sources[i].enabled
                s.pinned = sources[i].pinned
                s.note = sources[i].note
                if !sources[i].sourceGroup.isEmpty { s.sourceGroup = sources[i].sourceGroup }
                if s.sourceRepoUrl == nil { s.sourceRepoUrl = sources[i].sourceRepoUrl }
                sources[i] = s
            } else {
                sources.append(s)
                added += 1
            }
        }
        save()
        return added
    }

    func setGroup(_ s: SubSource, _ group: String) {
        guard let i = sources.firstIndex(where: { $0.sourceUrl == s.sourceUrl }) else { return }
        sources[i].sourceGroup = group
        save()
    }

    func remove(sourceUrl: String) {
        SubSourceCache.shared.remove(sourceUrl)
        sources.removeAll { $0.sourceUrl == sourceUrl }
        save()
    }

    func remove(at offsets: IndexSet) {
        for i in offsets.sorted(by: >) where i < sources.count { sources.remove(at: i) }
        save()
    }

    func togglePin(_ s: SubSource) {
        guard let i = sources.firstIndex(where: { $0.sourceUrl == s.sourceUrl }) else { return }
        sources[i].pinned = !(sources[i].pinned ?? false)
        let on = sources[i].pinned ?? false
        let item = sources.remove(at: i)
        if on { sources.insert(item, at: 0) } else { sources.append(item) }
        save()
    }

    func setNote(_ s: SubSource, _ note: String) {
        guard let i = sources.firstIndex(where: { $0.sourceUrl == s.sourceUrl }) else { return }
        sources[i].note = note
        save()
    }
}

final class SubVars {
    static let shared = SubVars()
    private var store: [String: [String: String]] = [:]
    private let key = "Subs.vars.v1"

    init() {
        if let d = UserDefaults.standard.data(forKey: key),
           let o = try? JSONDecoder().decode([String: [String: String]].self, from: d) {
            store = o
        }
    }

    func get(_ su: String, _ k: String) -> String? { store[su]?[k] }

    func put(_ su: String, _ k: String, _ v: String) {
        store[su, default: [:]][k] = v
        if let d = try? JSONEncoder().encode(store) { UserDefaults.standard.set(d, forKey: key) }
    }
}

enum SubImporter {
    static func parse(data: Data) -> [SubSource] {
        var d = data
        if d.starts(with: [0xEF, 0xBB, 0xBF]) { d = d.dropFirst(3) }
        guard let any = try? JSONSerialization.jsonObject(with: d, options: [.allowFragments]) else { return [] }
        var dicts: [[String: Any]] = []
        if let arr = any as? [[String: Any]] { dicts = arr }
        else if let obj = any as? [String: Any] {
            if let arr = obj["sources"] as? [[String: Any]] { dicts = arr } else { dicts = [obj] }
        }
        var out: [SubSource] = []
        for dd in dicts {
            if let s = SubSource.make(from: dd), !out.contains(where: { $0.sourceUrl == s.sourceUrl }) { out.append(s) }
        }
        return out
    }

    static func rawToJsDelivr(_ u: String) -> String? {
        guard let url = URL(string: u), url.host == "raw.githubusercontent.com" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 4 else { return nil }
        return "https://cdn.jsdelivr.net/gh/\(parts[0])/\(parts[1])@\(parts[2])/" + parts.dropFirst(3).joined(separator: "/")
    }

    static func fetchRemote(from u: String) -> (sources: [SubSource], usedUrl: String, error: String?) {
        var candidates: [String] = []
        if let mirror = rawToJsDelivr(u) { candidates.append(mirror) }
        candidates.append(u)
        var lastErr = "未知错误"
        for cand in candidates {
            let r = SubHTTP.fetch(cand, timeout: 25)
            if let r = r, r.code >= 200, r.code < 400 {
                let list = SubImporter.parse(data: r.data)
                if !list.isEmpty {
                    WasmDiag.shared.log("IMPORT", "成功 \(WasmDiag.shortURL(cand)) 解析 \(list.count) 源")
                    return (list, cand, nil)
                }
                lastErr = "返回内容不是有效的订阅源 JSON"
            } else {
                lastErr = "HTTP \(r?.code ?? 0) \(r?.error ?? "")"
            }
        }
        WasmDiag.shared.log("IMPORT", "失败 \(WasmDiag.shortURL(u)) \(lastErr)")
        return ([], u, lastErr)
    }
}

// ---------- HTTP ----------

struct SubChannel: Identifiable {
    let id = UUID()
    let title: String
    let template: String
    var url: String
}

struct SubArticle: Identifiable {
    let id = UUID()
    let title: String
    let link: String
    let image: String
    let pubDate: String
    let desc: String
}


final class SubSourceCache {
    struct Entry { let raw: String; let dict: [String: Any] }
    static let shared = SubSourceCache()
    private var cache: [String: Entry] = [:]
    private let lock = NSLock()

    func dict(_ url: String, _ raw: String) -> [String: Any] {
        lock.lock()
        if let e = cache[url], e.raw == raw {
            let d = e.dict
            lock.unlock()
            return d
        }
        lock.unlock()
        guard let data = raw.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        lock.lock()
        cache[url] = Entry(raw: raw, dict: o)
        if cache.count > 64 { cache.removeAll(keepingCapacity: true) }
        lock.unlock()
        return o
    }

    func remove(_ url: String) {
        lock.lock()
        cache.removeValue(forKey: url)
        lock.unlock()
    }
}

struct SubFavItem: Codable, Identifiable {
    var id: String
    var title: String
    var image: String
    var desc: String
    var link: String
    var sourceUrl: String
    var sourceName: String
}

final class SubFavStore: ObservableObject {
    static let shared = SubFavStore()
    @Published var items: [SubFavItem] = []
    private let key = "Subs.favs.v1"

    init() { load() }

    func load() {
        if let d = UserDefaults.standard.data(forKey: key),
           let a = try? JSONDecoder().decode([SubFavItem].self, from: d) {
            items = a
        }
    }

    func save() {
        if let d = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(d, forKey: key)
        }
    }

    private func favID(_ link: String, _ sourceUrl: String) -> String { sourceUrl + "|" + link }

    func isFav(link: String, sourceUrl: String) -> Bool { items.contains { $0.id == favID(link, sourceUrl) } }

    func toggle(item: SubArticle, source: SubSource) {
        let id = favID(item.link, source.sourceUrl)
        if let i = items.firstIndex(where: { $0.id == id }) {
            items.remove(at: i)
        } else {
            items.insert(SubFavItem(id: id, title: item.title, image: item.image, desc: item.desc, link: item.link,
                                    sourceUrl: source.sourceUrl, sourceName: source.sourceName), at: 0)
        }
        save()
    }

    func remove(_ item: SubFavItem) {
        items.removeAll { $0.id == item.id }
        save()
    }
}

