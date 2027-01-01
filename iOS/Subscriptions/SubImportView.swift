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
        message = "读取中…"
        DispatchQueue.global(qos: .userInitiated).async {
            var candidates: [String] = []
            // raw.githubusercontent.com 在国内慢/常被重置，优先自动用 jsDelivr 镜像（通用规则）
            if let parts = SubImportView.rawToJsDelivr(u) {
                candidates.append(parts)
            }
            candidates.append(u)
            var lastErr = ""
            for cand in candidates {
                let r = SubHTTP.fetch(cand, timeout: 25)
                if let r = r, r.code >= 200, r.code < 400, !r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let parsed = SubImporter.parse(data: r.text.data(using: .utf8) ?? Data())
                    if !parsed.isEmpty {
                        WasmDiag.shared.log("IMPORT", "成功 \(WasmDiag.shortURL(cand)) 解析 \(parsed.count) 源")
                        DispatchQueue.main.async {
                            self.loading = false
                            self.parse(r.text)
                        }
                        return
                    }
                    lastErr = "返回内容不是有效的 Legado 订阅源 JSON"
                } else {
                    lastErr = "HTTP \(r?.code ?? 0) \(r?.error ?? "")"
                }
            }
            WasmDiag.shared.log("IMPORT", "失败 \(WasmDiag.shortURL(u)) \(lastErr)")
            DispatchQueue.main.async {
                self.loading = false
                self.message = "读取失败：\(lastErr)（可稍后重试，或粘贴 JSON 内容直接导入）"
            }
        }
    }

    private static func rawToJsDelivr(_ u: String) -> String? {
        guard let url = URL(string: u), url.host == "raw.githubusercontent.com" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        // path: /owner/repo/ref/dir/file.json
        guard parts.count >= 4 else { return nil }
        let owner = parts[0]
        let repo = parts[1]
        let ref = parts[2]
        let rest = parts.dropFirst(3).joined(separator: "/")
        return "https://cdn.jsdelivr.net/gh/\(owner)/\(repo)@\(ref)/\(rest)"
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

