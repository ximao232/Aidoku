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

