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
import ImageIO
import Network
import Security
import Compression

// ---------- 通用图片变换（声明式：源通过 modify_image_request 的 X-Image-Transform 头传入 JSON 配置） ----------

enum ImageTransform {
    static func apply(_ raw: Data, request: URLRequest) -> Data {
        guard let spec = request.value(forHTTPHeaderField: "X-Image-Transform"),
              let d = spec.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let algo = o["algo"] as? String else { return raw }
        switch algo {
        case "aes-cbc-hex":
            guard let kh = o["keyHex"] as? String, let ivh = o["ivHex"] as? String,
                  let kb = hexBytes(kh), let ivb = hexBytes(ivh) else { return raw }
            if let dec = aesCBCData(raw, key: kb, iv: ivb) {
                if UIImage(data: dec) != nil { return dec }
                let txt = String(data: dec, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if let b = Data(base64Encoded: txt, options: .ignoreUnknownCharacters), UIImage(data: b) != nil { return b }
                return dec
            }
            return raw
        case "aes-cbc-b64", "aes-cbc":
            guard let k = o["key"] as? String, let iv = o["iv"] as? String else { return raw }
            guard let dec = SubCrypto.aesCBC(raw, key: k, iv: iv, decrypt: true, padding: true)
                    ?? SubCrypto.aesCBC(raw, key: k, iv: iv, decrypt: true, padding: false) else { return raw }
            if algo == "aes-cbc-b64" {
                if UIImage(data: dec) != nil { return dec }
                let t = String(data: dec, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if let img = Data(base64Encoded: t, options: .ignoreUnknownCharacters), UIImage(data: img) != nil {
                    return img
                }
                return dec
            }
            return dec
        case "xor":
            guard let k = (o["key"] as? NSNumber)?.intValue else { return raw }
            return Data(raw.map { UInt8(Int($0) ^ k) })
        case "base64":
            let s = String(data: raw, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Data(base64Encoded: s, options: .ignoreUnknownCharacters) ?? raw
        default:
            return raw
        }
    }

    private static func hexBytes(_ s: String) -> Data? {
        let clean = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0, !clean.isEmpty else { return nil }
        var out = Data()
        out.reserveCapacity(clean.count / 2)
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2, limitedBy: clean.endIndex) ?? clean.endIndex
            guard let b = UInt8(clean[idx..<next], radix: 16) else { return nil }
            out.append(b)
            idx = next
        }
        return out
    }

    private static func aesCBCData(_ data: Data, key: Data, iv: Data) -> Data? {
        guard !data.isEmpty, data.count % 16 == 0, iv.count == 16 else { return nil }
        for opt in [CCOptions(kCCOptionPKCS7Padding), CCOptions(0)] {
            var out = Data(count: data.count + 32)
            let outCap = out.count
            var outLen = 0
            let status = out.withUnsafeMutableBytes { dst -> Int32 in
                guard let db = dst.baseAddress else { return -1 }
                return data.withUnsafeBytes { sb in
                    guard let sbp = sb.baseAddress else { return -1 }
                    return key.withUnsafeBytes { kb in
                        guard let kbp = kb.baseAddress else { return -1 }
                        return iv.withUnsafeBytes { ivb in
                            guard let ivbp = ivb.baseAddress else { return -1 }
                            return CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), opt, kbp, key.count, ivbp, sbp, data.count, db, outCap, &outLen)
                        }
                    }
                }
            }
            if status == kCCSuccess, outLen > 0 {
                out.count = outLen
                return out
            }
        }
        return nil
    }
}

// ---------- 强制 HTTP/1.1 兜底通道（仅在传输层失败时调用，不走 SWIFT 协作线程池阻塞主线程） ----------

final class HTTP1Fetcher: @unchecked Sendable {
    static let shared = HTTP1Fetcher()

