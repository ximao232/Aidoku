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
    let lock = NSRecursiveLock()
    private var fieldCache: [String: JSValue] = [:]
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
        lock.lock()
        defer { lock.unlock() }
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
        lock.lock()
        defer { lock.unlock() }
        box.message = ""
        return ctx.evaluateScript(code)
    }

    private func cachedFn(_ key: String, _ js: String) -> JSValue? {
        if let c = fieldCache[key] { return c }
        guard let fn = ctx.evaluateScript(js), !fn.isUndefined else { return nil }
        if fieldCache.count > 300 { fieldCache.removeAll() }
        fieldCache[key] = fn
        return fn
    }

    func fieldRule(_ rule: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        let r = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.isEmpty { return "" }
        if r.hasPrefix("@js:") {
            let code = String(r.dropFirst(4))
            let k1 = "expr:" + code
            let fn1 = fieldCache[k1] ?? cachedFn(k1, "(function(){ try { result = __node; return (\(code)); } catch(e) { return undefined; } })")
            var v = fn1?.call(withArguments: [])
            if v == nil || v!.isUndefined {
                let k2 = "stmt:" + code
                let fn2 = fieldCache[k2] ?? cachedFn(k2, "(function(){ try { result = __node; \(code) } catch(e) { return undefined; } })")
                v = fn2?.call(withArguments: [])
            }
            return valueToString(v)
        } else {
            let k = "css:" + r
            let fn = fieldCache[k] ?? cachedFn(k, "(function(){ try { return __runRule(\(SubText.jsQuote(r)), __node); } catch(e) { return ''; } })")
            return valueToString(fn?.call(withArguments: []))
        }
    }

    func itemCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return Int(ctx.evaluateScript("__itemsArr.length")?.toInt32() ?? 0)
    }

    func bindItem(_ i: Int) {
        lock.lock()
        defer { lock.unlock() }
        ctx.setObject(NSNumber(value: i), forKeyedSubscript: "__idx" as NSString)
        _ = ctx.evaluateScript("__node = __itemsArr[__idx]; result = __node;")
    }

    func itemsFromRule(_ rule: String, result: String, baseUrl: String, page: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        setGlobals(result: result, baseUrl: baseUrl, page: page)
        let r = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.hasPrefix("@js:") {
            let v = evalRaw(String(r.dropFirst(4)))
            ctx.setObject(v, forKeyedSubscript: "__ruleResult" as NSString)
            _ = ctx.evaluateScript("__itemsArr = __toArray(__ruleResult);")
            return itemCount()
        }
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
        lock.lock()
        defer { lock.unlock() }
        setGlobals(result: "", baseUrl: baseUrl, key: key, page: page)
        var out = ""
        var idx = tpl.startIndex
        while let start = tpl.range(of: "{{", range: idx..<tpl.endIndex),
              let end = tpl.range(of: "}}", range: start.upperBound..<tpl.endIndex) {
            out += tpl[idx..<start.lowerBound]
            let expr = String(tpl[start.upperBound..<end.lowerBound])
            let k = "tpl:" + expr
            let fn = fieldCache[k] ?? cachedFn(k, "(function(){ try { return (\(expr)); } catch(e) { return ''; } })")
            out += valueToString(fn?.call(withArguments: []))
            idx = end.upperBound
        }
        out += tpl[idx...]
        return out
    }
}

// ---------- 常驻 JS 运行时池（每源常驻一个 JSContext，jsLib 只加载一次；上限 8 个控内存） ----------

final class SubJSPool {
    static let shared = SubJSPool()
    private let lock = NSLock()
    private var pool: [String: SubJS] = [:]
    private var order: [String] = []
    private let maxCount = 8

    private func key(for source: SubSource) -> String {
        source.sourceUrl + "|" + String(source.rawJSON.count) + ":" + String(source.rawJSON.hashValue)
    }

    private func get(_ source: SubSource) -> SubJS {
        let k = key(for: source)
        lock.lock()
        if let r = pool[k] {
            if let idx = order.firstIndex(of: k) { order.remove(at: idx) }
            order.append(k)
            lock.unlock()
            return r
        }
        lock.unlock()
        let created = SubJS(source: source)
        lock.lock()
        pool[k] = created
        order.removeAll { $0 == k }
        order.append(k)
        while pool.count > maxCount, let first = order.first {
            pool.removeValue(forKey: first)
            order.removeFirst()
        }
        lock.unlock()
        return created
    }

    static func runtime(for source: SubSource) -> SubJS {
        shared.get(source)
    }
}

