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
final class SubParser {
    let source: SubSource
    init(_ source: SubSource) { self.source = source }
    static func defaultHeaders(_ source: SubSource) -> [String: String] {
        var h = SubHTTP.headerDict(source.str("header"))
        if h.keys.first(where: { $0.lowercased() == "user-agent" }) == nil {
            h["User-Agent"] = SubText.userAgent
        }
        return h
    }
    func channels() -> [SubChannel] {
        let js = SubJSPool.runtime(for: source)
        var sort = source.str("sortUrl")
        if sort.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("@js:") {
            js.setGlobals(result: "", baseUrl: source.sourceUrl)
            sort = js.valueToString(js.evalRaw(String(sort.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst(4))))
        }
        var out: [SubChannel] = []
        for line in sort.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let r = t.range(of: "::") else { continue }
            let title = String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            let tpl = String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            if title.isEmpty || tpl.isEmpty { continue }
            out.append(SubChannel(title: title, template: tpl, url: tpl))
        }
        return out
    }
    func channelURL(_ ch: SubChannel, page: Int, sub: String = "") -> String {
        let js = SubJSPool.runtime(for: source)
        js.ctx.setObject(sub, forKeyedSubscript: "sub" as NSString)
        return js.expandTemplate(ch.template, baseUrl: source.sourceUrl, page: page)
    }
    func list(channel: SubChannel, page: Int, sub: String = "") -> (items: [SubArticle], error: String?) {
        let url = channelURL(channel, page: page, sub: sub)
        var method = "GET"
        var body: Data?
        var headers = SubParser.defaultHeaders(source)
        var urlPart = url
        if let r = url.range(of: ",{") {
            urlPart = String(url[..<r.lowerBound])
            let jsonPart = String(url[r.lowerBound...].dropFirst(1))
            if let d = jsonPart.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                if let m = o["method"] as? String { method = m.uppercased() }
                if let b = o["body"] as? String { body = b.data(using: .utf8) }
                if let hh = o["headers"] as? [String: Any] { for (k, v) in hh { headers[k] = "\(v)" } }
            }
        }
        guard let r = SubHTTP.fetch(urlPart, method: method, headers: headers, body: body, rate: source.str("concurrentRate")) else {
            return ([], "网络请求失败（可能是限速或超时）")
        }
        if r.code == 0 {
            return ([], "网络错误：\(r.error ?? "未知错误")（可稍后重试）")
        }
        if r.code < 200 || r.code >= 400 {
            return ([], "站点返回 HTTP \(r.code)")
        }
        let items = parseArticles(html: r.text, baseUrl: urlPart, page: page)
        if items.isEmpty {
            WasmDiag.shared.log("SUB-LIST", "解析0条 \(WasmDiag.shortURL(urlPart, maxLen: 70)) HTTP \(r.code) bodyLen=\(r.text.count) jsErr=\(jsLastErrorForLog())")
            return ([], "列表为空（HTTP \(r.code)，解析 0 条）")
        }
        return (items, nil)
    }
    func parseArticles(html: String, baseUrl: String, page: Int) -> [SubArticle] {
        let js = SubJSPool.runtime(for: source)
        let count = js.itemsFromRule(source.str("ruleArticles"), result: html, baseUrl: baseUrl, page: page)
        var out: [SubArticle] = []
        for i in 0..<count {
            js.bindItem(i)
            let title = SubText.clean(js.fieldRule(source.str("ruleTitle")))
            var link = SubText.clean(js.fieldRule(source.str("ruleLink")))
            let image = SubText.clean(js.fieldRule(source.str("ruleImage")))
            let pub = SubText.clean(js.fieldRule(source.str("rulePubDate")))
            let desc = SubText.clean(js.fieldRule(source.str("ruleDescription")))
            if !link.isEmpty {
                if link.hasPrefix("//") { link = "https:" + link }
                else if !link.hasPrefix("http") {
                    if link.hasPrefix("/") { link = SubParser.origin(baseUrl) + link }
                    else { link = SubParser.origin(baseUrl) + "/" + link }
                }
            }
            if title.isEmpty && link.isEmpty { continue }
            out.append(SubArticle(title: title.isEmpty ? link : title, link: link, image: image, pubDate: pub, desc: desc))
        }
        return out
    }
    private func jsLastErrorForLog() -> String {
        String(SubJSPool.runtime(for: source).lastError.prefix(60))
    }

    static func origin(_ url: String) -> String {
        guard let u = URL(string: url), let s = u.scheme, let h = u.host else { return "" }
        return "\(s)://\(h)"
    }
    func content(for item: SubArticle, episode: Int) -> (html: String, eps: [Int], direct: String?) {
        let base = SubParser.defaultHeaders(source)
        var page = ""
        if !item.link.isEmpty, let r = SubHTTP.fetch(item.link, headers: base) { page = r.text }
        let js = SubJSPool.runtime(for: source)
        js.setGlobals(result: page, baseUrl: item.link, page: 1)
        let rule = source.str("ruleContent").trimmingCharacters(in: .whitespacesAndNewlines)
        var html = ""
        if rule.hasPrefix("@js:") {
            html = js.valueToString(js.evalRaw(String(rule.dropFirst(4))))
        } else {
            html = js.expandTemplate(rule, baseUrl: item.link, page: 1)
        }
        var eps: [Int] = [1]
        if let re = try? NSRegularExpression(pattern: "\"eps\"\\s*:\\s*\\[([0-9,\\s]*)\\]") {
            let ns = html as NSString
            if let m = re.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 {
                let list = ns.substring(with: m.range(at: 1))
                let nums = list.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                if !nums.isEmpty { eps = nums }
            }
        }
        if eps == [1], let dr = html.range(of: "var D ="),
           let ddata = SubParser.extractJSONObject(String(html[dr.upperBound...])),
           let dobj = try? JSONSerialization.jsonObject(with: ddata) as? [String: Any],
           let arr = dobj["eps"] as? [Any] {
            var list: [Int] = []
            for it in arr {
                if let n = it as? Int { list.append(n) }
                else if let d = it as? [String: Any], let nv = d["n"], let n = Int("\(nv)") { list.append(n) }
            }
            if !list.isEmpty { eps = list }
        }
        html = SubParser.applyEpisode(html, episode: episode)
        let direct = SubParser.directPlayback(html: html, episode: episode, headers: base)
        if html.isEmpty || (html.count < 40 && html.range(of: "m3u8") == nil) {
            WasmDiag.shared.log("SUB-CONTENT", "解析结果很短/为空 base=\(WasmDiag.shortURL(item.link, maxLen: 60)) htmlLen=\(html.count) preview=\(String(html.prefix(50))) jsErr=\(jsLastErrorForLog())")
        } else {
            WasmDiag.shared.log("SUB-CONTENT", "解析OK base=\(WasmDiag.shortURL(item.link, maxLen: 50)) htmlLen=\(html.count) m3u8=\(html.range(of: "m3u8") != nil)")
        }
        return (html, eps, direct)
    }
    static func applyEpisode(_ html: String, episode: Int) -> String {
        if episode <= 1 { return html }
        var out = html
        if let re = try? NSRegularExpression(pattern: "\"ep\"\\s*:\\s*[0-9]+") {
            let ns = out as NSString
            out = re.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: ns.length), withTemplate: "\"ep\":\(episode)")
        }
        if let re2 = try? NSRegularExpression(pattern: "\"cur\"\\s*:\\s*[0-9]+") {
            let ns = out as NSString
            out = re2.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: ns.length), withTemplate: "\"cur\":\(episode)")
        }
        return out
    }
    /// 西瓜类播放页会在 HTML 内嵌 `var D = {...}` 配置；这里直接调用它的 playback 接口拿 m3u8
    static func directPlayback(html: String, episode: Int, headers: [String: String]) -> String? {
        if let re = try? NSRegularExpression(pattern: "https?://[^\"'\\s<>]+?\\.(?:m3u8|mp4)[^\"'\\s<>]*") {
            let ns = html as NSString
            if let m = re.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) {
                return ns.substring(with: m.range)
            }
        }
        guard let r = html.range(of: "var D = "),
              let data = SubParser.extractJSONObject(String(html[r.upperBound...])),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let host = (obj["host"] as? String) ?? ""
        let id = obj["id"].map { "\($0)" } ?? ""
        guard !host.isEmpty, !id.isEmpty else { return nil }
        let base = host.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let url = base + "/api/videos/" + id + "/episodes/\(episode)/playback"
        var h = headers
        h["Content-Type"] = "application/json"
        h["Accept"] = "application/json"
        h["Referer"] = base + "/video/" + id + "/"
        guard let r2 = SubHTTP.fetch(url, method: "POST", headers: h, body: Data("{}".utf8), timeout: 15),
              let j = try? JSONSerialization.jsonObject(with: r2.data) as? [String: Any] else { return nil }
        let d = j["data"] as? [String: Any]
        let streams = (d?["streams"] as? [String: Any]) ?? (j["streams"] as? [String: Any]) ?? [:]
        for key in ["main", "hevc", "preview"] {
            if let s = streams[key] as? String, s.contains(".m3u8") { return s }
        }
        if let v = d?["video_url"] as? String, v.contains(".m3u8") { return v }
        if let v = j["video_url"] as? String, v.contains(".m3u8") { return v }
        return nil
    }
    static func extractJSONObject(_ s: String) -> Data? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("{") else { return nil }
        let arr = Array(t.utf8)
        var depth = 0, inStr = false, esc = false, i = 0, end = -1
        while i < arr.count {
            let c = arr[i]
            if inStr {
                if esc { esc = false } else if c == 92 { esc = true } else if c == 34 { inStr = false }
            } else if c == 34 {
                inStr = true
            } else if c == 123 {
                depth += 1
            } else if c == 125 {
                depth -= 1
                if depth == 0 { end = i; break }
            }
            i += 1
        }
        guard end > 0 else { return nil }
        return Data(arr[0...end])
    }
    // 搜索（模板 URL + 可选的 ,{options} JSON）
    func search(keyword: String, page: Int, sub: String = "") -> [SubArticle] {
        var tpl = source.str("searchUrl")
        guard !tpl.isEmpty else { return [] }
        var method = "GET"
        var body: Data?
        var headers = SubParser.defaultHeaders(source)
        var url = ""
        let trimmed = tpl.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("@js:") {
            let js = SubJSPool.runtime(for: source)
            js.setGlobals(result: "", baseUrl: source.sourceUrl, key: keyword, page: page)
            js.ctx.setObject(sub, forKeyedSubscript: "sub" as NSString)
            url = js.valueToString(js.evalRaw(String(trimmed.dropFirst(4))))
        } else {
            let js = SubJSPool.runtime(for: source)
            js.ctx.setObject(sub, forKeyedSubscript: "sub" as NSString)
            let expanded = js.expandTemplate(tpl, baseUrl: source.sourceUrl, key: keyword, page: page)
            var urlPart = expanded
            if let r = expanded.range(of: ",{") {
                urlPart = String(expanded[..<r.lowerBound])
                let jsonPart = String(expanded[r.lowerBound...].dropFirst(1))
                if let d = jsonPart.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    if let m = o["method"] as? String { method = m.uppercased() }
                    if let b = o["body"] as? String { body = b.data(using: .utf8) }
                    if let h = o["headers"] as? [String: Any] { for (k, v) in h { headers[k] = "\(v)" } }
                }
            }
            url = urlPart
        }
        guard let r = SubHTTP.fetch(url, method: method, headers: headers, body: body) else { return [] }
        return parseArticles(html: r.text, baseUrl: url, page: page)
    }
}
// ---------- SwiftUI 界面 ----------
