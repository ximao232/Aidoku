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
        '[class*="dySwiperSlide"],.xg-video-container,.xgplayer,.playerContainer,.basePlayerContainer,.slider-video{width:100vw!important;max-width:100vw!important;}',
        '.LookModalFrameFast{position:fixed!important;left:0!important;top:0!important;width:100vw!important;height:100vh!important;max-width:none!important;}',
        '#login-panel-new{max-width:100vw!important;}',
        '[class*="messageMessageListwrapper"],[class*="messageEditorinputArea"]{max-width:100vw!important;}'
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
      setTimeout(hideSidebar, 800);
      setTimeout(hideSidebar, 2500);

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
      setInterval(fixMute, 700);

      function go(dir){
        try{
          var arrow = document.querySelector(dir > 0 ? '[data-e2e="video-switch-next-arrow"], .xgplayer-playswitch-next' : '[data-e2e="video-switch-prev-arrow"], .xgplayer-playswitch-prev');
          if (arrow) { arrow.click(); return; }
        }catch(e){}
        try{
          var target = document.querySelector('[class*="slidelist"]') || document.body;
          var dy = dir > 0 ? 260 : -260;
          target.dispatchEvent(new WheelEvent('wheel', { deltaY: dy, bubbles: true, cancelable: true }));
          document.dispatchEvent(new WheelEvent('wheel', { deltaY: dy, bubbles: true, cancelable: true }));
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
      }, 2000);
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
