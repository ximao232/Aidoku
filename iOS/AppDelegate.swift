//
//  AppDelegate.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 12/29/21.
//

import UIKit
import Nuke
import Network
import Security
import Compression

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {

    static let isSideloaded = Bundle.main.bundleIdentifier != "xyz.skitty.Aidoku"

    private lazy var loadingAlert: UIAlertController = {
        let loadingAlert = UIAlertController(title: nil, message: NSLocalizedString("LOADING_ELLIPSIS", comment: ""), preferredStyle: .alert)
        progressView.tintColor = loadingAlert.view.tintColor
        loadingAlert.view.addSubview(progressView)
        loadingAlert.view.addSubview(loadingIndicator)
        NSLayoutConstraint.activate([
            progressView.centerXAnchor.constraint(equalTo: loadingAlert.view.centerXAnchor),
            progressView.bottomAnchor.constraint(equalTo: loadingAlert.view.bottomAnchor, constant: -8),
            progressView.widthAnchor.constraint(equalTo: loadingAlert.view.widthAnchor, constant: -30)
        ])
        return loadingAlert
    }()

    private lazy var loadingIndicator: UIActivityIndicatorView = {
        let loadingIndicator = UIActivityIndicatorView(frame: CGRect(x: 10, y: 5, width: 50, height: 50))
        loadingIndicator.style = .medium
        loadingIndicator.tag = 3
        return loadingIndicator
    }()

    private lazy var progressView: UIProgressView = {
        let progressView = UIProgressView(frame: .zero)
        progressView.progress = 0
        progressView.translatesAutoresizingMaskIntoConstraints = false
        return progressView
    }()

    var navigationController: UINavigationController? {
        (UIApplication.shared.windows.first?.rootViewController as? UITabBarController)?
            .selectedViewController as? UINavigationController
    }

    var visibleViewController: UIViewController? {
        ((UIApplication.shared.windows.first?.rootViewController as? UITabBarController)?
            .selectedViewController as? UINavigationController)?
            .visibleViewController
    }

    var topViewController: UIViewController? {
        if var topController = UIApplication.shared.windows.first?.rootViewController {
            while let presentedViewController = topController.presentedViewController {
                topController = presentedViewController
            }
            return topController
        } else {
            return nil
        }
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UserDefaults.standard.register(
            defaults: [
                "isSideloaded": Self.isSideloaded, // for icloud sync setting

                "General.incognitoMode": false,
                "General.icloudSync": false,
                "General.appearance": 0,
                "General.useSystemAppearance": true,
                "General.useMangaTint": true,
                "General.showSourceLabel": true,
                "General.portraitRows": UIDevice.current.userInterfaceIdiom == .pad ? 5 : 2,
                "General.landscapeRows": UIDevice.current.userInterfaceIdiom == .pad ? 6 : 4,

                "Library.sortOption": 2, // lastOpened
                "Library.sortAscending": false,

                "Library.lastUpdated": Date.distantPast.timeIntervalSince1970,

                "Library.opensReaderView": false,
                "Library.unreadChapterBadges": true,
                "Library.pinManga": false,
                "Library.pinMangaType": 0,
                "Library.lockLibrary": false,

                "Library.defaultCategory": [""],
                "Library.lockedCategories": [String](),

                "Library.updateInterval": "daily",
                "Library.skipTitles": ["hasUnread", "completed", "notStarted"],
                "Library.excludedUpdateCategories": [String](),
                "Library.updateOnlyOnWifi": true,
                "Library.refreshMetadata": false,

                "Browse.languages": ["multi"] + Locale.preferredLanguages.map { Locale(identifier: $0).languageCode },
                "Browse.updateCount": 0,
                "Browse.showNsfwSources": false,
                "Browse.labelNsfwSources": true,

                "History.lockHistoryTab": false,

                "Reader.readingMode": "auto",
                "Reader.skipDuplicateChapters": true,
                "Reader.downsampleImages": true,
                "Reader.cropBorders": false,
                "Reader.saveImageOption": true,
                "Reader.pagesToPreload": 2,
                "Reader.pagedPageLayout": "auto",
                "Reader.verticalInfiniteScroll": true,
                "Reader.pillarbox": false,
                "Reader.pillarboxAmount": 15,
                "Reader.pillarboxOrientation": "both"
            ]
        )

        DataLoader.sharedUrlCache.diskCapacity = 0

        let pipeline = ImagePipeline {
            let dataLoader: DataLoader = {
                let config = URLSessionConfiguration.default
                config.urlCache = nil
                let loader = DataLoader(configuration: config)
                loader.delegate = InsecureImageSessionDelegate()
                return loader
            }()
            let dataCache = try? DataCache(name: "xyz.skitty.Aidoku.datacache") // disk cache
            let imageCache = Nuke.ImageCache() // memory cache
            dataCache?.sizeLimit = 500 * 1024 * 1024
            imageCache.costLimit = 100 * 1024 * 1024
            $0.dataCache = dataCache
            $0.imageCache = imageCache
            $0.dataLoader = CombinedImageLoader(inner: dataLoader)
            $0.dataCachePolicy = .automatic
            $0.isStoringPreviewsInMemoryCache = false
        }

        ImagePipeline.shared = pipeline

        // migrate history to 0.6 format
        if UserDefaults.standard.string(forKey: "currentVersion") == "0.5" {
            Task.detached {
                await self.migrateHistory()
            }
        }

        UserDefaults.standard.set(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String, forKey: "currentVersion")

        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }

    func application(_ application: UIApplication, open url: URL, sourceApplication: String?, annotation: Any) -> Bool {
        handleUrl(url: url)
        return true
    }

    func migrateHistory() async {
        showLoadingIndicator(style: .progress)
        try? await Task.sleep(nanoseconds: 500 * 1000000)
        await CoreDataManager.shared.migrateChapterHistory(progress: { progress in
            Task { @MainActor in
                self.progressView.progress = progress
            }
        })
        NotificationCenter.default.post(name: Notification.Name("updateLibrary"), object: nil)
        hideLoadingIndicator()
    }

    enum LoadingStyle {
        case indefinite
        case progress
    }

    func showLoadingIndicator(style: LoadingStyle = .indefinite, completion: (() -> Void)? = nil) {
        switch style {
        case .indefinite:
            loadingIndicator.startAnimating()
            loadingIndicator.isHidden = false
            progressView.isHidden = true
        case .progress:
            loadingIndicator.isHidden = true
            progressView.isHidden = false
        }
        visibleViewController?.present(loadingAlert, animated: true, completion: completion)
    }

    func hideLoadingIndicator(completion: (() -> Void)? = nil) {
        loadingAlert.dismiss(animated: true) {
            self.loadingIndicator.stopAnimating()
            completion?()
        }
    }

    // swiftlint:disable:next cyclomatic_complexity
    func handleUrl(url: URL) {
        if url.scheme == "aidoku" { // aidoku://
            if url.host == "addSourceList" { // addSourceList?url=
                let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
                if let listUrlString = components?.queryItems?.first(where: { $0.name == "url" })?.value,
                   let listUrl = URL(string: listUrlString) {
                    guard !SourceManager.shared.sourceLists.contains(listUrl) else { return }
                    Task {
                        let success = await SourceManager.shared.addSourceList(url: listUrl)
                        if success {
                            sendAlert(
                                title: NSLocalizedString("SOURCE_LIST_ADDED", comment: ""),
                                message: NSLocalizedString("SOURCE_LIST_ADDED_TEXT", comment: "")
                            )
                        } else {
                            sendAlert(
                                title: NSLocalizedString("SOURCE_LIST_ADD_FAIL", comment: ""),
                                message: NSLocalizedString("SOURCE_LIST_ADD_FAIL_TEXT", comment: "")
                            )
                        }
                    }
                }
            } else if let host = url.host, let source = SourceManager.shared.source(for: host) {
                Task { @MainActor in
                    if url.pathComponents.count > 1 { // /sourceId/mangaId
                        if let manga = try? await source.getMangaDetails(manga: Manga(sourceId: source.id, id: url.pathComponents[1])) {
                            let scrollTo: Chapter?
                            if let chapterId = url.pathComponents[safe: 2] {
                                scrollTo = Chapter(
                                    sourceId: source.id,
                                    id: chapterId,
                                    mangaId: manga.id,
                                    title: nil,
                                    sourceOrder: 0
                                )
                            } else {
                                scrollTo = nil
                            }
                            let vc = MangaViewController(manga: manga, scrollTo: scrollTo)
                            navigationController?.pushViewController(vc, animated: true)
                        }
                    } else { // /sourceId
                        navigationController?.pushViewController(
                            SourceViewController(source: source),
                            animated: true
                        )
                    }
                }
            } else {
                // check for tracker auth callback
                // this shouldn't really be called since authentication should be performed within the app
                if let tracker = TrackerManager.shared.trackers.first(where: {
                    ($0 as? OAuthTracker)?.callbackHost == url.host
                }) as? OAuthTracker {
                    Task {
                        await tracker.handleAuthenticationCallback(url: url)
                    }
                } else {
                    // deep link
                    handleDeepLink(url: url)
                }
            }
        } else if url.pathExtension == "aix" {
            Task {
                _ = await SourceManager.shared.importSource(from: url)
            }
        } else if url.pathExtension == "json" || url.pathExtension == "aib" {
            if BackupManager.shared.importBackup(from: url) {
                sendAlert(
                    title: NSLocalizedString("BACKUP_IMPORT_SUCCESS", comment: ""),
                    message: NSLocalizedString("BACKUP_IMPORT_SUCCESS_TEXT", comment: "")
                )
            } else {
                sendAlert(
                    title: NSLocalizedString("BACKUP_IMPORT_FAIL", comment: ""),
                    message: NSLocalizedString("BACKUP_IMPORT_FAIL_TEXT", comment: "")
                )
            }
        } else {
            handleDeepLink(url: url)
        }
    }

    func handleDeepLink(url: URL) {
        if let targetUrl = (url as NSURL).resourceSpecifier {
            var targetSource: Source?
            var finalUrl: String?
            for source in SourceManager.shared.sources {
                if let sourceUrl = source.manifest.info.url,
                   let url = NSURL(string: sourceUrl)?.resourceSpecifier,
                   targetUrl.hasPrefix(url) {
                    targetSource = source
                    finalUrl = "\(URL(string: url)?.scheme ?? "https"):\(targetUrl)"
                } else if let urls = source.manifest.info.urls {
                    for sourceUrl in urls {
                        if let url = NSURL(string: sourceUrl)?.resourceSpecifier,
                           targetUrl.hasPrefix(url) {
                            targetSource = source
                            finalUrl = "\(URL(string: url)?.scheme ?? "https"):\(targetUrl)"
                        }
                    }
                }
                if targetSource != nil { break }
            }
            if let targetSource = targetSource, let finalUrl = finalUrl {
                Task { @MainActor in
                    let link = try? await targetSource.handleUrl(url: finalUrl)
                    if let manga = link?.manga {
                        navigationController?.pushViewController(
                            MangaViewController(manga: manga, scrollTo: link?.chapter), animated: true
                        )
                    }
                }
            }
        }
    }

    func sendAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .cancel))
        topViewController?.present(alert, animated: true)
    }
}