    func fetch(_ request: URLRequest, timeout: Double = 25, completion: @escaping (HTTPURLResponse?, Data, Error?) -> Void) {
        guard let url = request.url else {
            completion(nil, Data(), NSError(domain: "HTTP1Fetcher", code: -1)); return
        }
        let st = State(request: request, url: url, timeout: timeout, completion: completion)
        st.start()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + st.timeout + 2) { [weak st] in
            guard let st else { return }
            st.finish(nil, Data(), NSError(domain: "HTTP1Fetcher", code: -1001,
                                           userInfo: [NSLocalizedDescriptionKey: "HTTP1 超时"]))
        }
    }

    final class State {
        var request: URLRequest
        var url: URL
        var timeout: Double
        var redirects = 0
        var body = Data()
        var done = false
        var conn: NWConnection?
        let completion: (HTTPURLResponse?, Data, Error?) -> Void
        let lock = NSLock()

        init(request: URLRequest, url: URL, timeout: Double, completion: @escaping (HTTPURLResponse?, Data, Error?) -> Void) {
            self.request = request
            self.url = url
            self.timeout = timeout
            self.completion = completion
        }

        func finish(_ r: HTTPURLResponse?, _ d: Data, _ e: Error?) {
            lock.lock()
            let was = done
            done = true
            lock.unlock()
            if was { return }
            completion(r, d, e)
            conn?.cancel()
        }

        func start() {
            let isHTTPS = (url.scheme ?? "").lowercased() == "https"
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, complete in
                complete(true)
            }, DispatchQueue.global())
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
            let params: NWParameters = isHTTPS ? NWParameters(tls: tls) : NWParameters()
            params.allowLocalEndpointReuse = true
            let port = UInt16(url.port ?? (isHTTPS ? 443 : 80))
            guard let hostStr = url.host else {
                finish(nil, Data(), NSError(domain: "HTTP1Fetcher", code: -2)); return
            }
            let conn = NWConnection(host: NWEndpoint.Host(hostStr),
                                    port: NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(443),
                                    using: params)
            self.conn = conn
            let st = self
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    st.sendRequest()
                case .failed(let error):
                    st.finish(nil, Data(), error)
                default:
                    break
                }
            }
            conn.start(queue: DispatchQueue(label: "http1fetch"))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak st] in
                guard let st else { return }
                st.finish(nil, Data(), NSError(domain: "HTTP1Fetcher", code: -1001,
                                               userInfo: [NSLocalizedDescriptionKey: "HTTP1 连接超时"]))
            }
        }

        func sendRequest() {
            var pathWithQuery = url.path.isEmpty ? "/" : url.path
            if let q = url.query, !q.isEmpty { pathWithQuery += "?" + q }
            let hostHeader = url.host ?? ""
            let method = request.httpMethod ?? "GET"
            var req = "\(method) \(pathWithQuery) HTTP/1.1\r\n"
            req += "Host: \(hostHeader)\r\n"
            for (k, v) in request.allHTTPHeaderFields ?? [:] {
                let lk = k.lowercased()
                if lk == "accept-encoding" || lk == "host" || lk == "connection" || lk == "content-length" { continue }
                req += "\(k): \(v)\r\n"
            }
            req += "Accept-Encoding: identity\r\n"
            req += "Connection: close\r\n"
            let bodyData = request.httpBody ?? Data()
            if bodyData.count > 0 || method.uppercased() == "POST" || method.uppercased() == "PUT" {
                req += "Content-Length: \(bodyData.count)\r\n"
            }
            req += "\r\n"
            var packet = Data(req.utf8)
            if !bodyData.isEmpty { packet.append(bodyData) }
            let st = self
            conn?.send(content: packet, completion: .contentProcessed { error in
                if let error { st.finish(nil, Data(), error); return }
                st.receiveLoop()
            })
        }

        func receiveLoop() {
            let st = self
            conn?.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, isComplete, error in
                if let error { st.finish(nil, Data(), error); return }
                if let data { st.body.append(data) }
                if isComplete { st.parseAndFinish(); return }
                st.receiveLoop()
            }
        }

        func parseAndFinish() {
            let all = body
            guard let sep = all.range(of: Data("\r\n\r\n".utf8)) else {
                finish(nil, all, NSError(domain: "HTTP1Fetcher", code: -3)); return
            }
            let headData = all.subdata(in: all.startIndex..<sep.lowerBound)
            var bodyData = all.subdata(in: sep.upperBound..<all.endIndex)
            let head = String(decoding: headData, as: UTF8.self)
            var headers: [String: String] = [:]
            var code = 0
            for (i, line) in head.components(separatedBy: "\r\n").enumerated() {
                if i == 0 {
                    let segs = line.components(separatedBy: " ")
                    if segs.count > 1 { code = Int(segs[1]) ?? 0 }
                    continue
                }
                if let idx = line.firstIndex(of: ":") {
                    let k = String(line[..<idx]).trimmingCharacters(in: .whitespaces).lowercased()
                    let v = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
                    headers[k] = v
                }
            }
            if let te = headers["transfer-encoding"], te.lowercased().contains("chunked") {
                bodyData = Self.dechunk(bodyData)
            } else if let cl = headers["content-length"], let n = Int(cl), bodyData.count > n {
                bodyData = bodyData.prefix(n)
            }
            let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)
            if [301, 302, 303, 307, 308].contains(code), redirects < 5, let loc = headers["location"] {
                guard let target = URL(string: loc, relativeTo: url)?.absoluteURL else {
                    finish(response, bodyData, nil); return
                }
                var newReq = URLRequest(url: target, timeoutInterval: timeout)
                if target.host != url.host {
                    // 跨域跳转不携带 Cookie / 鉴权 / 自定义变换头
                    let ua = request.value(forHTTPHeaderField: "User-Agent")
                    newReq.setValue(ua, forHTTPHeaderField: "User-Agent")
                } else {
                    for (k, v) in request.allHTTPHeaderFields ?? [:] { newReq.setValue(v, forHTTPHeaderField: k) }
                }
                request = newReq
                url = target
                body = Data()
                redirects += 1
                start()
                return
            }
            if let ce = headers["content-encoding"], ce.lowercased().contains("gzip") {
                bodyData = Self.gunzip(bodyData) ?? bodyData
            }
            finish(response, bodyData, nil)
        }

        static func gunzip(_ d: Data) -> Data? {
            // 跳过 10 字节 gzip 头与 8 字节尾，用 libcompression 解 raw deflate（不够则逐档放大缓冲）
            guard d.count > 18 else { return nil }
            let raw = d.subdata(in: 10..<(d.count - 8))
            var out = Data(count: d.count * 8)
            for _ in 0..<4 {
                let outCount = out.count
                let rawCount = raw.count
                let n = out.withUnsafeMutableBytes { dst -> Int in
                    guard let base = dst.baseAddress else { return 0 }
                    return raw.withUnsafeBytes { src -> Int in
                        guard let sb = src.baseAddress else { return 0 }
                        return compression_decode_buffer(base.assumingMemoryBound(to: UInt8.self), outCount, sb.assumingMemoryBound(to: UInt8.self), rawCount, nil, COMPRESSION_ZLIB)
                    }
                }
                if n == 0 { return nil }
                if n < out.count { out.count = n; return out }
                if out.count > 48 * 1024 * 1024 { return nil }
                out.count = out.count * 4
            }
            return nil
        }

        static func dechunk(_ d: Data) -> Data {
            let a = [UInt8](d)
            var out = Data()
            var i = 0
            while i < a.count {
                var j = i
                while j < a.count && a[j] != 0x0D { j += 1 }
                if j + 1 >= a.count { break }
                var hexStr = String(decoding: a[i..<j], as: UTF8.self)
                if let semi = hexStr.firstIndex(of: ";") { hexStr = String(hexStr[..<semi]) }
                guard let size = Int(hexStr.trimmingCharacters(in: .whitespaces), radix: 16), size > 0 else { break }
                let s = j + 2
                let e = min(a.count, s + size)
                if s >= a.count { break }
                out.append(contentsOf: a[s..<e])
                i = e + 2
            }
            return out
        }
    }
}

