// swiftlint:disable all
//
//  SceneDelegate.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 12/29/21.
//

import UIKit
import SwiftUI
import AVFoundation
import Network
import JavaScriptCore
import SwiftSoup
import WebKit
import CommonCrypto

class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        let tabController = UITabBarController()
        let libraryViewController = UINavigationController(rootViewController: LibraryViewController())
        let browseViewController = UINavigationController(rootViewController: BrowseViewController())
        let historyViewController = UIHostingController(rootView: SubscriptionRootView())
        let searchViewController = UIHostingController(rootView: SubFavView())
        let settingsViewController = UINavigationController(rootViewController: SettingsViewController())
        libraryViewController.tabBarItem = UITabBarItem(
            title: NSLocalizedString("LIBRARY", comment: ""),
            image: UIImage(systemName: "books.vertical.fill"),
            tag: 0
        )
        browseViewController.tabBarItem = UITabBarItem(
            title: NSLocalizedString("BROWSE", comment: ""),
            image: UIImage(systemName: "globe"),
            tag: 1
        )
        historyViewController.tabBarItem = UITabBarItem(
            title: NSLocalizedString("订阅源", comment: ""),
            image: UIImage(systemName: "play.rectangle.fill"),
            tag: 2
        )
        searchViewController.tabBarItem = UITabBarItem(
            title: NSLocalizedString("收藏", comment: ""),
            image: UIImage(systemName: "star"),
            tag: 3
        )
        settingsViewController.tabBarItem = UITabBarItem(
            title: NSLocalizedString("SETTINGS", comment: ""),
            image: UIImage(systemName: "gear"),
            tag: 4
        )
        tabController.viewControllers = [
            libraryViewController, browseViewController, historyViewController, searchViewController, settingsViewController
        ]

        let updateCount = UserDefaults.standard.integer(forKey: "Browse.updateCount")
        browseViewController.tabBarItem.badgeValue = updateCount > 0 ? String(updateCount) : nil

        // fix tab bar background flashing when performing appearance hack on manga view and source view
        if #available(iOS 15.0, *) {
            let tabBarAppearance = UITabBarAppearance()
            tabBarAppearance.configureWithOpaqueBackground()
            tabController.tabBar.scrollEdgeAppearance = tabBarAppearance
            tabController.tabBar.scrollEdgeAppearance = nil
        }

        if let windowScene = scene as? UIWindowScene {
            let window = UIWindow(windowScene: windowScene)
            window.rootViewController = tabController
            window.tintColor = .systemPink

            if UserDefaults.standard.bool(forKey: "General.useSystemAppearance") {
                window.overrideUserInterfaceStyle = .unspecified
            } else {
                if UserDefaults.standard.integer(forKey: "General.appearance") == 0 {
                    window.overrideUserInterfaceStyle = .light
                } else {
                    window.overrideUserInterfaceStyle = .dark
                }
            }

            self.window = window
            window.makeKeyAndVisible()
        }

        if let url = connectionOptions.urlContexts.first?.url,
           let delegate = UIApplication.shared.delegate as? AppDelegate {
            delegate.handleUrl(url: url)
        }
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
    }

    func sceneWillResignActive(_ scene: UIScene) {
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        if let url = URLContexts.first?.url, let delegate = UIApplication.shared.delegate as? AppDelegate {
            delegate.handleUrl(url: url)
        }
    }
}


// MARK: - ==================== 订阅源 / 短视频（自研） ====================
// 依据: AIDOKU_SUBSCRIPTION_MEMORY_TREE.md
// 组成: 订阅源模型与存储 -> 导入解析 -> Legado JS 兼容层(JavaScriptCore) -> 列表/详情/播放解析 -> SwiftUI 界面 -> AVPlayer 轻量播放器

// ---------- 通用工具 ----------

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
            if let i = sources.firstIndex(where: { $0.sourceUrl == s.sourceUrl }) {
                s.enabled = sources[i].enabled
                sources[i] = s
            } else {
                sources.append(s)
                added += 1
            }
        }
        save()
        return added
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
}

// ---------- HTTP ----------

struct SubHTTPResult {
    var code: Int
    var text: String
    var headers: [String: String]
    var data: Data
    var error: String?
}

enum SubHTTP {
    static func headerDict(_ json: String) -> [String: String] {
        let t = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("{"), let d = t.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        var h: [String: String] = [:]
        for (k, v) in o { h[k] = "\(v)" }
        return h
    }

    private static let throttleLock = NSLock()
    private static var lastRequest: [String: Date] = [:]

    private static func throttle(_ url: URL) {
        guard let host = url.host?.lowercased() else { return }
        let interval: TimeInterval = 1.2
        var wait: TimeInterval = 0
        throttleLock.lock()
        if let last = lastRequest[host] {
            let delta = Date().timeIntervalSince(last)
            if delta < interval { wait = interval - delta }
        }
        lastRequest[host] = Date().addingTimeInterval(wait)
        throttleLock.unlock()
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
    }

    static func fetch(_ url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil, timeout: TimeInterval = 20) -> SubHTTPResult? {
        guard let u = URL(string: url), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        throttle(u)
        var lastResult: SubHTTPResult?
        for attempt in 0..<2 {
            var req = URLRequest(url: u, timeoutInterval: timeout)
            req.httpMethod = method
            var h = headers
            if h.keys.first(where: { $0.lowercased() == "user-agent" }) == nil { h["User-Agent"] = SubText.userAgent }
            for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) }
            if let b = body { req.httpBody = b }
            var result: SubHTTPResult?
            let sem = DispatchSemaphore(value: 0)
            let task = SubHTTPInsecureSession.dataTask(with: req) { data, resp, error in
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                var hdrs: [String: String] = [:]
                if let rh = (resp as? HTTPURLResponse)?.allHeaderFields as? [String: Any] {
                    for (k, v) in rh { hdrs[k.lowercased()] = "\(v)" }
                }
                let raw = data ?? Data()
                result = SubHTTPResult(code: code, text: SubText.decode(raw), headers: hdrs, data: raw, error: error?.localizedDescription)
                sem.signal()
            }
            task.resume()
            if sem.wait(timeout: .now() + timeout + 5) == .timedOut {
                task.cancel()
                result = SubHTTPResult(code: 0, text: "", headers: [:], data: Data(), error: "请求超时")
            }
            lastResult = result
            let code = result?.code ?? 0
            if code >= 200 && code < 500 { break }
            if attempt == 0 { Thread.sleep(forTimeInterval: 1.0) }
        }
        return lastResult
    }
}

// ---------- JS 兼容层（JavaScriptCore） ----------

@objc protocol JSNodeExports: JSExport {
    func select(_ css: String) -> JSNode
    func size() -> Int
    func get(_ i: Int) -> JSNode
    func first() -> JSNode?
    func last() -> JSNode?
    func text() -> String
    func attr(_ name: String) -> String
    func html() -> String
    func outerHtml() -> String
    func hasAttr(_ name: String) -> Bool
}

final class JSNode: NSObject, JSNodeExports {
    let els: [Element]

    init(_ els: [Element]) { self.els = els }

    convenience init?(html: String) {
        guard let doc = try? SwiftSoup.parse(html) else { return nil }
        self.init([doc as Element])
    }

    func select(_ css: String) -> JSNode {
        var out: [Element] = []
        for e in els {
            if let s = try? e.select(css) { out += s.array() }
        }
        return JSNode(out)
    }

    func size() -> Int { els.count }

    func get(_ i: Int) -> JSNode { (i >= 0 && i < els.count) ? JSNode([els[i]]) : JSNode([]) }

    func first() -> JSNode? { els.first.map { JSNode([$0]) } }

    func last() -> JSNode? { els.last.map { JSNode([$0]) } }

