// swiftlint:disable all
import SwiftUI
import UniformTypeIdentifiers

struct SubImportView: View {
    @Environment(\.presentationMode) private var pm
    @State private var urlText = ""
    @State private var found: [SubSource] = []
    @State private var busy = false
    @State private var statusMsg = ""
    @State private var statusOK = false
    @State private var showFilePicker = false

    private var store: SubStore { SubStore.shared }

    private func parseString(_ text: String) -> [SubSource] {
        guard let data = text.data(using: .utf8) else { return [] }
        return SubImporter.parse(data: data)
    }

    private func showResult(_ list: [SubSource]) {
        found = list
        if list.isEmpty {
            statusOK = false
            statusMsg = "未识别到有效的订阅源 JSON"
        } else {
            statusOK = true
            statusMsg = ""
        }
    }

    private func handleRawText(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty {
            statusOK = false
            statusMsg = "内容为空"
            return
        }
        let list = parseString(t)
        if !list.isEmpty {
            showResult(list)
            return
        }
        if t.hasPrefix("http://") || t.hasPrefix("https://"), !t.contains(" ") && !t.contains("\n") {
            urlText = t
            loadFromURL(t)
        } else {
            showResult([])
        }
    }

    private func loadFromURL(_ rawURL: String) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let _ = URL(string: trimmed), trimmed.hasPrefix("http") else {
            statusOK = false
            statusMsg = "链接格式不正确"
            return
        }
        busy = true
        statusMsg = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let res = SubImporter.fetchRemote(from: trimmed)
            DispatchQueue.main.async {
                self.busy = false
                if res.sources.isEmpty {
                    self.found = []
                    self.statusOK = false
                    self.statusMsg = res.error ?? "下载失败，请检查链接或网络"
                } else {
                    self.showResult(res.sources)
                }
            }
        }
    }

    private func commitImport() {
        guard !found.isEmpty else { return }
        let existing = Set(store.sources.map { $0.sourceUrl })
        let upd = found.filter { existing.contains($0.sourceUrl) }.count
        let fresh = found.count - upd
        store.add(found)
        found = []
        statusOK = true
        statusMsg = "已导入 \(fresh + upd) 个源（新增 \(fresh)，更新 \(upd)）"
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("链接")) {
                    HStack(spacing: 10) {
                        TextField("https://…", text: $urlText)
                            .keyboardType(.URL)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .submitLabel(.go)
                            .onSubmit { loadFromURL(urlText) }
                        if busy {
                            ProgressView()
                        } else {
                            Button("读取") { loadFromURL(urlText) }
                                .font(.subheadline).fontWeight(.bold)
                        }
                    }
                    HStack(spacing: 10) {
                        Button {
                            handleRawText(UIPasteboard.general.string ?? "")
                        } label: {
                            Label("剪贴板", systemImage: "doc.on.clipboard")
                                .frame(maxWidth: .infinity)
                                .frame(height: 38)
                        }
                        .buttonStyle(.bordered)
                        Button {
                            showFilePicker = true
                        } label: {
                            Label("本地文件", systemImage: "folder")
                                .frame(maxWidth: .infinity)
                                .frame(height: 38)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 2)
                }

                if !statusMsg.isEmpty {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: statusOK ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .foregroundColor(statusOK ? .green : .orange)
                            Text(statusMsg)
                                .font(.subheadline)
                                .foregroundColor(statusOK ? .primary : .secondary)
                        }
                    }
                }

                if !found.isEmpty {
                    Section(header: Text("导入预览（\(found.count)）")) {
                        ForEach(found) { s in
                            HStack(spacing: 12) {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color.pink.opacity(0.12))
                                    .frame(width: 38, height: 38)
                                    .overlay(Text("◈").font(.system(size: 19)).foregroundColor(.pink))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.sourceName).font(.body).lineLimit(1)
                                    let g = (s.sourceGroup ?? "").isEmpty ? "订阅源" : (s.sourceGroup ?? "")
                                    Text(g).font(.caption).foregroundColor(.secondary).lineLimit(1)
                                }
                                Spacer()
                                let isUpdate = store.sources.contains { $0.sourceUrl == s.sourceUrl }
                                Text(isUpdate ? "更新" : "新源")
                                    .font(.caption2).fontWeight(.bold)
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(isUpdate ? Color.blue.opacity(0.14) : Color.green.opacity(0.14))
                                    .foregroundColor(isUpdate ? .blue : .green)
                                    .cornerRadius(6)
                            }
                            .padding(.vertical, 2)
                        }
                        Button {
                            commitImport()
                        } label: {
                            Text("导入 \(found.count) 个源")
                                .font(.body).fontWeight(.bold)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    }
                }
            }
            .navigationTitle("导入订阅源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { pm.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !found.isEmpty {
                        Button("导入") { commitImport() }
                            .fontWeight(.bold)
                    }
                }
            }
            .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [UTType.json, UTType.plainText, UTType.text]) { res in
                switch res {
                case .success(let url):
                    let ok = url.startAccessingSecurityScopedResource()
                    defer { if ok { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) {
                        handleRawText(text)
                    } else {
                        statusOK = false
                        statusMsg = "文件读取失败"
                    }
                case .failure:
                    break
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