// ---------- Nuke 统一图片加载器：原通道优先，网络传输失败才切 HTTP/1.1，统一支持声明式图片变换与 data: URL ----------

final class CombinedImageLoader: DataLoading, @unchecked Sendable {
    private let inner: DataLoader

    init(inner: DataLoader) { self.inner = inner }

    final class Box: Nuke.Cancellable, @unchecked Sendable {
        let inner: DataLoader
        let request: URLRequest
        let didReceiveData: (Data, URLResponse) -> Void
        let completion: (Error?) -> Void
        var innerTask: (any Nuke.Cancellable)?
        var buffer = Data()
        var resp: URLResponse?
        var cancelled = false

        init(inner: DataLoader, request: URLRequest, didReceiveData: @escaping (Data, URLResponse) -> Void, completion: @escaping (Error?) -> Void) {
            self.inner = inner
            self.request = request
            self.didReceiveData = didReceiveData
            self.completion = completion
        }

        func cancel() {
            cancelled = true
            innerTask?.cancel()
        }

        func start() {
            if let u = request.url, u.scheme == "data" {
                let s = u.absoluteString
                if let comma = s.firstIndex(of: ","), let data = Data(base64Encoded: String(s[s.index(after: comma)...]), options: .ignoreUnknownCharacters),
                   let http = HTTPURLResponse(url: u, statusCode: 200, httpVersion: nil, headerFields: nil) {
                    finish(buffer: data, response: http, error: nil)
                    return
                }
            }
            let st = self
            innerTask = inner.loadData(with: request, didReceiveData: { data, resp in
                st.buffer.append(data)
                st.resp = resp
            }, completion: { error in
                if st.cancelled { return }
                if error == nil, let resp = st.resp {
                    st.finish(buffer: st.buffer, response: resp, error: nil)
                    return
                }
                // HTTP 4xx/5xx 属于服务端明确拒绝，不重发；只有 NSURLErrorDomain（超时/连接/TLS/协议错误）才切 h1.1 兜底
                let isTransportError = ((error as NSError?)?.domain == NSURLErrorDomain)
                guard isTransportError else {
                    WasmDiag.shared.log("IMG-ERR", "漫画图失败 \(WasmDiag.shortURL(st.request.url?.absoluteString ?? "", maxLen: 70)) err=\(error?.localizedDescription ?? "状态错误")")
                    st.finishFailed(buffer: st.buffer, response: st.resp, error: error ?? NSError(domain: NSURLErrorDomain, code: -1))
                    return
                }
                let t0 = Date()
                HTTP1Fetcher.shared.fetch(st.request) { resp2, data2, err2 in
                    if st.cancelled { return }
                    let ms = Int(Date().timeIntervalSince(t0) * 1000)
                    WasmDiag.shared.log("IMG-FB", "h1.1 \(WasmDiag.shortURL(st.request.url?.absoluteString ?? "")) -> \(resp2?.statusCode ?? 0) (\(ms)ms)")
                    if let resp2 {
                        st.finish(buffer: data2, response: resp2, error: err2)
                    } else {
                        WasmDiag.shared.log("IMG-FB", "h1.1无响应 \(WasmDiag.shortURL(st.request.url?.absoluteString ?? "", maxLen: 60)) \(String(describing: err2?.localizedDescription))")
                        st.completion(error ?? err2)
                    }
                }
            })
        }