    func text() -> String {
        els.map { (try? $0.text()) ?? "" }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    func attr(_ name: String) -> String {
        guard let e = els.first else { return "" }
        return (try? e.attr(name)) ?? ""
    }

    func html() -> String {
        guard let e = els.first else { return "" }
        return (try? e.html()) ?? ""
    }

    func outerHtml() -> String {
        guard let e = els.first else { return "" }
        return (try? e.outerHtml()) ?? ""
    }

    func hasAttr(_ name: String) -> Bool {
        guard let e = els.first else { return false }
        return e.hasAttr(name)
    }
}

enum SubCrypto {
    static func aesCBC(_ data: Data, key: String, iv: String, decrypt: Bool, padding: Bool) -> Data? {
        let k = Array(key.utf8)
        let ivb = Array(iv.utf8)
        guard k.count == kCCKeySizeAES128 || k.count == kCCKeySizeAES192 || k.count == kCCKeySizeAES256,
              ivb.count == kCCBlockSizeAES128, !data.isEmpty else { return nil }
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let outLen = out.count
        var numOut = 0
        let opts = CCOptions(padding ? kCCOptionPKCS7Padding : 0)
        let status: Int32 = out.withUnsafeMutableBytes { outBuf in
            data.withUnsafeBytes { dataBuf in
                key.withCString { keyPtr in
                    iv.withCString { ivPtr in
                        CCCrypt(
                            decrypt ? CCOperation(kCCDecrypt) : CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            opts,
                            keyPtr, k.count,
                            ivPtr,
                            dataBuf.baseAddress, data.count,
                            outBuf.baseAddress, outLen,
                            &numOut
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        out.removeSubrange(numOut..<out.count)
        return out
    }

    static func aesECB(_ data: Data, key: String, decrypt: Bool, padding: Bool) -> Data? {
        let k = Array(key.utf8)
        guard k.count == kCCKeySizeAES128 || k.count == kCCKeySizeAES192 || k.count == kCCKeySizeAES256, !data.isEmpty else { return nil }
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let outLen = out.count
        var numOut = 0
        let opts = CCOptions(kCCOptionECBMode) | CCOptions(padding ? kCCOptionPKCS7Padding : 0)
        let iv = Data(count: kCCBlockSizeAES128)
        let status: Int32 = out.withUnsafeMutableBytes { outBuf in
            data.withUnsafeBytes { dataBuf in
                key.withCString { keyPtr in
                    iv.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            decrypt ? CCOperation(kCCDecrypt) : CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            opts,
                            keyPtr, k.count,
                            ivPtr.baseAddress,
                            dataBuf.baseAddress, data.count,
                            outBuf.baseAddress, outLen,
                            &numOut
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        out.removeSubrange(numOut..<out.count)
        return out
    }
}

@objc protocol JSSymCryptoExports: JSExport {
    func decrypt(_ s: String) -> String
    func encrypt(_ s: String) -> String
}

final class JSSymCrypto: NSObject, JSSymCryptoExports {
    let transformation: String
    let key: String
    let iv: String

    init(transformation: String, key: String, iv: String) {
        self.transformation = transformation
        self.key = key
        self.iv = iv
    }

    private var usesPadding: Bool {
        let t = transformation.uppercased()
        return !t.contains("NOPADDING")
    }

    private var usesECB: Bool {
        transformation.uppercased().contains("ECB")
    }

    func decrypt(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
        guard let data = Data(base64Encoded: t) else { return "" }
        let out = usesECB
            ? SubCrypto.aesECB(data, key: key, decrypt: true, padding: usesPadding)
            : SubCrypto.aesCBC(data, key: key, iv: iv, decrypt: true, padding: usesPadding)
        guard let o = out else { return "" }
        return String(data: o, encoding: .utf8) ?? ""
    }

    func encrypt(_ s: String) -> String {
        guard let data = s.data(using: .utf8) else { return "" }
        let out = usesECB
            ? SubCrypto.aesECB(data, key: key, decrypt: false, padding: usesPadding)
            : SubCrypto.aesCBC(data, key: key, iv: iv, decrypt: false, padding: usesPadding)
        guard let o = out else { return "" }
        return o.base64EncodedString()
    }
}

@objc protocol JSResponseExports: JSExport {
    func body() -> String
    func code() -> Int
    func header(_ name: String) -> String
}

final class JSResponse: NSObject, JSResponseExports {
    let status: Int
    let text: String
    let headers: [String: String]

    init(status: Int, text: String, headers: [String: String]) {
        self.status = status
        self.text = text
        self.headers = headers
    }

    func body() -> String { text }
    func code() -> Int { status }
    func header(_ name: String) -> String { headers[name.lowercased()] ?? "" }
}

final class JSExecBox: NSObject {
    var message: String = ""
}

final class SubJS {
    let ctx: JSContext
    let source: SubSource
    let box = JSExecBox()
    var javaVars: [String: String] = [:]

    init(source: SubSource) {
        self.source = source
        self.ctx = JSContext()!
        ctx.exceptionHandler = { [box] _, exc in
            box.message = exc?.toString() ?? "js error"
        }
        setupGlobals()
        let lib = source.str("jsLib")
        if !lib.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = ctx.evaluateScript(lib)
        }
    }

    var lastError: String { box.message }

    private func setupGlobals() {
        let su = source.sourceUrl
        let headerDict = SubHTTP.headerDict(source.str("header"))
        let ctx = self.ctx

        // ---- java object ----
        let javaObj = JSValue(newObjectIn: ctx)!

        let connectBlock: @convention(block) (String, JSValue, JSValue) -> JSValue = { url, a2, a3 in
            var headers = headerDict
            if a2.isString, let hs = a2.toString(), !hs.isEmpty {
                for (k, v) in SubHTTP.headerDict(hs) { headers[k] = v }
            }
            var timeout: TimeInterval = 20
            if a3.isNumber {
                let n = a3.toDouble()
                if n > 0 { timeout = max(3, min(60, n / 1000.0)) }
            }
            if let r = SubHTTP.fetch(url, headers: headers, timeout: timeout) {
                return JSValue(object: JSResponse(status: r.code, text: r.text, headers: r.headers), in: ctx)
            }
            return JSValue(object: JSResponse(status: 0, text: "", headers: [:]), in: ctx)
        }
        javaObj.setObject(unsafeBitCast(connectBlock, to: AnyObject.self), forKeyedSubscript: "connect" as NSString)

        let logBlock: @convention(block) (JSValue) -> Void = { v in
            NSLog("[SubJS] %@", v.toString() ?? "")
        }
        javaObj.setObject(unsafeBitCast(logBlock, to: AnyObject.self), forKeyedSubscript: "log" as NSString)

        let ajaxBlock: @convention(block) (String, JSValue) -> String = { url, opts in
            var headers: [String: String] = [:]
            var method = "GET"
            var body: Data?
            if opts.isString, let hs = opts.toString(), !hs.isEmpty { headers = SubHTTP.headerDict(hs) }
            else if opts.isObject, let o = opts.toObject() as? [String: Any] {
                if let m = o["method"] as? String { method = m.uppercased() }
                if let hh = o["headers"] as? [String: Any] { for (k, v) in hh { headers[k] = "\(v)" } }
                if let b = o["body"] as? String { body = b.data(using: .utf8) }
                else if let b = o["body"] as? Data { body = b }
            }
            return SubHTTP.fetch(url, method: method, headers: headers, body: body)?.text ?? ""
        }
        javaObj.setObject(unsafeBitCast(ajaxBlock, to: AnyObject.self), forKeyedSubscript: "ajax" as NSString)

        let cryptoBlock: @convention(block) (String, String, JSValue) -> JSValue = { transformation, key, ivVal in
            let iv = ivVal.isString ? (ivVal.toString() ?? "") : ""
            return JSValue(object: JSSymCrypto(transformation: transformation, key: key, iv: iv), in: ctx)
        }
        javaObj.setObject(unsafeBitCast(cryptoBlock, to: AnyObject.self), forKeyedSubscript: "createSymmetricCrypto" as NSString)

        let b64DecBytesBlock: @convention(block) (String) -> String = { s in
            guard let d = Data(base64Encoded: s) else { return "" }
            let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            return String(data: d, encoding: .utf8) ?? String(data: d, encoding: String.Encoding(rawValue: gb)) ?? ""
        }
        javaObj.setObject(unsafeBitCast(b64DecBytesBlock, to: AnyObject.self), forKeyedSubscript: "base64Decode" as NSString)
        ctx.setObject(javaObj, forKeyedSubscript: "java" as NSString)

        // ---- source object ----
        let srcObj = JSValue(newObjectIn: ctx)!
        let getBlock: @convention(block) (String) -> String = { k in SubVars.shared.get(su, k) ?? "" }
        let putBlock: @convention(block) (String, JSValue) -> Void = { k, v in SubVars.shared.put(su, k, v.toString() ?? "") }
        let keyBlock: @convention(block) () -> String = { su }
        let variableBlock: @convention(block) () -> String = { "" }
        srcObj.setObject(unsafeBitCast(getBlock, to: AnyObject.self), forKeyedSubscript: "get" as NSString)
        srcObj.setObject(unsafeBitCast(putBlock, to: AnyObject.self), forKeyedSubscript: "put" as NSString)
        srcObj.setObject(unsafeBitCast(keyBlock, to: AnyObject.self), forKeyedSubscript: "getKey" as NSString)
        srcObj.setObject(unsafeBitCast(variableBlock, to: AnyObject.self), forKeyedSubscript: "getVariable" as NSString)
        ctx.setObject(srcObj, forKeyedSubscript: "source" as NSString)

        // ---- host helpers ----
        let parseBlock: @convention(block) (String) -> JSValue = { html in
            let node = JSNode(html: html) ?? JSNode([])
            return JSValue(object: node, in: ctx)
        }
        ctx.setObject(unsafeBitCast(parseBlock, to: AnyObject.self), forKeyedSubscript: "__jsoupParse" as NSString)

        let sleepBlock: @convention(block) (Double) -> Void = { ms in
            var t = ms / 1000.0
            if t > 6 { t = 6 }
            if t > 0 { Thread.sleep(forTimeInterval: t) }
        }
        ctx.setObject(unsafeBitCast(sleepBlock, to: AnyObject.self), forKeyedSubscript: "__sleep" as NSString)

        let bootstrap = #"""
        (function(){
          function ArrayList(){ this._a = []; }
          ArrayList.prototype.add = function(x){ this._a.push(x); return true; };
          ArrayList.prototype.size = function(){ return this._a.length; };
          ArrayList.prototype.get = function(i){ return this._a[i]; };
          ArrayList.prototype.isEmpty = function(){ return this._a.length === 0; };
          ArrayList.prototype.toArray = function(){ return this._a.slice(); };
          ArrayList.prototype.clear = function(){ this._a = []; };
          ArrayList.prototype.join = function(s){ return this._a.join(s); };
          var Arrays = { copyOf: function(a, n){ var r=[]; for (var i=0;i<n;i++) r.push(a[i]); return r; } };
          var Thread = { sleep: function(ms){ try { __sleep(Number(ms) || 0); } catch (e) {} } };
          var Jsoup = { parse: function(h){ return __jsoupParse(String(h == null ? '' : h)); } };
          var JavaString = function(v){ return String(v == null ? '' : v); };
          var Packages = {
            java: { util: { ArrayList: ArrayList, Arrays: Arrays }, lang: { Thread: Thread, String: JavaString } },
            org: { jsoup: { Jsoup: Jsoup } },
            javax: { crypto: {} }
          };
          globalThis.Packages = Packages;
          globalThis.JavaImporter = { 'java.util.ArrayList': ArrayList, 'java.lang.Thread': Thread, 'org.jsoup.Jsoup': Jsoup };
          function __toArray(v){
            try {
              if (v === null || v === undefined) return [];
              if (Array.isArray(v)) return v;
              if (typeof v.toArray === 'function') return v.toArray();
              if (typeof v.size === 'function' && typeof v.get === 'function') { var o=[]; for (var i=0;i<v.size();i++) o.push(v.get(i)); return o; }
              if (typeof v.length === 'number') { var a=[]; for (var j=0;j<v.length;j++) a.push(v[j]); return a; }
            } catch(e) {}
            return [];
          }
          globalThis.__toArray = __toArray;
          globalThis.__runRule = function(rule, node){
            var s = String(rule == null ? '' : rule).trim();
            if (!s) return '';
            var alts = s.split('||');
            for (var ai=0; ai<alts.length; ai++) {
              var alt = alts[ai].trim();
              if (!alt) continue;
              var segs = alt.split('@');
              var sel = segs[0] || '';
              var post = segs.length > 1 ? segs[1] : 'text';
              var css = sel, idx = 0;
              var m = null;
              if (sel.indexOf('class.') === 0) { css = '.' + sel.substring(6); }
              else if (sel.indexOf('id.') === 0) { css = '#' + sel.substring(3); }
              else if ((m = sel.match(/^tag\.([A-Za-z0-9_-]+)(?:\.(\d+))?$/)) !== null) { css = m[1]; idx = m[2] ? parseInt(m[2], 10) : 0; }
              var el = null;
              try {
                if (css === '') { el = node; }
                else {
                  var els = node.select(css);
                  if (!els || els.size() === 0) continue;
                  el = els.get(idx);
                }
              } catch(e) { continue; }
              if (!el) continue;
              var out = '';
              try {
                if (post === 'text' || post === 'textNodes' || post === 'textTrim' || post === 'ownText') out = el.text();
                else if (post === 'html') out = el.html();
                else if (post === 'outerHtml') out = el.outerHtml();
                else out = el.attr(post);
              } catch(e) { out = ''; }
              if (out) return out;
            }
            return '';
          };
        })();
        """#
        _ = ctx.evaluateScript(bootstrap)
    }

    func setGlobals(result: String, baseUrl: String, key: String = "", page: Int = 1) {
        ctx.setObject(result, forKeyedSubscript: "result" as NSString)
        ctx.setObject(baseUrl, forKeyedSubscript: "baseUrl" as NSString)
        ctx.setObject(key, forKeyedSubscript: "key" as NSString)
        ctx.setObject(page, forKeyedSubscript: "page" as NSString)
        ctx.setObject("", forKeyedSubscript: "redirectUrl" as NSString)
    }

    func valueToString(_ v: JSValue?) -> String {
        guard let v = v, !v.isUndefined, !v.isNull else { return "" }
        if let s = v.toString() { return s == "undefined" ? "" : s }
        return ""
    }

    func evalRaw(_ code: String) -> JSValue? {
        box.message = ""
        return ctx.evaluateScript(code)
    }

    func fieldRule(_ rule: String) -> String {
        let r = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.isEmpty { return "" }
        if r.hasPrefix("@js:") {
            let code = String(r.dropFirst(4))
            var v = ctx.evaluateScript("(function(){ try { result = __node; return (\(code)); } catch(e) { return undefined; } })()")
            if v == nil || v!.isUndefined {
                v = ctx.evaluateScript("(function(){ try { result = __node; \(code) } catch(e) { return undefined; } })()")
            }
            return valueToString(v)
        } else {
            let v = ctx.evaluateScript("(function(){ try { return __runRule(\(SubText.jsQuote(r)), __node); } catch(e) { return ''; } })()")
            return valueToString(v)
        }
    }

    func itemCount() -> Int {
        Int(ctx.evaluateScript("__itemsArr.length")?.toInt32() ?? 0)
    }

    func bindItem(_ i: Int) {
        _ = ctx.evaluateScript("__node = __itemsArr[\(i)]; result = __node;")
    }

    func itemsFromRule(_ rule: String, result: String, baseUrl: String, page: Int) -> Int {
        setGlobals(result: result, baseUrl: baseUrl, page: page)
        let r = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.hasPrefix("@js:") {
            let v = evalRaw(String(r.dropFirst(4)))
            ctx.setObject(v, forKeyedSubscript: "__ruleResult" as NSString)
            _ = ctx.evaluateScript("__itemsArr = __toArray(__ruleResult);")
            return itemCount()
        }
        // CSS 兜底：规则直接是 CSS 选择器
        if let doc = try? SwiftSoup.parse(result), let els = try? doc.select(r) {
            let arr = els.array()
            _ = ctx.evaluateScript("__itemsArr = [];")
            for e in arr {
                ctx.setObject(JSValue(object: JSNode([e]), in: ctx), forKeyedSubscript: "__tmpNode" as NSString)
                _ = ctx.evaluateScript("__itemsArr.push(__tmpNode);")
            }
        } else {
            _ = ctx.evaluateScript("__itemsArr = [];")
        }
        return itemCount()
    }

    func expandTemplate(_ tpl: String, baseUrl: String, key: String = "", page: Int = 1) -> String {
        setGlobals(result: "", baseUrl: baseUrl, key: key, page: page)
        var out = ""
        var idx = tpl.startIndex
        while let start = tpl.range(of: "{{", range: idx..<tpl.endIndex),
              let end = tpl.range(of: "}}", range: start.upperBound..<tpl.endIndex) {
            out += tpl[idx..<start.lowerBound]
            let expr = String(tpl[start.upperBound..<end.lowerBound])
            let v = ctx.evaluateScript("(function(){ try { return (\(expr)); } catch(e) { return ''; } })()")
            out += valueToString(v)
            idx = end.upperBound
        }
        out += tpl[idx...]
        return out
    }
}

// ---------- 订阅源解析 ----------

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
        let js = SubJS(source: source)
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
        let js = SubJS(source: source)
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
        guard let r = SubHTTP.fetch(urlPart, method: method, headers: headers, body: body) else {
            return ([], "网络请求失败（可能是限速或超时）")
        }
        if r.code == 0 {
            return ([], "网络错误：\(r.error ?? "未知错误")（可稍后重试）")
        }
        if r.code < 200 || r.code >= 400 {
            return ([], "站点返回 HTTP \(r.code)")
        }
        let items = parseArticles(html: r.text, baseUrl: urlPart, page: page)
        if items.isEmpty { return ([], "列表为空（HTTP \(r.code)，解析 0 条）") }
        return (items, nil)
    }

    func parseArticles(html: String, baseUrl: String, page: Int) -> [SubArticle] {
        let js = SubJS(source: source)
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

    static func origin(_ url: String) -> String {
        guard let u = URL(string: url), let s = u.scheme, let h = u.host else { return "" }
        return "\(s)://\(h)"
    }

    func content(for item: SubArticle, episode: Int) -> (html: String, eps: [Int], direct: String?) {
        let base = SubParser.defaultHeaders(source)
        var page = ""
        if !item.link.isEmpty, let r = SubHTTP.fetch(item.link, headers: base) { page = r.text }
        let js = SubJS(source: source)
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
            let js = SubJS(source: source)
            js.setGlobals(result: "", baseUrl: source.sourceUrl, key: keyword, page: page)
            js.ctx.setObject(sub, forKeyedSubscript: "sub" as NSString)
            url = js.valueToString(js.evalRaw(String(trimmed.dropFirst(4))))
        } else {
            let js = SubJS(source: source)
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

struct SubscriptionRootView: View {
    @ObservedObject var store = SubStore.shared
    @State private var showImport = false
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
            }
            .listStyle(.insetGrouped)
            .navigationTitle("订阅源")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("导入") { showImport = true }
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

struct SubRemoteImage: View {
    let url: String
    var decodeJS: String = ""
    var headers: [String: String] = [:]
    var xorKey: Int = 0
    @State private var img: UIImage?
    @State private var loadedURL = ""

    var body: some View {
        Group {
            if let img = img {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                ZStack { Color.gray.opacity(0.25); Image(systemName: "photo") .foregroundColor(.secondary) }
            }
        }
        .onAppear { load() }
        .onChange(of: url) { _ in load() }
    }

    private func load() {
        guard !url.isEmpty, url != loadedURL else { return }
        loadedURL = url
        img = nil
        let target = url
        SubCover.load(url: url, decodeJS: decodeJS, headers: headers, xorKey: xorKey) { image in
            if loadedURL == target { self.img = image }
        }
    }
}

enum SubCover {
    static func keyIV(_ js: String) -> (String, String)? {
        guard js.contains("AES/CBC") else { return nil }
        let ns = js as NSString
        for pattern in ["[\"']([0-9a-fA-F]{16})[\"']", "[\"']([^\"']{16})[\"']"] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let ms = re.matches(in: js, range: NSRange(location: 0, length: ns.length))
            if ms.count >= 2 { return (ns.substring(with: ms[0].range(at: 1)), ns.substring(with: ms[1].range(at: 1))) }
        }
        return nil
    }

    static func load(url: String, decodeJS: String, headers: [String: String], xorKey: Int = 0, completion: @escaping (UIImage?) -> Void) {
        if url.hasPrefix("data:") {
            var b64 = url
            if let r = url.range(of: ",") { b64 = String(url[r.upperBound...]) }
            let im = Data(base64Encoded: b64, options: .ignoreUnknownCharacters).flatMap { UIImage(data: $0) }
            DispatchQueue.main.async { completion(im) }
            return
        }
        guard let u = URL(string: url) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        var req = URLRequest(url: u, timeoutInterval: 20)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        func process(_ rawData: Data) -> UIImage? {
            var imgData = rawData
            if xorKey > 0 { imgData = Data(imgData.map { UInt8(Int($0) ^ xorKey) }) }
            if let (k, iv) = keyIV(decodeJS),
               let dec = SubCrypto.aesCBC(rawData, key: k, iv: iv, decrypt: true, padding: true)
                    ?? SubCrypto.aesCBC(rawData, key: k, iv: iv, decrypt: true, padding: false) {
                if UIImage(data: dec) != nil {
                    imgData = dec
                } else if let txt = String(data: dec, encoding: .utf8),
                          let b = Data(base64Encoded: txt.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    imgData = b
                } else {
                    imgData = dec
                }
            }
            if let img = UIImage(data: imgData) { return img }
            if req.value(forHTTPHeaderField: "X-Img-Decrypt") == "f91" {
                if let dec = F91Decrypt.decrypt(rawData) { return UIImage(data: dec) }
            }
            return nil
        }
        SubHTTPInsecureSession.dataTask(with: req) { data, _, _ in
            guard let data = data, !data.isEmpty else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            if let img = process(data) {
                DispatchQueue.main.async { completion(img) }
                return
            }
            // 二次尝试：强制 HTTP/1.1 通道（绕过 h2 服务端错误）
            HTTP1Fetcher.shared.fetch(req) { _, d2, _ in
                let img = d2.isEmpty ? nil : process(d2)
                DispatchQueue.main.async { completion(img) }
            }
        }.resume()
    }
}

struct SubImportView: View {
    @Environment(\.presentationMode) var pm
    @ObservedObject var store = SubStore.shared
    @State private var urlText = ""
    @State private var message = ""
    @State private var found: [SubSource] = []
    @State private var loading = false

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("订阅源地址（JSON 链接）")) {
                    TextField("https://...", text: $urlText)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .keyboardType(.URL)
                    Button(loading ? "获取中…" : "从网址读取") { fetchURL() }.disabled(loading || urlText.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("从剪贴板读取") { importClipboard() }
                }
                if !message.isEmpty {
                    Section { Text(message).font(.caption).foregroundColor(.secondary) }
                }
                if !found.isEmpty {
                    Section(header: Text("解析到 \(found.count) 个订阅源")) {
                        ForEach(found) { s in
                            VStack(alignment: .leading) {
                                Text(s.sourceName)
                                Text(s.sourceUrl).font(.caption).foregroundColor(.secondary)
                            }
                        }
                        Button("确认导入") {
                            let n = store.add(found)
                            message = "已导入 \(n) 个新订阅源（共 \(store.sources.count) 个）"
                            found = []
                        }
                    }
                }
            }
            .navigationTitle("导入订阅源")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("关闭") { pm.wrappedValue.dismiss() } }
            }
        }
    }

    private func fetchURL() {
        let u = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let r = SubHTTP.fetch(u)
            DispatchQueue.main.async {
                self.loading = false
                if let r = r, r.code >= 200, r.code < 400 {
                    self.parse(r.text)
                } else {
                    self.message = "读取失败（HTTP \(r?.code ?? 0)）"
                }
            }
        }
    }

    private func importClipboard() {
        let t = (UIPasteboard.general.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("http://") || t.hasPrefix("https://") {
            urlText = t
            fetchURL()
        } else {
            parse(t)
        }
    }

    private func parse(_ text: String) {
        let list = SubImporter.parse(data: text.data(using: .utf8) ?? Data())
        if list.isEmpty {
            message = "没有解析到订阅源（需要 Legado 订阅源 JSON）"
            found = []
        } else {
            found = list
            message = "解析成功，确认后导入"
        }
    }
}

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
    @State private var searchText = ""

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
                            Button(ch.title) { model.select(ch) }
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
                            Button(sub.title) { model.selectSub(idx) }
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
            if model.loading && model.items.isEmpty {
                Spacer(); ProgressView("加载中…"); Spacer()
            } else if model.items.isEmpty {
                Spacer(); Text(model.error.isEmpty ? "暂无内容" : model.error).foregroundColor(.secondary); Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(model.items) { item in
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
            }
        }
        .navigationTitle(SubText.noEmoji(source.sourceName))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.start(source) }
    }
}

struct SubPlayRequest: Identifiable {
    let id = UUID()
    let episode: Int
    let baseHTML: String
    let eps: [Int]
}

struct SubDetailView: View {
    let source: SubSource
    let item: SubArticle
    @ObservedObject private var fav = SubFavStore.shared
    @State private var eps: [Int] = [1]
    @State private var contentHTML: String = ""
    @State private var loading = false
    @State private var message = ""
    @State private var playReq: SubPlayRequest?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                GeometryReader { g in
                    SubRemoteImage(url: item.image, decodeJS: source.str("coverDecodeJs"), headers: SubParser.defaultHeaders(source), xorKey: Int(source.str("coverXor")) ?? 0)
                        .frame(width: g.size.width, height: 260).clipped()
                }.frame(height: 260)
                Text(item.title).font(.title3).bold()
                if !item.pubDate.isEmpty { Text(item.pubDate).font(.caption).foregroundColor(.secondary) }
                if !item.desc.isEmpty { Text(item.desc).font(.footnote).foregroundColor(.secondary) }
                HStack(spacing: 12) {
                    Button {
                        request(1)
                    } label: {
                        Label("开始播放", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(loading)
                    Button {
                        fav.toggle(item: item, source: source)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: fav.isFav(link: item.link, sourceUrl: source.sourceUrl) ? "star.fill" : "star")
                                .foregroundColor(fav.isFav(link: item.link, sourceUrl: source.sourceUrl) ? Color.yellow : Color.secondary)
                            Text(fav.isFav(link: item.link, sourceUrl: source.sourceUrl) ? "已收藏" : "未收藏")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.gray.opacity(0.15))
                        .cornerRadius(8)
                    }
                    .buttonStyle(.plain)
                }
                if loading { ProgressView("解析剧集…") }
                if !message.isEmpty { Text(message).font(.caption).foregroundColor(.secondary) }
                if eps.count > 1 {
                    Text("剧集").font(.headline)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 64))], spacing: 8) {
                        ForEach(eps, id: \.self) { n in
                            Button("第\(n)集") { request(n) }
                                .font(.footnote)
                                .padding(.horizontal, 8).padding(.vertical, 6)
                                .background(Color.gray.opacity(0.2)).cornerRadius(8)
                        }
                    }
                }
            }.padding()
        }
        .navigationTitle(item.title)
        .onAppear { loadContent() }
        .fullScreenCover(item: $playReq) { req in
            SubPlayerScreen(source: source, item: item, episode: req.episode, baseHTML: req.baseHTML, eps: req.eps)
        }
    }

    private func loadContent() {
        guard contentHTML.isEmpty, !loading else { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let c = SubParser(source).content(for: item, episode: 1)
            DispatchQueue.main.async {
                self.contentHTML = c.html
                self.eps = c.eps
                self.loading = false
                if c.html.isEmpty { self.message = "内容解析为空" }
            }
        }
    }

    private func request(_ n: Int) {
        if contentHTML.isEmpty { loadContent(); return }
        playReq = SubPlayRequest(episode: n, baseHTML: contentHTML, eps: eps.isEmpty ? [1] : eps)
    }
}

// ---------- 播放器（AVPlayer + WKWebView 嗅探 m3u8） ----------

final class SubPlayerModel: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
    let player = AVPlayer()
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var playing = false
    @Published var message = "正在解析播放地址…"
    @Published var webView: WKWebView?
    @Published var ready = false
    @Published var isVertical = false
    @Published var buffered: Double = 0
    @Published var buffering = false
    @Published var speedText = ""

    private var timeObserver: Any?
    private var boostOn = false
    private var headers: [String: String] = [:]
    private var loadedURL = ""
    private var endObserver: NSObjectProtocol?
    private var timeoutWork: DispatchWorkItem?
    private var statusObs: NSKeyValueObservation?
    private var relay: SubRelayServer?
    private var keepObs: NSKeyValueObservation?
    private var speedTimer: Timer?
    private var lastRelayBytes = 0
    private var lastSpeedTime = Date()
    private var resolvedIPs: [String] = []
    private var originalHost = ""
    private var originalPath = ""
    private var altCandidates: [(String, [String: String])] = []
    private var altIndex = 0

    override init() {
        super.init()
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] t in
            guard let self = self else { return }
            let s = t.seconds
            if s.isFinite && s >= 0 { self.position = s }
            if let d = self.player.currentItem?.duration.seconds, d.isFinite && d > 0 { self.duration = d }
            if let rs = self.player.currentItem?.loadedTimeRanges, let tr = rs.last?.timeRangeValue {
                let end = tr.start.seconds + tr.duration.seconds
                if end.isFinite && end >= 0 { self.buffered = end }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
        ) { [weak self] _ in
            self?.playing = false
            self?.player.pause()
        }
    }

    deinit {
        if let o = timeObserver { player.removeTimeObserver(o) }
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        timeoutWork?.cancel()
    }

    private func resetForNewItem() {
        stopWeb()
        timeoutWork?.cancel()
        timeoutWork = nil
        statusObs?.invalidate()
        statusObs = nil
        loadedURL = ""
        boostOn = false
        ready = false
        isVertical = false
        buffered = 0
        buffering = false
        relay?.stop()
        relay = nil
        speedTimer?.invalidate()
        speedTimer = nil
        keepObs?.invalidate()
        keepObs = nil
        resolvedIPs = []
        originalHost = ""
        originalPath = ""
        player.pause()
        player.replaceCurrentItem(with: nil)
        position = 0
        duration = 0
        playing = false
    }

    private func cleanURL(_ u: String) -> String {
        var s = u.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: #"\u0026"#, with: "&")
        s = s.replacingOccurrences(of: #"\/"#, with: "/")
        s = s.replacingOccurrences(of: "&amp;", with: "&")
        return s
    }

    func playDirect(url: String, headers: [String: String]) {
        self.headers = headers
        resetForNewItem()
        beginPlay(url: url)
    }

    private func beginPlay(url: String) {
        let s = cleanURL(url)
        guard loadedURL != s else { return }
        loadedURL = s
        timeoutWork?.cancel()
        timeoutWork = nil
        relay?.stop()
        relay = nil
        resolvedIPs = []
        originalHost = ""
        originalPath = ""
        ready = false
        guard let u = URL(string: s) else {
            message = "播放地址无效"
            return
        }
        startItem(u, hdrs: headers)
        stopWeb()
        guard let host = u.host, host.contains("."), !isIP(host) else { return }
        originalHost = host
        originalPath = u.path + (u.query.map { "?" + $0 } ?? "")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ips = SubDoH.resolve(host)
            DispatchQueue.main.async {
                guard let self = self, self.loadedURL == s else { return }
                self.resolvedIPs = ips
                if self.player.currentItem?.status == .failed || self.player.currentItem == nil { self.startRelayPlay() }
            }
        }
    }

    private func isIP(_ host: String) -> Bool {
        return host.range(of: "^[0-9.]+$", options: .regularExpression) != nil
    }

    private func startItem(_ u: URL, hdrs: [String: String]) {
        resolveQuality(u, hdrs: hdrs) { [weak self] finalURL in
            self?.attachItem(finalURL, hdrs: hdrs)
        }
    }

    private func resolveQuality(_ u: URL, hdrs: [String: String], _ done: @escaping (URL) -> Void) {
        guard u.absoluteString.lowercased().contains(".m3u8") else { done(u); return }
        var req = URLRequest(url: u, timeoutInterval: 10)
        for (k, v) in hdrs { req.setValue(v, forHTTPHeaderField: k) }
        SubHTTPInsecureSession.dataTask(with: req) { data, _, _ in
            var out = u
            if let d = data, let t = String(data: d, encoding: .utf8), t.contains("#EXT-X-STREAM-INF") {
                var bestBW = -1
                let lines = t.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                for i in 0..<lines.count where lines[i].hasPrefix("#EXT-X-STREAM-INF") {
                    let line = lines[i]
                    var bw = 0
                    if let r = line.range(of: "BANDWIDTH=") {
                        bw = Int(line[r.upperBound...].prefix(while: { $0.isNumber })) ?? 0
                    }
                    var j = i + 1
                    while j < lines.count && lines[j].isEmpty { j += 1 }
                    if j < lines.count && !lines[j].hasPrefix("#") && bw > bestBW {
                        if let nu = URL(string: lines[j], relativeTo: u) { bestBW = bw; out = nu }
                    }
                }
            }
            DispatchQueue.main.async { done(out) }
        }.resume()
    }

    private func attachItem(_ u: URL, hdrs: [String: String]) {
        let opts: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": hdrs]
        let item = AVPlayerItem(asset: AVURLAsset(url: u, options: opts))
        player.replaceCurrentItem(with: item)
        playing = false
        ready = false
        buffering = false
        buffered = 0
        message = ""
        keepObs = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] it, _ in
            DispatchQueue.main.async {
                guard let self = self, self.ready else { return }
                self.buffering = !it.isPlaybackLikelyToKeepUp
            }
        }
        statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if it.status == .failed {
                    if self.relay == nil { self.startRelayPlay() }
                    if self.relay == nil {
                        self.playing = false
                        self.message = "播放失败：" + (it.error?.localizedDescription ?? "未知错误")
                    }
                } else if it.status == .readyToPlay {
                    self.ready = true
                    self.message = ""
                    let sz = it.presentationSize
                    if sz.width > 0 && sz.height > 0 { self.isVertical = sz.height > sz.width }
                }
            }
        }
    }

    private func startRelayPlay() {
        guard relay == nil, !resolvedIPs.isEmpty else { return }
        let r = SubRelayServer()
        relay = r
        lastRelayBytes = 0
        lastSpeedTime = Date()
        speedTimer?.invalidate()
        speedTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let t = self.relay?.totalBytes() ?? 0
            let now = Date()
            let dt = now.timeIntervalSince(self.lastSpeedTime)
            if dt > 0 && t > self.lastRelayBytes {
                let kbps = Double(t - self.lastRelayBytes) / dt / 1024.0
                self.speedText = String(format: "%.0f KB/s", kbps)
                self.lastRelayBytes = t
                self.lastSpeedTime = now
            }
        }
        r.start(host: originalHost, ips: resolvedIPs, headers: headers, { [weak self] port in
            guard let self = self else { return }
            if let u = URL(string: "http://127.0.0.1:\(port)/h/\(self.originalHost)\(self.originalPath)") {
                self.startItem(u, hdrs: self.headers)
            }
        }, onFailed: { [weak self] in
            DispatchQueue.main.async { self?.message = "播放失败：CDN 中转启动失败" }
        })
    }

    func start(html: String, base: URL?, headers: [String: String]) {
        self.headers = headers
        resetForNewItem()
        message = "正在解析播放地址…"
        let cfg = WKWebViewConfiguration()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let ucc = WKUserContentController()
        ucc.add(self, name: "subsniff")
        let hook = #"""
        (function(){
          var sent = {};
          function send(u){
            try{
              if(!u) return;
              u = String(u);
              if (u.indexOf('m3u8') < 0) return;
              if (sent[u]) return;
              sent[u] = 1;
              window.webkit.messageHandlers.subsniff.postMessage(u);
            }catch(e){}
          }
          function postErr(e){
            try{ window.webkit.messageHandlers.subsniff.postMessage('__ERR:' + String(e)); }catch(x){}
          }
          function norm(t){
            try{ return String(t).replace(/\\u0026/g, '&').replace(/\\\//g, '/'); }catch(e){ return String(t); }
          }
          function scan(t){
            try{
              var s = norm(t);
              var re = /https?:\/\/[^"'\s<>]+?\.m3u8[^"'\s<>]*/g, m;
              while((m = re.exec(s)) !== null){ send(m[0]); }
            }catch(e){}
          }
          window.addEventListener('error', function(e){ postErr(e.message || e.type); });
          window.addEventListener('unhandledrejection', function(e){ postErr(e.reason); });
          var of = window.fetch;
          if (of) {
            window.fetch = function(){
              var self = this, args = arguments;
              return of.apply(self, args).then(function(resp){
                try{ resp.clone().text().then(scan); }catch(e){}
                return resp;
              });
            };
          }
          var xo = XMLHttpRequest.prototype.open, xs = XMLHttpRequest.prototype.send;
          XMLHttpRequest.prototype.open = function(m, u){ this.__u = u; return xo.apply(this, arguments); };
          XMLHttpRequest.prototype.send = function(){
            try{ this.addEventListener('load', function(){ scan(this.responseText); }); }catch(e){}
            return xs.apply(this, arguments);
          };
          var __Hls;
          try {
            Object.defineProperty(window, 'Hls', {
              configurable: true,
              get: function(){ return __Hls; },
              set: function(v){
                try {
                  if (v && v.prototype && !v.prototype.__subHooked) {
                    var orig = v.prototype.loadSource;
                    v.prototype.loadSource = function(src){
                      send(src);
                      return orig.apply(this, arguments);
                    };
                    v.prototype.__subHooked = true;
                  }
                } catch(e){}
                __Hls = v;
              }
            });
          } catch(e) {}
          function poll(){
            try{
              var v = document.querySelector('video');
              if (v && v.src && String(v.src).indexOf('m3u8') >= 0) send(v.src);
              var ss = document.querySelectorAll('video source');
              for (var i = 0; i < ss.length; i++) { if (ss[i].src) send(ss[i].src); }
              var es = performance.getEntriesByType('resource') || [];
              for (var j = 0; j < es.length; j++) {
                var n = es[j].name;
                if (n && String(n).indexOf('m3u8') >= 0) send(n);
              }
            }catch(e){}
            setTimeout(poll, 400);
          }
          setTimeout(poll, 300);
          var clickedPlay = false;
          function clickPlay(){
            try{
              if (clickedPlay || Object.keys(sent).length > 0) return;
              var sels = ['#play', '.play-btn', '.play', '#cover', '#player-play', '[data-play]'];
              for (var ci = 0; ci < sels.length; ci++) {
                var el = document.querySelector(sels[ci]);
                if (el) { el.click(); clickedPlay = true; return; }
              }
            }catch(e){}
          }
          setTimeout(clickPlay, 700);
          setTimeout(clickPlay, 1800);
          setTimeout(clickPlay, 3500);
          setTimeout(clickPlay, 6000);
        })();
        """#
        ucc.addUserScript(WKUserScript(source: hook, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        cfg.userContentController = ucc
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: cfg)
        wv.navigationDelegate = self
        self.webView = wv
        wv.loadHTMLString(html, baseURL: base)
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.player.currentItem == nil, self.webView != nil else { return }
            self.message = "解析超时：页面没有给出播放地址"
        }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if player.currentItem == nil { message = "页面加载失败：" + error.localizedDescription }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if player.currentItem == nil { message = "页面加载失败：" + error.localizedDescription }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "subsniff", let s = message.body as? String, !s.isEmpty else { return }
        if s.hasPrefix("__ERR:") {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.player.currentItem == nil else { return }
                self.message = "页面脚本报错：" + String(s.dropFirst(6).prefix(80))
            }
            return
        }
        DispatchQueue.main.async { [weak self] in self?.beginPlay(url: s) }
    }

    private func stopWeb() {
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "subsniff")
        webView?.navigationDelegate = nil
        webView = nil
    }

    func toggle() {
        if player.rate == 0 { player.play(); playing = true }
        else { player.pause(); playing = false }
    }

    func boost(_ on: Bool) {
        if on {
            if player.rate > 0 { boostOn = true; player.rate = 2.0 }
        } else if boostOn {
            boostOn = false
            if player.currentItem != nil && playing { player.rate = 1.0 }
        }
    }

    func seek(_ t: Double) {
        let ct = CMTime(seconds: max(0, t), preferredTimescale: 600)
        player.seek(to: ct, toleranceBefore: .zero, toleranceAfter: .zero)
        position = t
    }

    func stop() {
        timeoutWork?.cancel()
        timeoutWork = nil
        statusObs?.invalidate()
        statusObs = nil
        keepObs?.invalidate()
        keepObs = nil
        speedTimer?.invalidate()
        speedTimer = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        relay?.stop()
        relay = nil
        stopWeb()
        if let o = timeObserver {
            player.removeTimeObserver(o)
            timeObserver = nil
        }
    }
}

struct SubVideoView: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> SubPlayerLayerView {
        let v = SubPlayerLayerView()
        v.backgroundColor = .black
        v.playerLayer?.player = player
        v.playerLayer?.videoGravity = .resizeAspect
        return v
    }
    func updateUIView(_ uiView: SubPlayerLayerView, context: Context) { uiView.playerLayer?.player = player }
}

final class SubPlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
}

struct SubSniffHost: UIViewRepresentable {
    let webView: WKWebView?
    func makeUIView(context: Context) -> UIView { let v = UIView(); v.isUserInteractionEnabled = false; return v }
    func updateUIView(_ uiView: UIView, context: Context) {
        if let w = webView {
            if w.superview !== uiView {
                uiView.addSubview(w)
                w.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            }
        } else if !uiView.subviews.isEmpty {
            uiView.subviews.forEach { $0.removeFromSuperview() }
        }
    }
}

struct SubLoadingGradient: View {
    @State private var on = false

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule()
                    .fill(LinearGradient(colors: [.white.opacity(0.0), .white.opacity(0.85), .white.opacity(0.0)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: 70)
                    .offset(x: on ? 65 : -65)
            }
            .frame(width: 200, height: 6)
            .clipped()
            Text("正在加载视频…").font(.footnote).foregroundColor(.white.opacity(0.7))
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) { on = true }
        }
    }
}

struct SubPlayerScreen: View {
    let source: SubSource
    let item: SubArticle
    @State var episode: Int
    let baseHTML: String
    let eps: [Int]

    @StateObject private var model = SubPlayerModel()
    @Environment(\.presentationMode) var pm
    @State private var dragging = false
    @State private var dragValue = 0.0
    @State private var hint = ""
    @State private var hintWork: DispatchWorkItem?
    @State private var landscape = false
    @State private var showControls = true
    @State private var hideWork: DispatchWorkItem?
    @State private var seekBase: Double = -1
    @State private var seekPreview = ""

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                videoArea(geo)
                if showControls {
                    VStack(spacing: 0) {
                        topBar
                        Spacer()
                        bottomBar
                    }
                }
                if !model.ready || model.buffering {
                    VStack(spacing: 6) {
                        if !model.speedText.isEmpty {
                            Text(model.speedText).font(.caption).foregroundColor(.white.opacity(0.8))
                        }
                        Text(model.ready ? "正在缓冲…" : "正在加载视频…").font(.footnote).foregroundColor(.white.opacity(0.85))
                    }
                }
                if model.ready { centerButton }
                if !hint.isEmpty { Text(hint).foregroundColor(.yellow).font(.caption) }
                if !seekPreview.isEmpty { Text(seekPreview).foregroundColor(.white).font(.headline) }
                SubSniffHost(webView: model.webView).frame(width: 1, height: 1).opacity(0.01).allowsHitTesting(false)
            }
        }
        .onAppear { startEpisode(episode) }
        .onChange(of: model.ready) { r in
            if r { scheduleHide() } else { hideWork?.cancel(); withAnimation(.easeInOut(duration: 0.15)) { showControls = true } }
        }
        .onDisappear {
            hideWork?.cancel()
            model.stop()
            if landscape { SubOrientation.set(.portrait) }
        }
    }

    private func videoArea(_ geo: GeometryProxy) -> some View {
        let full = landscape || model.isVertical
        return SubVideoView(player: model.player)
            .frame(width: geo.size.width, height: full ? geo.size.height : 220)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { model.toggle() }
            .onTapGesture(count: 1) { singleTap() }
            .simultaneousGesture(
                DragGesture(minimumDistance: 25)
                    .onChanged { v in
                        guard abs(v.translation.width) > abs(v.translation.height) else { return }
                        if seekBase < 0 { seekBase = model.position }
                        let target = seekBase + Double(v.translation.width) / 8.0
                        seekPreview = "快进到 " + SubTime.fmt(max(0, min(target, max(model.duration, 0.1))))
                    }
                    .onEnded { v in
                        if seekBase >= 0 {
                            let target = seekBase + Double(v.translation.width) / 8.0
                            model.seek(max(0, min(target, max(model.duration, 0.1))))
                        }
                        seekBase = -1
                        seekPreview = ""
                    }
            )
    }

    private func singleTap() {
        if showControls && model.ready {
            hideWork?.cancel()
            withAnimation(.easeInOut(duration: 0.25)) { showControls = false }
        } else {
            scheduleHide()
        }
    }

    private func scheduleHide() {
        hideWork?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { showControls = true }
        let w = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.35)) { self.showControls = false }
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: w)
    }

    private func barButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .foregroundColor(.white)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var topBar: some View {
        HStack(spacing: 2) {
            barButton("关闭") { close() }
            Spacer()
            Text("第\(episode)集").foregroundColor(.white).font(.headline)
            Spacer()
            barButton(landscape ? "竖屏" : "横屏") { toggleOrientation() }
            barButton("下一集") { nextEpisode() }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.25))
        .contentShape(Rectangle())
        .onTapGesture { }
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.22))
                    Capsule().fill(Color.green.opacity(0.5))
                        .frame(width: g.size.width * ratio(model.buffered, model.duration))
                    Capsule().fill(Color.red.opacity(0.95))
                        .frame(width: g.size.width * ratio(dragging ? dragValue : model.position, model.duration))
                }
                .frame(height: 5)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            dragging = true
                            let r = max(0, min(1, v.location.x / max(g.size.width, 1)))
                            dragValue = r * max(model.duration, 0.1)
                        }
                        .onEnded { _ in
                            dragging = false
                            model.seek(dragValue)
                        }
                )
            }
            .frame(height: 22)
            HStack {
                Text(SubTime.fmt(dragging ? dragValue : model.position)).font(.caption).foregroundColor(.white)
                Spacer()
                Text(SubTime.fmt(model.duration)).font(.caption).foregroundColor(.white)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.25))
        .contentShape(Rectangle())
        .onTapGesture { }
    }

    private var centerButton: some View {
        Button { model.toggle() } label: {
            Image(systemName: model.playing ? "pause.circle.fill" : "play.circle.fill")
                .font(.system(size: 56))
                .foregroundColor(.white.opacity(0.85))
                .contentShape(Rectangle())
        }
        .opacity((!showControls && model.playing) ? 0 : 1)
        .allowsHitTesting(showControls || !model.playing)
    }

    private func ratio(_ t: Double, _ d: Double) -> CGFloat {
        guard d > 0, t > 0 else { return 0 }
        return CGFloat(min(max(t / d, 0), 1))
    }

    private func close() {
        model.stop()
        if landscape { SubOrientation.set(.portrait) }
        pm.wrappedValue.dismiss()
    }

    private func startEpisode(_ ep: Int) {
        let headers = SubParser.defaultHeaders(source)
        let html = SubParser.applyEpisode(baseHTML, episode: ep)
        model.message = "正在解析播放地址…"
        DispatchQueue.global(qos: .userInitiated).async {
            let direct = SubParser.directPlayback(html: html, episode: ep, headers: headers)
            DispatchQueue.main.async {
                if let d = direct, !d.isEmpty {
                    model.playDirect(url: d, headers: headers)
                } else {
                    model.start(html: html, base: URL(string: item.link), headers: headers)
                }
            }
        }
    }

    private func showHint(_ s: String) {
        hint = s
        hintWork?.cancel()
        let w = DispatchWorkItem { self.hint = "" }
        hintWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: w)
    }

    private func nextEpisode() {
        let sorted = eps.sorted()
        if let idx = sorted.firstIndex(of: episode), idx + 1 < sorted.count {
            let ne = sorted[idx + 1]
            episode = ne
            hint = ""
            startEpisode(ne)
        } else {
            showHint("已经是最后一集")
        }
    }

    private func toggleOrientation() {
        landscape.toggle()
        if landscape {
            SubOrientation.set(.landscapeRight)
        } else {
            SubOrientation.set(.portrait)
        }
        scheduleHide()
    }
}

enum SubOrientation {
    static func set(_ o: UIInterfaceOrientation) {
        if #available(iOS 16.0, *) {
            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                let m: UIInterfaceOrientationMask = o == .portrait ? .portrait : .landscapeRight
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: m), errorHandler: nil)
            }
        } else {
            UIDevice.current.setValue(o.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }
}
enum SubDoH {
    static func resolve(_ host: String) -> [String] {
        let servers = ["https://doh.pub/dns-query?name=\(host)&type=A", "https://dns.alidns.com/resolve?name=\(host)&type=A"]
        for srv in servers {
            guard let r = SubHTTP.fetch(srv, headers: ["Accept": "application/dns-json"], timeout: 8),
                  let d = r.text.data(using: .utf8),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let ans = j["Answer"] as? [[String: Any]] else { continue }
            var ips: [String] = []
            for a in ans {
                if let t = a["type"] as? Int, t == 1, let ip = a["data"] as? String, !ips.contains(ip) { ips.append(ip) }
            }
            if !ips.isEmpty { return ips }
        }
        return []
    }
}

enum SubTime {
    static func fmt(_ t: Double) -> String {
        if !t.isFinite || t < 0 { return "0:00" }
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - 兼容：订阅源导入用到的旧类型名
final class SubSourceCache {
    static let shared = SubSourceCache()
    private var cache: [String: [String: Any]] = [:]
    private let lock = NSLock()

    func dict(_ url: String, _ raw: String) -> [String: Any] {
        lock.lock()
        if let d = cache[url] {
            lock.unlock()
            return d
        }
        lock.unlock()
        guard let data = raw.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        lock.lock()
        cache[url] = o
        lock.unlock()
        return o
    }
}

final class SubRelayServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "sub.relay")
    private let byteLock = NSLock()
    private var bytes = 0

    func totalBytes() -> Int {
        byteLock.lock()
        defer { byteLock.unlock() }
        return bytes
    }
    private var host = ""
    private var ips: [String] = []
    private var headers: [String: String] = [:]
    private var ipIdx = 0

    func start(host: String, ips: [String], headers: [String: String], _ ready: @escaping (UInt16) -> Void, onFailed: @escaping () -> Void) {
        self.host = host
        self.ips = ips
        self.headers = headers
        do {
            let l = try NWListener(using: .tcp)
            l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
            l.stateUpdateHandler = { [weak l] st in
                guard case .ready = st, let p = l?.port?.rawValue else { return }
                DispatchQueue.main.async { ready(p) }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            DispatchQueue.main.async { onFailed() }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self = self, let data = data, let head = String(data: data, encoding: .utf8) else { conn.cancel(); return }
            guard let first = head.components(separatedBy: "\r\n").first else { conn.cancel(); return }
            let parts = first.components(separatedBy: " ")
            guard parts.count >= 2, let r = parts[1].range(of: "/h/") else { conn.cancel(); return }
            let rest = String(parts[1][r.upperBound...])
            guard let slash = rest.firstIndex(of: "/") else { conn.cancel(); return }
            self.fetch(host: String(rest[..<slash]), path: String(rest[slash...]), conn: conn)
        }
    }

    private func fetch(host: String, path: String, conn: NWConnection) {
        guard !ips.isEmpty else { conn.cancel(); return }
        let ip = ips[ipIdx % ips.count]
        guard let u = URL(string: "http://\(ip)\(path)") else { conn.cancel(); return }
        var req = URLRequest(url: u, timeoutInterval: 20)
        req.setValue(host, forHTTPHeaderField: "Host")
        for (k, v) in headers where k.lowercased() != "host" { req.setValue(v, forHTTPHeaderField: k) }
        SubHTTPInsecureSession.dataTask(with: req) { [weak self] data, resp, _ in
            guard let self = self else { conn.cancel(); return }
            guard let data = data, let http = resp as? HTTPURLResponse else {
                self.ipIdx += 1
                self.fetch(host: host, path: path, conn: conn)
                return
            }
            self.byteLock.lock()
            self.bytes += data.count
            self.byteLock.unlock()
            let ct = http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
            let head = "HTTP/1.1 \(http.statusCode) OK\r\nContent-Type: \(ct)\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
            var out = Data(head.utf8)
            out.append(data)
            conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
        }.resume()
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

struct SubFavView: View {
    @ObservedObject var store = SubFavStore.shared
    @ObservedObject var sources = SubStore.shared

    var body: some View {
        NavigationView {
            List {
                if store.items.isEmpty {
                    Text("还没有收藏，点进视频详情按「收藏」").foregroundColor(.secondary)
                }
                ForEach(store.items) { f in
                    if let src = sources.sources.first(where: { $0.sourceUrl == f.sourceUrl }) {
                        NavigationLink {
                            SubDetailView(source: src, item: SubArticle(title: f.title, link: f.link, image: f.image, pubDate: "", desc: f.desc))
                        } label: {
                            row(f)
                        }
                    } else {
                        row(f)
                    }
                }
                .onDelete { idx in
                    for i in idx.sorted(by: >) { store.remove(store.items[i]) }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("收藏")
        }
        .navigationViewStyle(.stack)
    }

    private func row(_ f: SubFavItem) -> some View {
        var decodeJS = ""
        var headers: [String: String] = [:]
        var xorKey = 0
        if let src = sources.sources.first(where: { $0.sourceUrl == f.sourceUrl }) {
            decodeJS = src.str("coverDecodeJs")
            headers = SubParser.defaultHeaders(src)
            xorKey = Int(src.str("coverXor")) ?? 0
        }
        return HStack(spacing: 10) {
            SubRemoteImage(url: f.image, decodeJS: decodeJS, headers: headers, xorKey: xorKey)
                .frame(width: 64, height: 88).cornerRadius(6)
            VStack(alignment: .leading, spacing: 4) {
                Text(f.title).lineLimit(2)
                if !f.desc.isEmpty {
                    Text(f.desc).font(.caption).foregroundColor(.secondary).lineLimit(2)
                }
                Text(f.sourceName).font(.caption2).foregroundColor(.secondary)
            }
        }
    }
}

final class SubTrustDelegate: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

let SubHTTPInsecureSession = URLSession(configuration: .default, delegate: SubTrustDelegate(), delegateQueue: nil)