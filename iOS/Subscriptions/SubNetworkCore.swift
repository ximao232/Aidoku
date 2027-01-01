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

struct SubHTTPResult {
    let code: Int
    let text: String
    let headers: [String: String]
    let data: Data
    let error: String?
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

    // Legado concurrentRate: "1200"（毫秒间隔）或 "1/1200"（1200ms 内 1 次）
    static func parseRateMS(_ rate: String?) -> Double {
        guard let r = rate?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty else { return 0 }
        if r.contains("/") {
            let p = r.split(separator: "/")
            if p.count == 2, let a = Double(p[0]), let b = Double(p[1]), a > 0 { return b / a }
            return 0
        }
        return Double(r) ?? 0
    }

    private static let rateLock = NSLock()
    private static var lastSlots: [String: Date] = [:]

    // 只为源声明的 concurrentRate 做节流；默认不 sleep
    private static func applyRate(key: String, intervalMS: Double) {
        guard intervalMS > 0 else { return }
        let interval = min(max(intervalMS / 1000.0, 0.02), 5.0)
        rateLock.lock()
        let now = Date()
        let prev = lastSlots[key] ?? .distantPast
        let start = max(now, prev)
        lastSlots[key] = start.addingTimeInterval(interval)
        rateLock.unlock()
        let wait = start.timeIntervalSinceNow
        if wait > 0 { Thread.sleep(forTimeInterval: min(wait, 5.0)) }
    }

    private final class ResBox {
        let lock = NSLock()
        var value: SubHTTPResult?
        func set(_ v: SubHTTPResult) { lock.lock(); value = v; lock.unlock() }
        func get() -> SubHTTPResult? { lock.lock(); defer { lock.unlock() }; return value }
    }

    static func fetch(_ url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil,
                      timeout: TimeInterval = 20, rate: String? = nil) -> SubHTTPResult? {
        guard let u = URL(string: url), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        let rateMS = parseRateMS(rate)
        let throttleKey = (rateMS > 0 ? "r:" + String(rateMS) + "|" : "") + (u.host ?? "")
        applyRate(key: throttleKey, intervalMS: rateMS)

        let t0 = Date()
        var req = URLRequest(url: u, timeoutInterval: timeout)
        req.httpMethod = method
        var h = headers
        if h.keys.first(where: { $0.lowercased() == "user-agent" }) == nil { h["User-Agent"] = SubText.userAgent }
        for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) }
        if let b = body { req.httpBody = b }

        final class ResBox {
            let lock = NSLock()
            var value: SubHTTPResult?
            func set(_ v: SubHTTPResult) { lock.lock(); value = v; lock.unlock() }
            func get() -> SubHTTPResult? { lock.lock(); defer { lock.unlock() }; return value }
        }

        let box = ResBox()
        let sem = DispatchSemaphore(value: 0)
        let task = SubHTTPInsecureSession.dataTask(with: req) { data, resp, error in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            var hdrs: [String: String] = [:]
            if let rh = (resp as? HTTPURLResponse)?.allHeaderFields as? [String: Any] {
                for (k, v) in rh { hdrs[k.lowercased()] = "\(v)" }
            }
            let raw = data ?? Data()
            var errMsg = error?.localizedDescription
            if let ne = error as NSError? { errMsg = "\(errMsg ?? "err")[domain=\(ne.domain) code=\(ne.code)]" }
            box.set(SubHTTPResult(code: code, text: SubText.decode(raw), headers: hdrs, data: raw, error: errMsg))
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout + 5) == .timedOut {
            task.cancel()
            box.set(SubHTTPResult(code: 0, text: "", headers: [:], data: Data(), error: "URLSession请求超时"))
        }
        let r = box.get() ?? SubHTTPResult(code: 0, text: "", headers: [:], data: Data(), error: "未知错误")
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        let host = u.host ?? url
        let shortP = WasmDiag.shortURL(url, maxLen: 75)

        if r.code != 0 {
            if r.code >= 400 {
                WasmDiag.shared.log("HTTP", "\(method) \(shortP) -> HTTP \(r.code) (\(ms)ms)")
            }
            return r
        }

        // URLSession 网络/SSL/协议层失败（code==0）：立刻走 HTTP/1.1 通道兜底（支持 GET/POST）
        WasmDiag.shared.log("HTTP", "\(method) \(shortP) URLSession失败(\(ms)ms): \(r.error ?? "?") -> 尝试h1.1")
        if Thread.isMainThread { return r }
        var fbResult: SubHTTPResult?
        let sem2 = DispatchSemaphore(value: 0)
        let t1 = Date()
        HTTP1Fetcher.shared.fetch(req, timeout: timeout) { resp2, d2, err2 in
            let code2 = resp2?.statusCode ?? 0
            var hdrs2: [String: String] = [:]
            if let rh = resp2?.allHeaderFields { for (k, v) in rh { hdrs2["\(k)".lowercased()] = "\(v)" } }
            fbResult = SubHTTPResult(code: code2, text: SubText.decode(d2), headers: hdrs2, data: d2, error: err2?.localizedDescription)
            sem2.signal()
        }
        if sem2.wait(timeout: .now() + timeout + 5) == .timedOut {
            WasmDiag.shared.log("HTTP", "h1.1超时 \(shortP)")
        }
        let fbMs = Int(Date().timeIntervalSince(t1) * 1000)
        if let fb = fbResult, fb.code != 0 {
            WasmDiag.shared.log("HTTP-FB", "\(method) \(shortP) h1.1 -> HTTP \(fb.code) (\(fbMs)ms) \(fb.data.count)B")
            return fb
        }
        WasmDiag.shared.log("HTTP-FB", "\(method) \(shortP) h1.1也失败: \(fbResult?.error ?? "超时/无响应")")
        return r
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
