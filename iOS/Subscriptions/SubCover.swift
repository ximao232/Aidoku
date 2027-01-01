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
import Nuke
import Network
import Security
import Compression

struct SubRemoteImage: View {
    let url: String
    var decodeJS: String = ""
    var headers: [String: String] = [:]
    var xorKey: Int = 0
    @State private var img: UIImage?
    @State private var loadedURL = ""
    @State private var reason = ""

    var body: some View {
        Group {
            if let img = img {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.gray.opacity(0.25)
                    VStack(spacing: 2) {
                        Image(systemName: "photo").font(.caption).foregroundColor(.secondary)
                        if !reason.isEmpty {
                            Text(reason).font(.system(size: 8)).foregroundColor(.orange).lineLimit(2)
                                .multilineTextAlignment(.center).padding(.horizontal, 2)
                        }
                    }
                }
            }
        }
        .onAppear { load() }
        .onChange(of: url) { _ in loadedURL = ""; load() }
    }

    private func load() {
        guard !url.isEmpty, url != loadedURL else { return }
        loadedURL = url
        if let cached = SubCover.cached(url: url, decodeJS: decodeJS, xorKey: xorKey) {
            img = cached
            reason = ""
            return
        }
        img = nil
        reason = ""
        let target = url
        let targetKey = SubCover.cacheKey(url, decodeJS, xorKey)
        SubCover.load(url: url, decodeJS: decodeJS, headers: headers, xorKey: xorKey) { image in
            if self.loadedURL == target && SubCover.cacheKey(self.url, self.decodeJS, self.xorKey) == targetKey {
                self.img = image
                self.reason = image == nil ? SubCover.reason(for: targetKey) : ""
            }
        }
    }
}

