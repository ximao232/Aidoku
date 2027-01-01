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

struct SubDetailView: View {
    let source: SubSource
    let item: SubArticle
    @ObservedObject private var fav = SubFavStore.shared
    @State private var eps: [Int] = [1]
    @State private var contentHTML: String = ""
    @State private var loading = false
    @State private var message = ""
    @State private var playReq: SubPlayRequest?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                GeometryReader { g in
                    SubRemoteImage(url: item.image, decodeJS: source.str("coverDecodeJs"), headers: SubParser.defaultHeaders(source), xorKey: Int(source.str("coverXor")) ?? 0)
                        .frame(width: g.size.width, height: 260).clipped()
                }.frame(height: 260)
                Text(item.title).font(.title3).bold()
                if !item.pubDate.isEmpty { Text(item.pubDate).font(.caption).foregroundColor(.secondary) }
                if !item.desc.isEmpty { Text(item.desc).font(.footnote).foregroundColor(.secondary) }
                HStack(spacing: 12) {
                    Button {
                        request(1)
                    } label: {
                        Label("开始播放", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(loading)
                    Button {
                        fav.toggle(item: item, source: source)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: fav.isFav(link: item.link, sourceUrl: source.sourceUrl) ? "star.fill" : "star")
                                .foregroundColor(fav.isFav(link: item.link, sourceUrl: source.sourceUrl) ? Color.yellow : Color.secondary)
                            Text(fav.isFav(link: item.link, sourceUrl: source.sourceUrl) ? "已收藏" : "未收藏")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.gray.opacity(0.15))
                        .cornerRadius(8)
                    }
                    .buttonStyle(.plain)
                }
                if loading { ProgressView("解析剧集…") }
                if !message.isEmpty { Text(message).font(.caption).foregroundColor(.secondary) }
                if eps.count > 1 {
                    Text("剧集").font(.headline)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 64))], spacing: 8) {
                        ForEach(eps, id: \.self) { n in
                            Button("第\(n)集") { request(n) }
                                .font(.footnote)
                                .padding(.horizontal, 8).padding(.vertical, 6)
                                .background(Color.gray.opacity(0.2)).cornerRadius(8)
                        }
                    }
                }
            }.padding()
        }
        .navigationTitle(item.title)
        .onAppear { loadContent() }
        .fullScreenCover(item: $playReq) { req in
            SubPlayerScreen(source: source, item: item, episode: req.episode, baseHTML: req.baseHTML, eps: req.eps)
        }
    }

    private func loadContent() {
        guard contentHTML.isEmpty, !loading else { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let c = SubParser(source).content(for: item, episode: 1)
            DispatchQueue.main.async {
                self.contentHTML = c.html
                self.eps = c.eps
                self.loading = false
                if c.html.isEmpty { self.message = "内容解析为空" }
            }
        }
    }

    private func request(_ n: Int) {
        if contentHTML.isEmpty { loadContent(); return }
        playReq = SubPlayRequest(episode: n, baseHTML: contentHTML, eps: eps.isEmpty ? [1] : eps)
    }
}

// ---------- 播放器（AVPlayer + WKWebView 嗅探 m3u8） ----------

