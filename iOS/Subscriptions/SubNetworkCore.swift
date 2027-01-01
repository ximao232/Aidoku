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

        var lastResult: SubHTTPResult?
        for attempt in 0..<2 {
            applyRate(key: throttleKey, intervalMS: rateMS)
            let t0 = Date()
            var req = URLRequest(url: u, timeoutInterval: timeout)
            req.httpMethod = method
            var h = headers
            if h.keys.first(where: { $0.lowercased() == "user-agent" }) == nil { h["User-Agent"] = SubText.userAgent }
            for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) }
            if let b = body { req.httpBody = b }
            let box = ResBox()
            let sem = DispatchSemaphore(value: 0)
            let task = SubHTTPInsecureSession.dataTask(with: req) { data, resp, error in
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                var hdrs: [String: String] = [:]
                if let rh = (resp as? HTTPURLResponse)?.allHeaderFields as? [String: Any] {
                    for (k, v) in rh { hdrs[k.lowercased()] = "\(v)" }
                }
                let raw = data ?? Data()
                box.set(SubHTTPResult(code: code, text: SubText.decode(raw), headers: hdrs, data: raw, error: error?.localizedDescription))
                sem.signal()
            }
            task.resume()
            if sem.wait(timeout: .now() + timeout + 5) == .timedOut {
                task.cancel()
                box.set(SubHTTPResult(code: 0, text: "", headers: [:], data: Data(), error: "请求超时"))
            }
            let r = box.get() ?? SubHTTPResult(code: 0, text: "", headers: [:], data: Data(), error: "未知错误")
            lastResult = r
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            let host = u.host ?? url
            let pathHead = String(u.path.prefix(50))
            if r.code == 0 || r.code >= 400 {
                WasmDiag.shared.log("HTTP", "\(method) \(host)\(pathHead) -> \(r.code) (\(ms)ms) \(r.error ?? "")")
            } else if attempt == 0 {
                WasmDiag.shared.log("HTTP", "\(method) \(host)\(pathHead) -> \(r.code) (\(ms)ms)")
            }
            // 只对真正的网络失败（code==0）重试一次；HTTP 4xx/5xx 直接返回不盲目重发
            if r.code != 0 { break }
        }
        return lastResult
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