enum SubCover {
    private static let memCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 250
        return c
    }()
    private static let reasonLock = NSLock()
    private static var reasons: [String: String] = [:]

    static func cacheKey(_ url: String, _ decodeJS: String, _ xorKey: Int) -> String {
        "\(xorKey)|\(decodeJS)|\(url)"
    }
    static func cached(url: String, decodeJS: String, xorKey: Int) -> UIImage? {
        memCache.object(forKey: cacheKey(url, decodeJS, xorKey) as NSString)
    }
    static func reason(for key: String) -> String {
        reasonLock.lock(); defer { reasonLock.unlock() }
        return reasons[key] ?? "图片加载失败"
    }
    private static func setReason(_ r: String, for key: String) {
        reasonLock.lock()
        if reasons.count > 300 { reasons.removeAll() }
        reasons[key] = r
        reasonLock.unlock()
    }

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

    // 通用：真正执行 coverDecodeJs（Legado 形式：输入原始字节 b64，JS 输出 base64 / dataURL / 字节数组）
    private static func evalDecodeJS(_ js: String, raw: Data) -> UIImage? {
        let t = js.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        guard let ctx = JSContext() else { return nil }
        ctx.evaluateScript("var b64 = ''; function toB64(arr){ var s=''; for(var i=0;i<arr.length;i++) s+=String.fromCharCode(arr[i]); return btoa(s); }")
        let b64 = raw.base64EncodedString()
        ctx.setObject(b64, forKeyedSubscript: "b64" as NSString)
        ctx.setObject(b64, forKeyedSubscript: "result" as NSString)
        let code = t.hasPrefix("@js:") ? String(t.dropFirst(4)) : t
        var v = ctx.evaluateScript("(function(){ try { return (\(code)); } catch(e) { return undefined; } })()")
        if v == nil || v!.isUndefined {
            v = ctx.evaluateScript("(function(){ try { \(code) } catch(e) { return undefined; } })()")
        }
        if let arr = v?.toObject() as? [Any] {
            let bytes: [UInt8] = arr.map { ($0 as? NSNumber)?.uint8Value ?? 0 }
            if !bytes.isEmpty, let img = UIImage(data: Data(bytes)) { return img }
        }
        var s = v?.toString() ?? ""
        if s.isEmpty { return nil }
        if s.hasPrefix("data:"), let comma = s.firstIndex(of: ",") { s = String(s[s.index(after: comma)...]) }
        if let d = Data(base64Encoded: s, options: .ignoreUnknownCharacters), let img = UIImage(data: d) { return img }
        // hex 字符串输出
        let cleanHex = s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\n", with: "")
        if cleanHex.count > 16, cleanHex.count % 2 == 0, let hexByte = UInt8(cleanHex.prefix(2), radix: 16), hexByte == 0xFF || hexByte == 0x89 || hexByte == 0x52 {
            var data = Data(); data.reserveCapacity(cleanHex.count / 2)
            var i = cleanHex.startIndex
            while i < cleanHex.endIndex {
                let next = cleanHex.index(i, offsetBy: 2, limitedBy: cleanHex.endIndex) ?? cleanHex.endIndex
                if let b = UInt8(cleanHex[i..<next], radix: 16) { data.append(b) }
                i = next
            }
            if let img = UIImage(data: data) { return img }
        }
        return nil
    }

    static func load(url: String, decodeJS: String, headers: [String: String], xorKey: Int = 0, completion: @escaping (UIImage?) -> Void) {
        let key = cacheKey(url, decodeJS, xorKey)
        if let im = cached(url: url, decodeJS: decodeJS, xorKey: xorKey) {
            completion(im)
            return
        }
        if url.hasPrefix("data:") {
            var b64 = url
            if let r = url.range(of: ",") { b64 = String(url[r.upperBound...]) }
            let im = Data(base64Encoded: b64, options: .ignoreUnknownCharacters).flatMap { UIImage(data: $0) }
            if let im { memCache.setObject(im, forKey: key as NSString) }
            completion(im)
            return
        }
        guard let u = URL(string: url) else {
            setReason("URL 非法", for: key)
            completion(nil)
            return
        }
        var req = URLRequest(url: u, timeoutInterval: 20)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }

        func process(_ rawData: Data) -> (UIImage?, String) {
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
            if let img = UIImage(data: imgData) { return (img, "") }
            if !decodeJS.isEmpty, let img = evalDecodeJS(decodeJS, raw: rawData) { return (img, "") }
            return (nil, "解码失败(\(rawData.count)B)")
        }

        SubHTTPInsecureSession.dataTask(with: req) { data, resp, error in
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            var primaryReason = error?.localizedDescription ?? ""
            if let ne = error as NSError? { primaryReason = "err\(ne.code) " + primaryReason }
            if !primaryReason.isEmpty { primaryReason = String(primaryReason.prefix(32)) }
            var firstWhy = ""
            if let raw = data, !raw.isEmpty {
                let (img, why) = process(raw)
                if let img = img {
                    memCache.setObject(img, forKey: key as NSString)
                    DispatchQueue.main.async { completion(img) }
                    return
                }
                firstWhy = why
            } else {
                firstWhy = status > 0 ? "HTTP \(status)" : (primaryReason.isEmpty ? "无数据" : primaryReason)
            }
            // 第一次没出图（含网络失败 data==nil），一律走 HTTP/1.1 通道兜底
            HTTP1Fetcher.shared.fetch(req) { resp2, d2, err2 in
                if !d2.isEmpty {
                    let (img, _) = process(d2)
                    if let img = img {
                        memCache.setObject(img, forKey: key as NSString)
                        WasmDiag.shared.log("COVER", "h1.1 成功 \(WasmDiag.shortURL(url))")
                        DispatchQueue.main.async { completion(img) }
                        return
                    }
                }
                let status2 = resp2?.statusCode ?? 0
                let r2: String
                if let err2 = err2 { r2 = String(err2.localizedDescription.prefix(24)) }
                else if status2 >= 400 || (status2 > 0 && (status2 < 200 || status2 >= 400)) { r2 = "HTTP \(status2)" }
                else if status2 == 200 { r2 = "解码失败" }
                else { r2 = firstWhy.isEmpty ? "失败" : firstWhy }
                setReason(r2, for: key)
                let firstTag = firstWhy.replacingOccurrences(of: "\n", with: " ")
                WasmDiag.shared.log("COVER", "失败 \(WasmDiag.shortURL(url, maxLen: 75)) 首因=[\(firstTag)] h1.1后=[\(r2)]")
                DispatchQueue.main.async { completion(nil) }
            }
        }.resume()
    }

}