private final class InsecureImageSessionDelegate: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}


// ---------- HTTP/1.1 强制加载器（绕过 h2 服务端错误 + 不校验证书 + AES 图片解密） ----------

final class F91Decrypt {
    static func decrypt(_ raw: Data) -> Data? {
        guard let dec = SubCrypto.aesCBC(raw, key: "gFzviOY0zOxVq1cu", iv: "ZmA0Osl677UdSrl0", decrypt: true, padding: true) else { return nil }
        guard let txt = String(data: dec, encoding: .utf8) else { return nil }
        return Data(base64Encoded: txt.trimmingCharacters(in: .whitespacesAndNewlines), options: .ignoreUnknownCharacters)
    }
}

final class HTTP1Fetcher: @unchecked Sendable {
    static let shared = HTTP1Fetcher()

    func fetch(_ request: URLRequest, completion: @escaping (HTTPURLResponse?, Data, Error?) -> Void) {
        guard let url = request.url else {
            completion(nil, Data(), NSError(domain: "HTTP1Fetcher", code: -1)); return
        }
        let st = State(request: request, url: url, timeout: 40, completion: completion)
        st.start()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + st.timeout) { [weak st] in
            guard let st else { return }
            st.finish(nil, Data(), NSError(domain: "HTTP1Fetcher", code: -1001,
                                           userInfo: [NSLocalizedDescriptionKey: "timeout"]))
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
                                               userInfo: [NSLocalizedDescriptionKey: "timeout"]))
            }
        }

        func sendRequest() {
            var pathWithQuery = url.path.isEmpty ? "/" : url.path
            if let q = url.query, !q.isEmpty { pathWithQuery += "?" + q }
            var hostHeader = url.host ?? ""
            if let p = url.port { hostHeader += ":\(p)" }
            var req = "GET \(pathWithQuery) HTTP/1.1\r\n"
            req += "Host: \(hostHeader)\r\n"
            for (k, v) in request.allHTTPHeaderFields ?? [:] {
                let lk = k.lowercased()
                if lk == "accept-encoding" || lk == "host" || lk == "connection" { continue }
                req += "\(k): \(v)\r\n"
            }
            req += "Accept-Encoding: identity\r\n"
            req += "Connection: close\r\n\r\n"
            let st = self
            conn?.send(content: req.data(using: .utf8), completion: .contentProcessed { error in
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
                finish(nil, all, nil); return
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
            if let ce = headers["content-encoding"] {
                let c = ce.lowercased()
                if c.contains("gzip"), let out = Self.gunzip(bodyData) { bodyData = out }
                else if c.contains("deflate"), let out = Self.zlibRawDecode(bodyData) { bodyData = out }
            }
            let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1",
                                           headerFields: headers)
            if [301, 302, 303, 307, 308].contains(code), redirects < 5, let loc = headers["location"] {
                guard let target = URL(string: loc, relativeTo: url)?.absoluteURL else {
                    finish(response, bodyData, nil); return
                }
                var newReq = request
                newReq.url = target
                request = newReq
                url = target
                body = Data()
                redirects += 1
                start()
                return
            }
            finish(response, bodyData, nil)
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

        static func gunzip(_ d: Data) -> Data? {
            let a = [UInt8](d)
            guard a.count > 18, a[0] == 0x1F, a[1] == 0x8B, a[2] == 0x08 else { return nil }
            let flg = a[3]
            var off = 10
            if flg & 0x04 != 0 {
                guard off + 2 <= a.count else { return nil }
                let xlen = Int(a[off]) | (Int(a[off + 1]) << 8)
                off += 2 + xlen
            }
            if flg & 0x08 != 0 {
                while off < a.count && a[off] != 0 { off += 1 }
                off += 1
            }
            if flg & 0x10 != 0 {
                while off < a.count && a[off] != 0 { off += 1 }
                off += 1
            }
            if flg & 0x02 != 0 { off += 2 }
            guard off + 8 <= a.count else { return nil }
            let raw = Data(a[off..<a.count - 8])
            return zlibRawDecode(raw)
        }

        static func zlibRawDecode(_ src: Data) -> Data? {
            let dstCap = max(1024 * 1024, src.count * 8)
            var dst = Data(count: dstCap)
            let status = dst.withUnsafeMutableBytes { db -> Int in
                src.withUnsafeBytes { sb -> Int in
                    guard let dbb = db.bindMemory(to: UInt8.self).baseAddress,
                          let sbb = sb.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                    return compression_decode_buffer(dbb, dstCap, sbb, src.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard status > 0 else { return nil }
            dst.removeSubrange(status..<dst.count)
            return dst
        }
    }
}

final class CombinedImageLoader: DataLoading, @unchecked Sendable {
    private let inner: DataLoader

    init(inner: DataLoader) { self.inner = inner }

    final class Box: Cancellable, @unchecked Sendable {
        let inner: DataLoader
        let request: URLRequest
        let didReceiveData: (Data, URLResponse) -> Void
        let completion: (Error?) -> Void
        var innerTask: (any Cancellable)?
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
                HTTP1Fetcher.shared.fetch(st.request) { resp2, data2, err2 in
                    if st.cancelled { return }
                    if let resp2 {
                        st.finish(buffer: data2, response: resp2, error: nil)
                    } else {
                        st.completion(error ?? err2)
                    }
                }
            })
        }

        func finish(buffer: Data, response: URLResponse, error: Error?) {
            var out = buffer
            if error == nil, request.value(forHTTPHeaderField: "X-Img-Decrypt") == "f91" {
                out = F91Decrypt.decrypt(buffer) ?? buffer
            }
            didReceiveData(out, response)
            completion(error)
        }
    }

    func loadData(with request: URLRequest,
                  didReceiveData: @escaping (Data, URLResponse) -> Void,
                  completion: @escaping (Error?) -> Void) -> any Cancellable {
        let b = Box(inner: inner, request: request, didReceiveData: didReceiveData, completion: completion)
        b.start()
        return b
    }
}