final class SubPlayerModel: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
    let player = AVPlayer()
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var playing = false
    @Published var message = "正在解析播放地址…"
    @Published var webView: WKWebView?
    @Published var ready = false
    @Published var isVertical = false
    @Published var buffered: Double = 0
    @Published var buffering = false
    @Published var speedText = ""

    private var timeObserver: Any?
    private var boostOn = false
    private var headers: [String: String] = [:]
    private var loadedURL = ""
    private var endObserver: NSObjectProtocol?
    private var timeoutWork: DispatchWorkItem?
    private var statusObs: NSKeyValueObservation?
    private var relay: SubRelayServer?
    private var keepObs: NSKeyValueObservation?
    private var speedTimer: Timer?
    private var lastRelayBytes = 0
    private var lastSpeedTime = Date()
    private var resolvedIPs: [String] = []
    private var originalHost = ""
    private var originalPath = ""
    private var altCandidates: [(String, [String: String])] = []
    private var altIndex = 0

    override init() {
        super.init()
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] t in
            guard let self = self else { return }
            let s = t.seconds
            if s.isFinite && s >= 0 { self.position = s }
            if let d = self.player.currentItem?.duration.seconds, d.isFinite && d > 0 { self.duration = d }
            if let rs = self.player.currentItem?.loadedTimeRanges, let tr = rs.last?.timeRangeValue {
                let end = tr.start.seconds + tr.duration.seconds
                if end.isFinite && end >= 0 { self.buffered = end }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
        ) { [weak self] _ in
            self?.playing = false
            self?.player.pause()
        }
    }

    deinit {
        if let o = timeObserver { player.removeTimeObserver(o) }
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        timeoutWork?.cancel()
    }

    private func resetForNewItem() {
        stopWeb()
        timeoutWork?.cancel()
        timeoutWork = nil
        statusObs?.invalidate()
        statusObs = nil
        loadedURL = ""
        boostOn = false
        ready = false
        isVertical = false
        buffered = 0
        buffering = false
        relay?.stop()
        relay = nil
        speedTimer?.invalidate()
        speedTimer = nil
        keepObs?.invalidate()
        keepObs = nil
        resolvedIPs = []
        originalHost = ""
        originalPath = ""
        player.pause()
        player.replaceCurrentItem(with: nil)
        position = 0
        duration = 0
        playing = false
    }

    private func cleanURL(_ u: String) -> String {
        var s = u.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: #"\u0026"#, with: "&")
        s = s.replacingOccurrences(of: #"\/"#, with: "/")
        s = s.replacingOccurrences(of: "&amp;", with: "&")
        return s
    }

    func playDirect(url: String, headers: [String: String]) {
        self.headers = headers
        resetForNewItem()
        beginPlay(url: url)
    }

    private func beginPlay(url: String) {
        let s = cleanURL(url)
        guard loadedURL != s else { return }
        loadedURL = s
        timeoutWork?.cancel()
        timeoutWork = nil
        relay?.stop()
        relay = nil
        resolvedIPs = []
        originalHost = ""
        originalPath = ""
        ready = false
        guard let u = URL(string: s) else {
            message = "播放地址无效"
            return
        }
        startItem(u, hdrs: headers)
        stopWeb()
        guard let host = u.host, host.contains("."), !isIP(host) else { return }
        originalHost = host
        originalPath = u.path + (u.query.map { "?" + $0 } ?? "")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ips = SubDoH.resolve(host)
            DispatchQueue.main.async {
                guard let self = self, self.loadedURL == s else { return }
                self.resolvedIPs = ips
                if self.player.currentItem?.status == .failed || self.player.currentItem == nil { self.startRelayPlay() }
            }
        }
    }

    private func isIP(_ host: String) -> Bool {
        return host.range(of: "^[0-9.]+$", options: .regularExpression) != nil
    }

    private func startItem(_ u: URL, hdrs: [String: String]) {
        resolveQuality(u, hdrs: hdrs) { [weak self] finalURL in
            self?.attachItem(finalURL, hdrs: hdrs)
        }
    }

    private func resolveQuality(_ u: URL, hdrs: [String: String], _ done: @escaping (URL) -> Void) {
        guard u.absoluteString.lowercased().contains(".m3u8") else { done(u); return }
        var req = URLRequest(url: u, timeoutInterval: 10)
        for (k, v) in hdrs { req.setValue(v, forHTTPHeaderField: k) }
        SubHTTPInsecureSession.dataTask(with: req) { data, _, _ in
            var out = u
            if let d = data, let t = String(data: d, encoding: .utf8), t.contains("#EXT-X-STREAM-INF") {
                var bestBW = -1
                let lines = t.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                for i in 0..<lines.count where lines[i].hasPrefix("#EXT-X-STREAM-INF") {
                    let line = lines[i]
                    var bw = 0
                    if let r = line.range(of: "BANDWIDTH=") {
                        bw = Int(line[r.upperBound...].prefix(while: { $0.isNumber })) ?? 0
                    }
                    var j = i + 1
                    while j < lines.count && lines[j].isEmpty { j += 1 }
                    if j < lines.count && !lines[j].hasPrefix("#") && bw > bestBW {
                        if let nu = URL(string: lines[j], relativeTo: u) { bestBW = bw; out = nu }
                    }
                }
            }
            DispatchQueue.main.async { done(out) }
        }.resume()
    }

    private func attachItem(_ u: URL, hdrs: [String: String]) {
        let opts: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": hdrs]
        let item = AVPlayerItem(asset: AVURLAsset(url: u, options: opts))
        player.replaceCurrentItem(with: item)
        playing = false
        ready = false
        buffering = false
        buffered = 0
        message = ""
        keepObs = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] it, _ in
            DispatchQueue.main.async {
                guard let self = self, self.ready else { return }
                self.buffering = !it.isPlaybackLikelyToKeepUp
            }
        }
        statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if it.status == .failed {
                    if self.relay == nil { self.startRelayPlay() }
                    if self.relay == nil {
                        self.playing = false
                        self.message = "播放失败：" + (it.error?.localizedDescription ?? "未知错误")
                    }
                } else if it.status == .readyToPlay {
                    self.ready = true
                    self.message = ""
                    let sz = it.presentationSize
                    if sz.width > 0 && sz.height > 0 { self.isVertical = sz.height > sz.width }
                }
            }
        }
    }

    private func startRelayPlay() {
        guard relay == nil, !resolvedIPs.isEmpty else { return }
        let r = SubRelayServer()
        relay = r
        lastRelayBytes = 0
        lastSpeedTime = Date()
        speedTimer?.invalidate()
        speedTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let t = self.relay?.totalBytes() ?? 0
            let now = Date()
            let dt = now.timeIntervalSince(self.lastSpeedTime)
            if dt > 0 && t > self.lastRelayBytes {
                let kbps = Double(t - self.lastRelayBytes) / dt / 1024.0
                self.speedText = String(format: "%.0f KB/s", kbps)
                self.lastRelayBytes = t
                self.lastSpeedTime = now
            }
        }
        r.start(host: originalHost, ips: resolvedIPs, headers: headers, { [weak self] port in
            guard let self = self else { return }
            if let u = URL(string: "http://127.0.0.1:\(port)/h/\(self.originalHost)\(self.originalPath)") {
                self.startItem(u, hdrs: self.headers)
            }
        }, onFailed: { [weak self] in
            DispatchQueue.main.async { self?.message = "播放失败：CDN 中转启动失败" }
        })
    }

    func start(html: String, base: URL?, headers: [String: String]) {
        self.headers = headers
        resetForNewItem()
        message = "正在解析播放地址…"
        let cfg = WKWebViewConfiguration()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let ucc = WKUserContentController()
        ucc.add(self, name: "subsniff")
        let hook = #"""
        (function(){
          var sent = {};
          function send(u){
            try{
              if(!u) return;
              u = String(u);
              if (u.indexOf('m3u8') < 0) return;
              if (sent[u]) return;
              sent[u] = 1;
              window.webkit.messageHandlers.subsniff.postMessage(u);
            }catch(e){}
          }
          function postErr(e){
            try{ window.webkit.messageHandlers.subsniff.postMessage('__ERR:' + String(e)); }catch(x){}
          }
          function norm(t){
            try{ return String(t).replace(/\\u0026/g, '&').replace(/\\\//g, '/'); }catch(e){ return String(t); }
          }
          function scan(t){
            try{
              var s = norm(t);
              var re = /https?:\/\/[^"'\s<>]+?\.m3u8[^"'\s<>]*/g, m;
              while((m = re.exec(s)) !== null){ send(m[0]); }
            }catch(e){}
          }
          window.addEventListener('error', function(e){ postErr(e.message || e.type); });
          window.addEventListener('unhandledrejection', function(e){ postErr(e.reason); });
          var of = window.fetch;
          if (of) {
            window.fetch = function(){
              var self = this, args = arguments;
              return of.apply(self, args).then(function(resp){
                try{ resp.clone().text().then(scan); }catch(e){}
                return resp;
              });
            };
          }
          var xo = XMLHttpRequest.prototype.open, xs = XMLHttpRequest.prototype.send;
          XMLHttpRequest.prototype.open = function(m, u){ this.__u = u; return xo.apply(this, arguments); };
          XMLHttpRequest.prototype.send = function(){
            try{ this.addEventListener('load', function(){ scan(this.responseText); }); }catch(e){}
            return xs.apply(this, arguments);
          };
          var __Hls;
          try {
            Object.defineProperty(window, 'Hls', {
              configurable: true,
              get: function(){ return __Hls; },
              set: function(v){
                try {
                  if (v && v.prototype && !v.prototype.__subHooked) {
                    var orig = v.prototype.loadSource;
                    v.prototype.loadSource = function(src){
                      send(src);
                      return orig.apply(this, arguments);
                    };
                    v.prototype.__subHooked = true;
                  }
                } catch(e){}
                __Hls = v;
              }
            });
          } catch(e) {}
          function poll(){
            try{
              var v = document.querySelector('video');
              if (v && v.src && String(v.src).indexOf('m3u8') >= 0) send(v.src);
              var ss = document.querySelectorAll('video source');
              for (var i = 0; i < ss.length; i++) { if (ss[i].src) send(ss[i].src); }
              var es = performance.getEntriesByType('resource') || [];
              for (var j = 0; j < es.length; j++) {
                var n = es[j].name;
                if (n && String(n).indexOf('m3u8') >= 0) send(n);
              }
            }catch(e){}
            setTimeout(poll, 400);
          }
          setTimeout(poll, 300);
          var clickedPlay = false;
          function clickPlay(){
            try{
              if (clickedPlay || Object.keys(sent).length > 0) return;
              var sels = ['#play', '.play-btn', '.play', '#cover', '#player-play', '[data-play]'];
              for (var ci = 0; ci < sels.length; ci++) {
                var el = document.querySelector(sels[ci]);
                if (el) { el.click(); clickedPlay = true; return; }
              }
            }catch(e){}
          }
          setTimeout(clickPlay, 700);
          setTimeout(clickPlay, 1800);
          setTimeout(clickPlay, 3500);
          setTimeout(clickPlay, 6000);
        })();
        """#
        ucc.addUserScript(WKUserScript(source: hook, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        cfg.userContentController = ucc
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: cfg)
        wv.navigationDelegate = self
        self.webView = wv
        wv.loadHTMLString(html, baseURL: base)
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.player.currentItem == nil, self.webView != nil else { return }
            self.message = "解析超时：页面没有给出播放地址"
        }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if player.currentItem == nil { message = "页面加载失败：" + error.localizedDescription }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if player.currentItem == nil { message = "页面加载失败：" + error.localizedDescription }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "subsniff", let s = message.body as? String, !s.isEmpty else { return }
        if s.hasPrefix("__ERR:") {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.player.currentItem == nil else { return }
                self.message = "页面脚本报错：" + String(s.dropFirst(6).prefix(80))
            }
            return
        }
        DispatchQueue.main.async { [weak self] in self?.beginPlay(url: s) }
    }

    private func stopWeb() {
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "subsniff")
        webView?.navigationDelegate = nil
        webView = nil
    }

    func toggle() {
        if player.rate == 0 { player.play(); playing = true }
        else { player.pause(); playing = false }
    }

    func boost(_ on: Bool) {
        if on {
            if player.rate > 0 { boostOn = true; player.rate = 2.0 }
        } else if boostOn {
            boostOn = false
            if player.currentItem != nil && playing { player.rate = 1.0 }
        }
    }

    func seek(_ t: Double) {
        let ct = CMTime(seconds: max(0, t), preferredTimescale: 600)
        player.seek(to: ct, toleranceBefore: .zero, toleranceAfter: .zero)
        position = t
    }

    func stop() {
        timeoutWork?.cancel()
        timeoutWork = nil
        statusObs?.invalidate()
        statusObs = nil
        keepObs?.invalidate()
        keepObs = nil
        speedTimer?.invalidate()
        speedTimer = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        relay?.stop()
        relay = nil
        stopWeb()
        if let o = timeObserver {
            player.removeTimeObserver(o)
            timeObserver = nil
        }
    }
}

struct SubVideoView: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> SubPlayerLayerView {
        let v = SubPlayerLayerView()
        v.backgroundColor = .black
        v.playerLayer?.player = player
        v.playerLayer?.videoGravity = .resizeAspect
        return v
    }
    func updateUIView(_ uiView: SubPlayerLayerView, context: Context) { uiView.playerLayer?.player = player }
}

final class SubPlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
}

struct SubSniffHost: UIViewRepresentable {
    let webView: WKWebView?
    func makeUIView(context: Context) -> UIView { let v = UIView(); v.isUserInteractionEnabled = false; return v }
    func updateUIView(_ uiView: UIView, context: Context) {
        if let w = webView {
            if w.superview !== uiView {
                uiView.addSubview(w)
                w.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            }
        } else if !uiView.subviews.isEmpty {
            uiView.subviews.forEach { $0.removeFromSuperview() }
        }
    }
}

struct SubLoadingGradient: View {
    @State private var on = false

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule()
                    .fill(LinearGradient(colors: [.white.opacity(0.0), .white.opacity(0.85), .white.opacity(0.0)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: 70)
                    .offset(x: on ? 65 : -65)
            }
            .frame(width: 200, height: 6)
            .clipped()
            Text("正在加载视频…").font(.footnote).foregroundColor(.white.opacity(0.7))
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) { on = true }
        }
    }
}

struct SubPlayerScreen: View {
    let source: SubSource
    let item: SubArticle
    @State var episode: Int
    let baseHTML: String
    let eps: [Int]

    @StateObject private var model = SubPlayerModel()
    @Environment(\.presentationMode) var pm
    @State private var dragging = false
    @State private var dragValue = 0.0
    @State private var hint = ""
    @State private var hintWork: DispatchWorkItem?
    @State private var landscape = false
    @State private var showControls = true
    @State private var hideWork: DispatchWorkItem?
    @State private var seekBase: Double = -1
    @State private var seekPreview = ""

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                videoArea(geo)
                if showControls {
                    VStack(spacing: 0) {
                        topBar
                        Spacer()
                        bottomBar
                    }
                }
                if !model.ready || model.buffering {
                    VStack(spacing: 6) {
                        if !model.speedText.isEmpty {
                            Text(model.speedText).font(.caption).foregroundColor(.white.opacity(0.8))
                        }
                        Text(model.ready ? "正在缓冲…" : "正在加载视频…").font(.footnote).foregroundColor(.white.opacity(0.85))
                    }
                }
                if model.ready { centerButton }
                if !hint.isEmpty { Text(hint).foregroundColor(.yellow).font(.caption) }
                if !seekPreview.isEmpty { Text(seekPreview).foregroundColor(.white).font(.headline) }
                SubSniffHost(webView: model.webView).frame(width: 1, height: 1).opacity(0.01).allowsHitTesting(false)
            }
        }
        .onAppear { startEpisode(episode) }
        .onChange(of: model.ready) { r in
            if r { scheduleHide() } else { hideWork?.cancel(); withAnimation(.easeInOut(duration: 0.15)) { showControls = true } }
        }
        .onDisappear {
            hideWork?.cancel()
            model.stop()
            if landscape { SubOrientation.set(.portrait) }
        }
    }

    private func videoArea(_ geo: GeometryProxy) -> some View {
        let full = landscape || model.isVertical
        return SubVideoView(player: model.player)
            .frame(width: geo.size.width, height: full ? geo.size.height : 220)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { model.toggle() }
            .onTapGesture(count: 1) { singleTap() }
            .simultaneousGesture(
                DragGesture(minimumDistance: 25)
                    .onChanged { v in
                        guard abs(v.translation.width) > abs(v.translation.height) else { return }
                        if seekBase < 0 { seekBase = model.position }
                        let target = seekBase + Double(v.translation.width) / 8.0
                        seekPreview = "快进到 " + SubTime.fmt(max(0, min(target, max(model.duration, 0.1))))
                    }
                    .onEnded { v in
                        if seekBase >= 0 {
                            let target = seekBase + Double(v.translation.width) / 8.0
                            model.seek(max(0, min(target, max(model.duration, 0.1))))
                        }
                        seekBase = -1
                        seekPreview = ""
                    }
            )
    }

    private func singleTap() {
        if showControls && model.ready {
            hideWork?.cancel()
            withAnimation(.easeInOut(duration: 0.25)) { showControls = false }
        } else {
            scheduleHide()
        }
    }

    private func scheduleHide() {
        hideWork?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { showControls = true }
        let w = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.35)) { self.showControls = false }
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: w)
    }

    private func barButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .foregroundColor(.white)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var topBar: some View {
        HStack(spacing: 2) {
            barButton("关闭") { close() }
            Spacer()
            Text("第\(episode)集").foregroundColor(.white).font(.headline)
            Spacer()
            barButton(landscape ? "竖屏" : "横屏") { toggleOrientation() }
            barButton("下一集") { nextEpisode() }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.25))
        .contentShape(Rectangle())
        .onTapGesture { }
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.22))
                    Capsule().fill(Color.green.opacity(0.5))
                        .frame(width: g.size.width * ratio(model.buffered, model.duration))
                    Capsule().fill(Color.red.opacity(0.95))
                        .frame(width: g.size.width * ratio(dragging ? dragValue : model.position, model.duration))
                }
                .frame(height: 5)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            dragging = true
                            let r = max(0, min(1, v.location.x / max(g.size.width, 1)))
                            dragValue = r * max(model.duration, 0.1)
                        }
                        .onEnded { _ in
                            dragging = false
                            model.seek(dragValue)
                        }
                )
            }
            .frame(height: 22)
            HStack {
                Text(SubTime.fmt(dragging ? dragValue : model.position)).font(.caption).foregroundColor(.white)
                Spacer()
                Text(SubTime.fmt(model.duration)).font(.caption).foregroundColor(.white)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.25))
        .contentShape(Rectangle())
        .onTapGesture { }
    }

    private var centerButton: some View {
        Button { model.toggle() } label: {
            Image(systemName: model.playing ? "pause.circle.fill" : "play.circle.fill")
                .font(.system(size: 56))
                .foregroundColor(.white.opacity(0.85))
                .contentShape(Rectangle())
        }
        .opacity((!showControls && model.playing) ? 0 : 1)
        .allowsHitTesting(showControls || !model.playing)
    }

    private func ratio(_ t: Double, _ d: Double) -> CGFloat {
        guard d > 0, t > 0 else { return 0 }
        return CGFloat(min(max(t / d, 0), 1))
    }

    private func close() {
        model.stop()
        if landscape { SubOrientation.set(.portrait) }
        pm.wrappedValue.dismiss()
    }

    private func startEpisode(_ ep: Int) {
        let headers = SubParser.defaultHeaders(source)
        let html = SubParser.applyEpisode(baseHTML, episode: ep)
        model.message = "正在解析播放地址…"
        DispatchQueue.global(qos: .userInitiated).async {
            let direct = SubParser.directPlayback(html: html, episode: ep, headers: headers)
            DispatchQueue.main.async {
                if let d = direct, !d.isEmpty {
                    model.playDirect(url: d, headers: headers)
                } else {
                    model.start(html: html, base: URL(string: item.link), headers: headers)
                }
            }
        }
    }

    private func showHint(_ s: String) {
        hint = s
        hintWork?.cancel()
        let w = DispatchWorkItem { self.hint = "" }
        hintWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: w)
    }

    private func nextEpisode() {
        let sorted = eps.sorted()
        if let idx = sorted.firstIndex(of: episode), idx + 1 < sorted.count {
            let ne = sorted[idx + 1]
            episode = ne
            hint = ""
            startEpisode(ne)
        } else {
            showHint("已经是最后一集")
        }
    }

    private func toggleOrientation() {
        landscape.toggle()
        if landscape {
            SubOrientation.set(.landscapeRight)
        } else {
            SubOrientation.set(.portrait)
        }
        scheduleHide()
    }
}

enum SubOrientation {
    static func set(_ o: UIInterfaceOrientation) {
        if #available(iOS 16.0, *) {
            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                let m: UIInterfaceOrientationMask = o == .portrait ? .portrait : .landscapeRight
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: m), errorHandler: nil)
            }
        } else {
            UIDevice.current.setValue(o.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }
}
enum SubDoH {
    static func resolve(_ host: String) -> [String] {
        let servers = ["https://doh.pub/dns-query?name=\(host)&type=A", "https://dns.alidns.com/resolve?name=\(host)&type=A"]
        for srv in servers {
            guard let r = SubHTTP.fetch(srv, headers: ["Accept": "application/dns-json"], timeout: 8),
                  let d = r.text.data(using: .utf8),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let ans = j["Answer"] as? [[String: Any]] else { continue }
            var ips: [String] = []
            for a in ans {
                if let t = a["type"] as? Int, t == 1, let ip = a["data"] as? String, !ips.contains(ip) { ips.append(ip) }
            }
            if !ips.isEmpty { return ips }
        }
        return []
    }
}

enum SubTime {
    static func fmt(_ t: Double) -> String {
        if !t.isFinite || t < 0 { return "0:00" }
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - 兼容：订阅源导入用到的旧类型名
