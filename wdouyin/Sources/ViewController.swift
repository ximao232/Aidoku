import UIKit
import WebKit

final class ViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private var webView: WKWebView!
    private var progress: UIProgressView!
    private var progressObs: NSKeyValueObservation?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        cfg.websiteDataStore = .default()
        webView = WKWebView(frame: view.bounds, configuration: cfg)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 15_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.6 Mobile/15E148 Safari/604.1"
        webView.allowsBackForwardNavigationGestures = true
        view.addSubview(webView)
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
        if let u = URL(string: "https://www.douyin.com/") {
            webView.load(URLRequest(url: u))
        }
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
