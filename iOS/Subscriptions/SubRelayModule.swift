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

final class SubRelayServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "sub.relay")
    private let byteLock = NSLock()
    private var bytes = 0

    func totalBytes() -> Int {
        byteLock.lock()
        defer { byteLock.unlock() }
        return bytes
    }
    private var host = ""
    private var ips: [String] = []
    private var headers: [String: String] = [:]
    private var ipIdx = 0

    func start(host: String, ips: [String], headers: [String: String], _ ready: @escaping (UInt16) -> Void, onFailed: @escaping () -> Void) {
        self.host = host
        self.ips = ips
        self.headers = headers
        do {
            let l = try NWListener(using: .tcp)
            l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
            l.stateUpdateHandler = { [weak l] st in
                guard case .ready = st, let p = l?.port?.rawValue else { return }
                DispatchQueue.main.async { ready(p) }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            DispatchQueue.main.async { onFailed() }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self = self, let data = data, let head = String(data: data, encoding: .utf8) else { conn.cancel(); return }
            guard let first = head.components(separatedBy: "\r\n").first else { conn.cancel(); return }
            let parts = first.components(separatedBy: " ")
            guard parts.count >= 2, let r = parts[1].range(of: "/h/") else { conn.cancel(); return }
            let rest = String(parts[1][r.upperBound...])
            guard let slash = rest.firstIndex(of: "/") else { conn.cancel(); return }
            self.fetch(host: String(rest[..<slash]), path: String(rest[slash...]), conn: conn)
        }
    }

    private func fetch(host: String, path: String, conn: NWConnection) {
        guard !ips.isEmpty else { conn.cancel(); return }
        let ip = ips[ipIdx % ips.count]
        guard let u = URL(string: "http://\(ip)\(path)") else { conn.cancel(); return }
        var req = URLRequest(url: u, timeoutInterval: 20)
        req.setValue(host, forHTTPHeaderField: "Host")
        for (k, v) in headers where k.lowercased() != "host" { req.setValue(v, forHTTPHeaderField: k) }
        SubHTTPInsecureSession.dataTask(with: req) { [weak self] data, resp, _ in
            guard let self = self else { conn.cancel(); return }
            guard let data = data, let http = resp as? HTTPURLResponse else {
                self.ipIdx += 1
                self.fetch(host: host, path: path, conn: conn)
                return
            }
            self.byteLock.lock()
            self.bytes += data.count
            self.byteLock.unlock()
            let ct = http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
            let head = "HTTP/1.1 \(http.statusCode) OK\r\nContent-Type: \(ct)\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
            var out = Data(head.utf8)
            out.append(data)
            conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
        }.resume()
    }
}



struct SubFavView: View {
    @ObservedObject var store = SubFavStore.shared
    @ObservedObject var sources = SubStore.shared
    @AppStorage("sub.fav.grid") private var favGrid = true

    private var columns: [GridItem] {
        [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
    }

    private func decodeArgs(_ f: SubFavItem) -> (String, [String: String], Int) {
        if let src = sources.sources.first(where: { $0.sourceUrl == f.sourceUrl }) {
            return (src.str("coverDecodeJs"), SubParser.defaultHeaders(src), Int(src.str("coverXor")) ?? 0)
        }
        return ("", [:], 0)
    }

    @ViewBuilder private func linkFor(_ f: SubFavItem, grid: Bool) -> some View {
        let a = decodeArgs(f)
        if let src = sources.sources.first(where: { $0.sourceUrl == f.sourceUrl }) {
            NavigationLink(destination: SubDetailView(source: src, item: SubArticle(title: f.title, link: f.link, image: f.image, pubDate: "", desc: f.desc))) {
                labelContent(f, a: a, grid: grid)
            }
            .buttonStyle(.plain)
        } else {
            labelContent(f, a: a, grid: grid)
        }
    }

    @ViewBuilder private func labelContent(_ f: SubFavItem, a: (String, [String: String], Int), grid: Bool) -> some View {
        if grid {
            SubVideoCard(image: f.image, decodeJS: a.0, headers: a.1, xorKey: a.2, title: f.title, subtitle: f.sourceName)
                .contextMenu {
                    Button(role: .destructive) { store.remove(f) } label: {
                        Label("删除收藏", systemImage: "trash")
                    }
                }
        } else {
            HStack(spacing: 10) {
                SubRemoteImage(url: f.image, decodeJS: a.0, headers: a.1, xorKey: a.2)
                    .frame(width: 64, height: 88).cornerRadius(6)
                VStack(alignment: .leading, spacing: 4) {
                    Text(f.title).lineLimit(2).foregroundColor(.primary)
                    if !f.desc.isEmpty {
                        Text(f.desc).font(.caption).foregroundColor(.secondary).lineLimit(2)
                    }
                    Text(f.sourceName).font(.caption2).foregroundColor(.secondary)
                }
            }
        }
    }

    var body: some View {
        NavigationView {
            Group {
                if store.items.isEmpty {
                    Text("还没有收藏，点进视频详情按「收藏」").foregroundColor(.secondary)
                } else if favGrid {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(store.items) { f in
                                linkFor(f, grid: true)
                            }
                        }
                        .padding(12)
                    }
                } else {
                    List {
                        ForEach(store.items) { f in
                            linkFor(f, grid: false)
                        }
                        .onDelete { idx in
                            for i in idx.sorted(by: >) { store.remove(store.items[i]) }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("收藏")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarItems(trailing:
                Button {
                    favGrid.toggle()
                } label: {
                    Image(systemName: favGrid ? "square.grid.2x2" : "list.bullet")
                }
            )
        }
        .navigationViewStyle(.stack)
    }
}
