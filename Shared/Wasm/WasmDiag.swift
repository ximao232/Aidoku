//
//  WasmDiag.swift
//  Shared diagnostic ring buffer for WASM hosts, subscription JS/network and image loaders.
//

import Foundation
import Combine

final class WasmDiag: ObservableObject {
    static let shared = WasmDiag()

    private let lock = NSLock()
    private let maxCount = 500
    private var lines: [String] = []
    private var lastNotify = Date.distantPast
    private var sysLogEnabled = false

    private static let tsFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    @Published private(set) var entries: [String] = []

    private init() {}

    func log(_ tag: String, _ message: String) {
        lock.lock()
        let ts = Self.tsFmt.string(from: Date())
        let line = "[\(ts)] [\(tag)] \(message)"
        lines.append(line)
        if lines.count > maxCount {
            lines.removeFirst(lines.count - maxCount)
        }
        let shouldNotify = Date().timeIntervalSince(lastNotify) > 0.15
        if shouldNotify {
            lastNotify = Date()
        }
        let snapshot = lines
        lock.unlock()
        lock.lock()
        let doSys = sysLogEnabled
        lock.unlock()
        if doSys { NSLog("%@", line) }
        if shouldNotify {
            DispatchQueue.main.async { [weak self] in
                self?.entries = snapshot
            }
        }
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }

    func setSystemLog(_ on: Bool) {
        lock.lock()
        sysLogEnabled = on
        lock.unlock()
    }

    func isSystemLogEnabled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return sysLogEnabled
    }

    func clear() {
        lock.lock()
        lines.removeAll()
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.entries = []
        }
    }

    static func shortURL(_ s: String, maxLen: Int = 90) -> String {
        if s.count <= maxLen { return s }
        if let u = URL(string: s), let host = u.host {
            return host + (u.path.count > 30 ? String(u.path.prefix(30)) + "…" : u.path)
        }
        return String(s.prefix(maxLen))
    }
}
