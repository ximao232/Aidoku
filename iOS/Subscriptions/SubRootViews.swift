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

struct SubscriptionRootView: View {
    @ObservedObject var store = SubStore.shared
    @State private var showImport = false
    @State private var showDiag = false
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
                Section {
                    Text("Build v13 · 通用基础设施版（点击右上角「诊断」看请求日志）")
                        .font(.caption2).foregroundColor(.secondary)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("订阅源")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("诊断") { showDiag = true }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("导入") { showImport = true }
                }
            }
            .sheet(isPresented: $showImport) { SubImportView() }
            .sheet(isPresented: $showDiag) { SubDiagView() }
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

struct SubDiagView: View {
    @ObservedObject var diag = WasmDiag.shared
    @State private var copied = false
    @Environment(\.presentationMode) var pm

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack(spacing: 16) {
                        Button("复制全部") {
                            let text = diag.snapshot().joined(separator: "\n")
                            UIPasteboard.general.string = text
                            copied = true
                        }
                        .buttonStyle(.borderedProminent)
                        Button("清空") { diag.clear() }
                            .buttonStyle(.bordered)
                        Spacer()
                        Text(copied ? "已复制" : "\(diag.entries.count) 条").font(.caption).foregroundColor(.secondary)
                    }
                    Text("点「复制全部」后把日志发给开发者，可直接看到请求状态码、耗时、图片失败原因与 WASM 网络错误。")
                        .font(.caption2).foregroundColor(.secondary)
                }
                ForEach(Array(diag.entries.reversed().enumerated()), id: \.offset) { item in
                    Text(item.element).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                }
            }
            .listStyle(.plain)
            .navigationTitle("诊断日志 (v13)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { pm.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
