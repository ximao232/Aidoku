// swiftlint:disable all
import UIKit
import WebKit

final class ViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private var webView: WKWebView!
    private var progress: UIProgressView!
    private var progressObs: NSKeyValueObservation?

    private static let startURL = "https://www.douyin.com/?recommend=1&from_nav=1"

    private static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    private static let injectJS = #"""
    (function(){
      if (window.__litedouyin) return;
      window.__litedouyin = true;

      var css = [
        'html,body{width:100vw!important;max-width:100vw!important;overflow-x:hidden!important;}',
        '.cXR8kOAg,.QBGm3boE{display:none!important;}',
        '[class*="recommend-slidelist"]{left:0!important;width:100vw!important;}',
        '[class*="dySwiperSlide"]{width:100vw!important;height:100vh!important;max-width:100vw!important;}',
        '.xg-video-container,.xgplayer,.playerContainer,.basePlayerContainer,.slider-video{width:100vw!important;max-width:100vw!important;}',
        '[data-e2e="feed-video-nickname"]{position:absolute!important;left:12px!important;bottom:92px!important;top:auto!important;max-width:62vw!important;font-size:15px!important;z-index:50!important;}',
        '[data-e2e="video-desc"]{position:absolute!important;left:12px!important;bottom:60px!important;top:auto!important;max-width:62vw!important;font-size:13px!important;line-height:1.35!important;max-height:40px;overflow:hidden;z-index:50!important;}',
        '.LookModalFrameFast{position:fixed!important;left:0!important;top:0!important;width:100vw!important;height:100vh!important;max-width:none!important;z-index:9999!important;}',
        '#login-panel-new{max-width:100vw!important;}',
        '[class*="messageMessageListwrapper"],[class*="messageEditorinputArea"]{max-width:100vw!important;}',
        '[class*="im-dialog"],[class*="conversation"]{max-width:100vw!important;}'
      ].join('');

      function addStyle(){
        if (document.getElementById('litedouyin-style')) return;
        var st = document.createElement('style');
        st.id = 'litedouyin-style';
        st.textContent = css;
        (document.head || document.documentElement).appendChild(st);
      }
      addStyle();

      function hideSidebar(){
        try{
          var tab = document.querySelector('.tab-recommend');
          if (!tab) return;
          var el = tab, last = null;
          while (el && el.parentElement && el.parentElement !== document.body) {
            var r = el.getBoundingClientRect();
            if (r.width > 0 && r.width <= 170 && r.height > 200) last = el;
            el = el.parentElement;
          }
          if (last) last.style.setProperty('display', 'none', 'important');
        }catch(e){}
      }

      function layout(){
        try{
          // 顶部只保留搜索、通知、消息、登录
          document.querySelectorAll('#douyin-header .iLNqted2').forEach(function(el){
            if ((el.innerText || '').trim() !== '通知') el.style.setProperty('display', 'none', 'important');
          });
          var av = document.querySelector('#douyin-header a[data-e2e="live-avatar"], #douyin-header .kBTet_pJ');
          if (av) { var p = av; for (var k = 0; k < 3 && p; k++) p = p.parentElement; if (p) p.style.setProperty('display', 'none', 'important'); }
          // 右侧操作列：找到同时包含头像/关注/点赞/评论/收藏/分享的容器，改为贴右下角
          var digg = document.querySelector('[data-e2e="video-player-digg"]');
          if (digg) {
            var box = digg;
            for (var i = 0; i < 8 && box; i++) {
              if (box.querySelector('[data-e2e="video-player-share"]') && box.querySelector('[data-e2e="feed-follow-icon"]')) break;
              box = box.parentElement;
            }
            if (box) {
              box.style.setProperty('position', 'absolute', 'important');
              box.style.setProperty('right', '6px', 'important');
              box.style.setProperty('bottom', '86px', 'important');
              box.style.setProperty('left', 'auto', 'important');
              box.style.setProperty('top', 'auto', 'important');
              box.style.setProperty('z-index', '60', 'important');
            }
          }
        }catch(e){}
      }

      function fixMute(){
        try{
          document.querySelectorAll('video').forEach(function(v){
            if (v.muted) v.muted = false;
            if (v.volume < 1) v.volume = 1;
          });
          var btns = document.querySelectorAll('button, [role="button"], span, div');
          for (var i = 0; i < btns.length && i < 400; i++) {
            if ((btns[i].innerText || '').trim() === '打开声音') { btns[i].click(); break; }
          }
        }catch(e){}
      }

      function go(dir){
        try{
          var arrow = document.querySelector(dir > 0 ? '[data-e2e="video-switch-next-arrow"]' : '[data-e2e="video-switch-prev-arrow"]');
          if (arrow) { arrow.click(); return; }
        }catch(e){}
        try{
          var target = document.querySelector('[class*="slidelist"]') || document.body;
          var dy = dir > 0 ? 260 : -260;
          target.dispatchEvent(new WheelEvent('wheel', { deltaY: dy, bubbles: true, cancelable: true }));
        }catch(e){}
        try{
          var key = dir > 0 ? 'ArrowDown' : 'ArrowUp';
          var kc = dir > 0 ? 40 : 38;
          ['keydown','keyup'].forEach(function(t){
            document.dispatchEvent(new KeyboardEvent(t, { key: key, code: key, keyCode: kc, which: kc, bubbles: true, cancelable: true }));
          });
        }catch(e){}
      }

      var sy = 0, st = 0;
      document.addEventListener('touchstart', function(e){
        if (!e.touches || !e.touches.length) return;
        sy = e.touches[0].clientY; st = Date.now();
      }, { passive: true });
      document.addEventListener('touchend', function(e){
        var t = e.changedTouches && e.changedTouches[0];
        if (!t) return;
        var dy = t.clientY - sy;
        if (Date.now() - st < 600 && Math.abs(dy) > 50) go(dy < 0 ? 1 : -1);
      }, { passive: true });

      setInterval(function(){
        hideSidebar();
        addStyle();
        layout();
      }, 1500);
    })();

"""#

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        cfg.websiteDataStore = .default()
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: ViewController.injectJS,
                                       injectionTime: .atDocumentEnd,
                                       forMainFrameOnly: true))
        cfg.userContentController = ucc
        webView = WKWebView(frame: .zero, configuration: cfg)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.customUserAgent = ViewController.desktopUA
        webView.allowsBackForwardNavigationGestures = true
        view.addSubview(webView)
        // 安全区：webView 顶部放到状态栏以下，避免顶部条与通知栏重叠/登录按钮点不到
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        progress = UIProgressView(progressViewStyle: .bar)
        progress.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: 2)
        progress.autoresizingMask = [.flexibleWidth]
        progress.progressTintColor = .systemPink
        view.addSubview(progress)
        progressObs = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            let p = Float(wv.estimatedProgress)
            self?.progress.progress = p
            self?.progress.isHidden = p >= 1.0
        }
        if let u = URL(string: ViewController.startURL) {
            webView.load(URLRequest(url: u))
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        progress.frame = CGRect(x: 0, y: view.safeAreaInsets.top, width: view.bounds.width, height: 2)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let u = navigationAction.request.url, let s = u.scheme?.lowercased(),
           !["http", "https", "about", "blob", "data", "file"].contains(s) {
            decisionHandler(.cancel)
            if UIApplication.shared.canOpenURL(u) { UIApplication.shared.open(u) }
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let u = navigationAction.request.url {
            let s = u.scheme?.lowercased() ?? ""
            if ["http", "https"].contains(s) { webView.load(URLRequest(url: u)) }
        }
        return nil
    }
}
