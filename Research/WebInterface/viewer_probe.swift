// SPDX-License-Identifier: Apache-2.0
//
//  viewer_probe.swift
//  RackPilot research tool
//
//  Loads the iDRAC7 HTML5 viewer with real session tokens and reports why the
//  framebuffer never arrives.
//
//  The viewer talks to the remote-presence service over a WebSocket, so a page that
//  renders its toolbar but stays black means the socket never opened. This tool wraps
//  `WebSocket` before the page loads, records every state transition, and also reports
//  which requests failed.
//
//  Build:
//    xcrun swiftc -swift-version 5 -Xfrontend -disable-sandbox \
//      Research/WebInterface/viewer_probe.swift -o /tmp/viewer_probe
//  Run:
//    IDRAC_HOST=10.0.0.1 IDRAC_USER=root IDRAC_PASS='***' /tmp/viewer_probe
//

import AppKit
import WebKit

struct ViewerConfig {
    var host: String
    var user: String
    var password: String
}

final class ViewerProbe: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    private let config: ViewerConfig
    private let webView: WKWebView

    var view: WKWebView { webView }
    private let baseURL: URL
    var window: NSWindow?
    private var didLogin = false
    private var finished = false
    /// Viewer web view created for `window.open`, which keeps the opener relationship
    /// the page depends on.
    private var viewerWebView: WKWebView?
    private var probeUser: String { config.user }
    private var probePassword: String { config.password }
    private var viewerWindow: NSWindow?

    // Values resolved from the authenticated session.
    private var st2 = ""
    private var tokenName = ""
    private var tokenKey = ""
    private var aimSession = ""
    private var kvmPort = 5900

    init(config: ViewerConfig) {
        self.config = config
        baseURL = URL(string: "https://\(config.host)")!

        let controller = WKUserContentController()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        configuration.userContentController = controller
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        super.init()
        controller.add(self, name: "probe")
        webView.navigationDelegate = self
        webView.uiDelegate = self

        controller.addUserScript(WKUserScript(source: Self.tapScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))

    }

    func start() {
        log("=== load index.html ===")
        webView.load(URLRequest(url: baseURL.appendingPathComponent("index.html")))
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    private func finish(_ reason: String) {
        guard !finished else { return }
        finished = true
        log("=== finished: \(reason) ===")
        webView.evaluateJavaScript("try { const x = new XMLHttpRequest(); x.open('GET','/data/logout',true); x.send(null); } catch (e) {}") { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { exit(0) }
        }
    }


    /// Records WebSocket lifecycle events from the page.
    static let tapScript = """

        (function () {
          const post = (msg) => { try { window.webkit.messageHandlers.probe.postMessage(msg); } catch (e) { try { window.webkit.messageHandlers.viewerprobe.postMessage(msg); } catch (e2) {} } };
          const NativeWS = window.WebSocket;
          if (!NativeWS) { post('WebSocket missing'); return; }
          window.__probeSockets = [];
          window.WebSocket = function (url, protocols) {
            post('WS construct: ' + url);
            const socket = protocols ? new NativeWS(url, protocols) : new NativeWS(url);
            const record = { url: url, state: 'created' };
            window.__probeSockets.push(record);
            socket.addEventListener('open', () => { record.state = 'open'; post('WS open: ' + url); });
            socket.addEventListener('error', () => { record.state = 'error'; post('WS error: ' + url); });
            socket.addEventListener('close', (e) => {
              record.state = 'closed code=' + e.code + ' reason=' + e.reason + ' clean=' + e.wasClean;
              post('WS close: ' + url + ' code=' + e.code + ' reason=' + e.reason);
            });
            socket.addEventListener('message', (e) => {
              post('WS message: ' + (typeof e.data === 'string' ? e.data.length : (e.data.byteLength || 0)) + ' bytes');
            });
            return socket;
          };
          window.WebSocket.__rackpilotPatched = true;
          window.WebSocket.prototype = NativeWS.prototype;
          window.WebSocket.CONNECTING = 0; window.WebSocket.OPEN = 1;
          window.WebSocket.CLOSING = 2; window.WebSocket.CLOSED = 3;
          const nativeAlert = window.alert;
          window.alert = function (m) { post('ALERT: ' + m); return nativeAlert ? nativeAlert.apply(window, arguments) : undefined; };
          const nativeErr = console.error;
          console.error = function () { post('console.error: ' + Array.prototype.slice.call(arguments).join(' ')); return nativeErr ? nativeErr.apply(console, arguments) : undefined; };
          const nativeWarn = console.warn;
          console.warn = function () { post('console.warn: ' + Array.prototype.slice.call(arguments).join(' ')); return nativeWarn ? nativeWarn.apply(console, arguments) : undefined; };
          window.addEventListener('error', (e) => post('JS error: ' + e.message));
          post('rpViewerPath=' + (typeof RP_VIEWER_SCRIPT_PATH !== 'undefined' ? String(RP_VIEWER_SCRIPT_PATH) : 'undefined'));
          post('hasWebSocket=' + ('WebSocket' in window));
          post('canvasLookup=' + (document.getElementById('kvmCanvas') ? 'found' : 'missing'));
          window.addEventListener('unhandledrejection', (e) => post('Promise reject: ' + e.reason));
          post('tap installed');
        })();
        """

    // MARK: - Login

    private func submitLogin() {
        guard !didLogin else { return }
        didLogin = true
        let script = """
        const xhr = (m, u, b) => new Promise((resolve) => {
          const x = new XMLHttpRequest();
          x.open(m, u, true);
          if (b) x.setRequestHeader('Content-Type', 'application/x-www-form-urlencoded');
          x.onreadystatechange = function () { if (x.readyState === 4) resolve(x.responseText); };
          x.onerror = function () { resolve('XHR-ERROR'); };
          x.send(b || null);
        });
        await xhr('GET', '/data/logout', null);
        const body = 'user=' + encodeURIComponent(user) + '&password=' + encodeURIComponent(password);
        const text = await xhr('POST', '/data/login', body);
        const pick = (t) => { const m = text.match(new RegExp('<' + t + '>([^<]*)</' + t + '>')); return m ? m[1] : ''; };
        return JSON.stringify({ authResult: pick('authResult'), forwardUrl: pick('forwardUrl') });
        """
        webView.callAsyncJavaScript(script, arguments: ["user": config.user, "password": config.password], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(value):
                let text = (value as? String) ?? ""
                self.log("login: \(text)")
                guard let data = text.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      json["authResult"] as? String == "0",
                      let forward = json["forwardUrl"] as? String,
                      let url = URL(string: forward, relativeTo: self.baseURL)?.absoluteURL else {
                    self.finish("login-failed")
                    return
                }
                self.webView.load(URLRequest(url: url))
            case let .failure(error):
                self.log("login error: \(error.localizedDescription)")
                self.finish("login-error")
            }
        }
    }

    /// Reads the tokens the viewer URL needs, then loads the viewer.
    private func resolveAndLoadViewer() {
        let script = """
        const xhr = (url, headers) => new Promise((resolve) => {
          const x = new XMLHttpRequest();
          x.open('GET', url, true);
          if (headers) { for (const k in headers) x.setRequestHeader(k, headers[k]); }
          x.onreadystatechange = function () { if (x.readyState === 4) resolve(x.status === 200 ? x.responseText : ''); };
          x.onerror = function () { resolve(''); };
          x.send(null);
        });
        const H = { 'ST2': top.TOKEN_VALUE, 'X_SYSMGMT_OPTIMIZE': 'true' };
        const ip = await xhr('/session?aimGetIntProp=rp_int_apcp_port,gui_kvm_plugin_type', H);
        const sv = await xhr('/session?getSsnVar=aimSession', H);
        const parse = (t) => { try { return JSON.parse(t); } catch (e) { return {}; } };
        return JSON.stringify({
          st2: String(top.TOKEN_VALUE || ''),
          tokenName: String(top.TOKEN_NAME1 || ''),
          tokenKey: String(top.TOKEN_VALUE1 || ''),
          aimSession: String((parse(sv).getSsnVar || {}).aimSession || ''),
          kvmPort: Number((parse(ip).aimGetIntProp || {}).rp_int_apcp_port || 5900)
        });
        """
        webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(value):
                let text = (value as? String) ?? "{}"
                self.log("tokens: \(text)")
                guard let data = text.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    self.finish("tokens-unparsable")
                    return
                }
                self.st2 = json["st2"] as? String ?? ""
                self.tokenName = json["tokenName"] as? String ?? ""
                self.tokenKey = json["tokenKey"] as? String ?? ""
                self.aimSession = json["aimSession"] as? String ?? ""
                self.kvmPort = json["kvmPort"] as? Int ?? 5900

                guard !self.st2.isEmpty, !self.aimSession.isEmpty else {
                    self.finish("tokens-missing")
                    return
                }
                self.loadViewer()
            case let .failure(error):
                self.log("token error: \(error.localizedDescription)")
                self.finish("tokens-error")
            }
        }
    }

    private func loadViewer() {
        var components = URLComponents()
        components.scheme = "https"
        components.host = config.host
        components.path = "/virtualconsolehtml5.html"
        components.queryItems = [
            URLQueryItem(name: "ipAddr", value: config.host),
            URLQueryItem(name: "kvmPort", value: String(kvmPort)),
            URLQueryItem(name: "vmPriv", value: "false"),
            URLQueryItem(name: "title", value: "RackPilot"),
            URLQueryItem(name: "lang", value: "en"),
            URLQueryItem(name: "aimSession", value: aimSession),
            URLQueryItem(name: "ST2", value: st2),
            URLQueryItem(name: "TokenName", value: tokenName),
            URLQueryItem(name: "TokenKey", value: tokenKey),
        ]
        guard let url = components.url else {
            finish("bad-url")
            return
        }
        log("=== open viewer via window.open ===")
        let escaped = url.absoluteString
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        webView.evaluateJavaScript("window.open('\(escaped)', '_blank', 'width=1024,height=768');") { [weak self] _, error in
            if let error { self?.log("open error: \(error.localizedDescription)") }
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        log("start: \(webView.url?.absoluteString ?? "?")")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let url = webView.url?.absoluteString ?? ""
        log("finish: \(url)")
        if url.contains("login.html") || url.contains("sclogin.html") {
            submitLogin()
            return
        }
        if url.contains("start.html") { return }
        if url.contains("index.html") && !url.contains("virtualconsole") {
            resolveAndLoadViewer()
            return
        }
        // On the viewer page: start it first, then inspect.
        startViewerAndInspect()
    }

    /// Drives the viewer the way its own login form does.
    ///
    /// `launchKVM(user, pass, port, ip)` is the only entry point that configures
    /// `RPViewer` and opens the WebSocket. The page stops at an idle canvas until it is
    /// called, which is exactly the "page renders but no picture" symptom.
    private func startViewerAndInspect() {
        let target = viewerWebView ?? webView
        let user = probeUser.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let pass = probePassword.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let script = """
        (function () {
          var userArg = '\(user)', passArg = '\(pass)', portArg = \(kvmPort), ipArg = '\(config.host)';
          var out = { hasLaunchKVM: typeof launchKVM, hasViewer: typeof htmlViewer };
          try {
            launchKVM(userArg, passArg, String(portArg), ipArg);
            out.called = true;
          } catch (e) {
            out.error = String(e);
          }
          return JSON.stringify(out);
        })();
        """
        target.evaluateJavaScript(script) { [weak self] result, error in
            guard let self else { return }
            if let error {
                self.log("launchKVM error: \(error.localizedDescription)")
            } else {
                self.log("launchKVM result: \(result ?? "(nil)")")
            }
            // Give the socket time to open and the first frame to arrive.
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                self.inspectViewer()
            }
        }
    }

    private func inspectViewer() {
        let target = viewerWebView ?? webView
        let script = """
        (function () {
          var buttons = [];
          var nodes = document.querySelectorAll('button,a,div[onclick],span[onclick],img[onclick],td[onclick]');
          for (var i = 0; i < nodes.length; i++) {
            var n = nodes[i];
            var text = (n.innerText || n.value || n.title || n.alt || '').trim();
            var onclick = (n.getAttribute('onclick') || '').slice(0, 60);
            var id = n.id || '';
            if (text || onclick) {
              buttons.push({ id: id, text: text.slice(0, 30), onclick: onclick });
            }
          }
          return JSON.stringify({
            buttons: buttons.slice(0, 40),
            canvas: (function () {
              var c = document.getElementById('kvmCanvas');
              return c ? { w: c.width, h: c.height } : null;
            })(),
            htmlViewerKeys: (window.htmlViewer && typeof window.htmlViewer === 'object')
              ? Object.keys(window.htmlViewer).slice(0, 30) : null,
            sockets: window.__probeSockets || []
          });
        })();
        """
        target.evaluateJavaScript(script) { [weak self] result, error in
            guard let self else { return }
            if let error {
                self.log("inspect error: \(error.localizedDescription)")
            } else {
                self.log("controls: \(result ?? "(nil)")")
            }
            self.finish("viewer-inspected")
        }
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            log("TLS \(challenge.protectionSpace.host):\(challenge.protectionSpace.port) -> accept")
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        log("fail: \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        log("provfail: \(webView.url?.absoluteString ?? "?") \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let url = navigationAction.request.url?.absoluteString ?? "?"
        log("POPUP requested: \(url)")
        // Returning a real web view preserves window.opener; returning nil would make
        // the page load in the same view with no opener and crash immediately.
        log("popup: configuration received")
        // Registering the same handler name twice raises an NSException, and the popup
        // configuration may already carry one inherited from the parent.
        configuration.userContentController.removeScriptMessageHandler(forName: "viewerprobe")
        configuration.userContentController.add(self, name: "viewerprobe")
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.tapScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        let child = WKWebView(frame: webView.bounds, configuration: configuration)
        child.navigationDelegate = self
        child.uiDelegate = self
        viewerWebView = child
        // A popup needs its own window: moving it into the parent's window detaches the
        // opener's frame tree and the viewer loses access to top.localeObj again.
        let popupWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1024, height: 768),
            styleMask: [.titled, .resizable, .closable],
            backing: .buffered,
            defer: false
        )
        popupWindow.title = "iDRAC console"
        popupWindow.contentView = child
        popupWindow.makeKeyAndOrderFront(nil)
        viewerWindow = popupWindow
        log("popup: child window shown, returning child")
        return child
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        log("[page] \(message.body)")
    }
}

let host = ProcessInfo.processInfo.environment["IDRAC_HOST"] ?? ""
let user = ProcessInfo.processInfo.environment["IDRAC_USER"] ?? ""
let password = ProcessInfo.processInfo.environment["IDRAC_PASS"] ?? ""

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let probe = ViewerProbe(config: ViewerConfig(host: host, user: user, password: password))
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
probe.window = window
window.contentView = probe.view
window.makeKeyAndOrderFront(nil)
DispatchQueue.main.async { probe.start() }
DispatchQueue.main.asyncAfter(deadline: .now() + 75) {
    FileHandle.standardError.write(Data("=== TIMEOUT ===\n".utf8))
    exit(3)
}
app.run()