        func finish(buffer: Data, response: URLResponse, error: Error?) {
            var out = buffer
            if error == nil {
                out = ImageTransform.apply(buffer, request: request)
            }
            didReceiveData(out, response)
            completion(error)
        }

        func finishFailed(buffer: Data, response: URLResponse?, error: Error) {
            if let response { didReceiveData(buffer, response) }
            completion(error)
        }
    }

    func loadData(with request: URLRequest,
                  didReceiveData: @escaping (Data, URLResponse) -> Void,
                  completion: @escaping (Error?) -> Void) -> any Nuke.Cancellable {
        let b = Box(inner: inner, request: request, didReceiveData: didReceiveData, completion: completion)
        b.start()
        return b
    }
}

// ---------- 通用图片解码器（注册到 ImageDecoderRegistry，覆盖所有漫画源封面与阅读页；支持 ImageIO WebP 兜底与失败日志） ----------

struct UniversalImageDecoder: ImageDecoding {
    let urlString: String?

    func decode(_ data: Data) throws -> ImageContainer {
        // 动图 GIF 交给默认解码器处理帧动画
        if data.starts(with: [0x47, 0x49, 0x46, 0x38]) {
            return try ImageDecoders.Default().decode(data)
        }
        if let img = UIImage(data: data) {
            return ImageContainer(image: img)
        }
        if let src = CGImageSourceCreateWithData(data as CFData, nil) {
            let opts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            if let cg = CGImageSourceCreateImageAtIndex(src, 0, opts) {
                return ImageContainer(image: UIImage(cgImage: cg, scale: UIScreen.main.scale, orientation: .up))
            }
        }
        let headHex = data.prefix(8).map { String(format: "%02x", $0) }.joined()
        WasmDiag.shared.log("IMG-DEC", "图片解码失败 bytes=\(data.count) head=\(headHex) \(WasmDiag.shortURL(urlString ?? "", maxLen: 65))")
        throw ImageDecodingError.unknown
    }
}
