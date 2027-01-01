// swiftlint:disable all
import Foundation
import SwiftUI
import UIKit
import ImageIO
import JavaScriptCore
import CommonCrypto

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
                    Color.gray.opacity(0.2)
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
        c.countLimit = 160
        return c
    }()
    private static let reasonLock = NSLock()
    private static var reasons: [String: String] = [:]
    private static let ioQueue = DispatchQueue(label: "subcover.disk", qos: .utility)

    private static var diskDir: URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("SubCoverCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func sha256Hex(_ s: String) -> String {
        let bytes = Array(s.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func diskFile(for key: String) -> URL? {
        diskDir?.appendingPathComponent(sha256Hex(key) + ".jpg")
    }

    static func clearAllCache() {
        memCache.removeAllObjects()
        reasonLock.lock()
        reasons.removeAll()
        reasonLock.unlock()
        ioQueue.sync {
            if let dir = diskDir, let items = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
                for f in items {
                    try? FileManager.default.removeItem(atPath: (dir.path as NSString).appendingPathComponent(f))
                }
            }
        }
    }

    static func cacheKey(_ url: String, _ decodeJS: String, _ xorKey: Int) -> String {
        "\(xorKey)|\(decodeJS)|\(url)"
    }

    static func cached(url: String, decodeJS: String, xorKey: Int) -> UIImage? {
        let key = cacheKey(url, decodeJS, xorKey)
        if let m = memCache.object(forKey: key as NSString) { return m }
        if let f = diskFile(for: key), let d = try? Data(contentsOf: f), let im = UIImage(data: d) {
            memCache.setObject(im, forKey: key as NSString)
            return im
        }
        return nil
    }

    // 把解密后的图片用 ImageIO 缩到最大 720px（保护 iPhone 7 内存，同时详情页也够清晰），存内存与磁盘
    private static func downsample(_ data: Data) -> (UIImage, Data)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 720,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let im = UIImage(cgImage: cg)
        guard let jpg = im.jpegData(compressionQuality: 0.86) else { return (im, data) }
        return (im, jpg)
    }

    private static func saveCache(_ rawDecData: Data, fallbackImg: UIImage, key: String) -> UIImage {
        if let (thumb, jpg) = downsample(rawDecData) {
            memCache.setObject(thumb, forKey: key as NSString)
            if let f = diskFile(for: key) {
                ioQueue.async {
                    try? jpg.write(to: f, options: .atomic)
                    trimDiskIfNeeded()
                }
            }
            return thumb
        }
        memCache.setObject(fallbackImg, forKey: key as NSString)
        return fallbackImg
    }

    private static var saveCounter = 0
    private static func trimDiskIfNeeded() {
        saveCounter += 1
        guard saveCounter % 20 == 0, let dir = diskDir else { return }
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        var total: Int64 = 0
        var info: [(URL, Int64, Date)] = []
        for u in files {
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let sz = Int64(v?.fileSize ?? 0)
            total += sz
            info.append((u, sz, v?.contentModificationDate ?? Date.distantPast))
        }
        guard total > 120 * 1024 * 1024 else { return }
        for (u, _, _) in info.sorted(by: { $0.2 < $1.2 }).prefix(info.count / 3) {
            try? FileManager.default.removeItem(at: u)
        }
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

    private static func evalDecodeJS(_ js: String, raw: Data) -> UIImage? {
        let t = js.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        guard let ctx = JSContext() else { return nil }
        ctx.evaluateScript("var b64 = '';")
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

        func process(_ rawData: Data) -> (UIImage?, Data?) {
            var imgData = rawData
            if xorKey > 0 { imgData = Data(imgData.map { UInt8(Int($0) ^ xorKey) }) }
            if let (k, iv) = keyIV(decodeJS),
               let dec = SubCrypto.aesCBC(imgData, key: k, iv: iv, decrypt: true, padding: true)
                    ?? SubCrypto.aesCBC(imgData, key: k, iv: iv, decrypt: true, padding: false) {
                if UIImage(data: dec) != nil {
                    imgData = dec
                } else if let txt = String(data: dec, encoding: .utf8),
                          let b = Data(base64Encoded: txt.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    imgData = b
                }
            }
            if UIImage(data: imgData) != nil { return (UIImage(data: imgData), imgData) }
            if !decodeJS.isEmpty, let img = evalDecodeJS(decodeJS, raw: rawData) {
                return (img, img.pngData() ?? rawData)
            }
            return (nil, nil)
        }

        SubHTTPInsecureSession.dataTask(with: req) { data, resp, error in
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            var primaryReason = error?.localizedDescription ?? ""
            if let ne = error as NSError? { primaryReason = "err\(ne.code) " + primaryReason }
            if !primaryReason.isEmpty { primaryReason = String(primaryReason.prefix(32)) }
            var firstWhy = ""
            if let raw = data, !raw.isEmpty {
                let (img, decData) = process(raw)
                if let img = img {
                    let outImg = (decData != nil) ? saveCache(decData!, fallbackImg: img, key: key) : img
                    memCache.setObject(outImg, forKey: key as NSString)
                    DispatchQueue.main.async { completion(outImg) }
                    return
                }
                firstWhy = "解码失败(\(raw.count)B)"
            } else {
                firstWhy = status > 0 ? "HTTP \(status)" : (primaryReason.isEmpty ? "无数据" : primaryReason)
            }
            HTTP1Fetcher.shared.fetch(req) { resp2, d2, err2 in
                if !d2.isEmpty {
                    let (img, decData) = process(d2)
                    if let img = img {
                        let outImg = (decData != nil) ? saveCache(decData!, fallbackImg: img, key: key) : img
                        memCache.setObject(outImg, forKey: key as NSString)
                        WasmDiag.shared.log("COVER", "h1.1 成功 \(WasmDiag.shortURL(url))")
                        DispatchQueue.main.async { completion(outImg) }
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
