// SPDX-License-Identifier: Apache-2.0
//
//  ConsoleLaunchController.swift
//  RackPilot
//
//  Brings up the iDRAC7 HTML5 console inside a WKWebView.
//
//  The launch sequence, reconstructed from the device's own JavaScript and verified
//  against a live R720xd (iDRAC7 2.65.65.65):
//
//  1. Log in through the web UI (`/data/logout`, then POST `/data/login`; only
//     `authResult == 0` means success).
//  2. Read `st2`, `st1`, `aimSession` and `rp_int_apcp_port` from the session.
//  3. Open `virtualconsolehtml5.html` with `window.open`. The viewer reads
//     `window.opener.top.localeObj` at load time, so it must be a real popup; loading
//     it in the same web view leaves `opener` null and the page throws immediately.
//  4. Let the viewer's onload workflow request temporary credentials and start KVM.
//     Observe its protocol callbacks; bLaunchViewer is only a launch toggle.
//

import Foundation
import WebKit

/// Progress of a console launch.
enum ConsoleLaunchPhase: Equatable {
    case loggingIn
    case openingViewer
    case connecting
    case waitingForVideo
    case streaming
    /// Connected, but the server is not producing a video signal.
    case noSignal
    case failed(String)
}

@MainActor
final class ConsoleLaunchController: NSObject {
    private let profile: ConnectionProfile
    private let password: String
    private let webView: WKWebView
    private var didSubmitLogin = false
    private var phase: ConsoleLaunchPhase = .loggingIn

    /// Viewer popup, handed to the UI once WebKit creates it.
    private(set) var viewerWebView: WKWebView?

    /// Auxiliary windows the viewer opens.
    ///
    /// After starting, the viewer opens `https://<host>:<kvmPort>/index.html` to confirm
    /// the remote-presence certificate. That window must load (the confirmation is the
    /// load itself) but must not replace the console, so it is parked in its own
    /// off-screen window.
    private var auxiliaryWindows: [NSWindow] = []

    private var released = false
    private var didOpenViewer = false

    /// Called when the viewer web view exists and can be displayed.
    var onViewerCreated: ((WKWebView) -> Void)?
    /// Called whenever the phase changes.
    var onPhaseChange: ((ConsoleLaunchPhase) -> Void)?

    // Values resolved from the authenticated session.
    private var kvmPort = 5900
    private var hostName = ""

    init(profile: ConnectionProfile, password: String) {
        self.profile = profile
        self.password = password
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        configuration.userContentController.addUserScript(WKUserScript(
            source: ConsolePageBridge.observationScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    /// The hidden host view that keeps the popup's opener relationship alive.
    var hostWebView: WKWebView { webView }

    var currentPhase: ConsoleLaunchPhase { phase }

    // MARK: - Launch

    func launch() {
        guard !released else { return }
        onPhaseChange?(.loggingIn)
        guard let base = profile.baseURL else {
            setPhase(.failed("连接配置无效。"))
            return
        }
        webView.load(URLRequest(url: base.appendingPathComponent("index.html")))
    }

    private func setPhase(_ new: ConsoleLaunchPhase) {
        guard !released else { return }
        guard phase != new else { return }
        phase = new
        onPhaseChange?(new)
    }

    /// Ends the console session.
    func release() {
        released = true
        for window in auxiliaryWindows {
            (window.contentView as? WKWebView)?.stopLoading()
            window.contentView = nil
            window.close()
        }
        auxiliaryWindows.removeAll()
        if let viewer = viewerWebView {
            viewer.stopLoading()
            viewer.evaluateJavaScript("try { disconnectKVM(); } catch (e) {}") { _, _ in
                viewer.loadHTMLString("<html></html>", baseURL: nil)
            }
        }
        viewerWebView?.removeFromSuperview()
        viewerWebView = nil
        webView.stopLoading()
        webView.callAsyncJavaScript("try { await fetch('/data/logout', {credentials: 'same-origin'}); } catch (e) {}",
                                    arguments: [:], in: nil, in: .page) { [host = webView] _ in
            host.loadHTMLString("<html></html>", baseURL: nil)
        }
    }

    // MARK: - Login

    private func submitLogin() {
        guard !released, !didSubmitLogin else { return }
        didSubmitLogin = true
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
        return JSON.stringify({ authResult: pick('authResult'), forwardUrl: pick('forwardUrl'), errorMsg: pick('errorMsg') });
        """
        webView.callAsyncJavaScript(script, arguments: ["user": profile.username, "password": password], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(value):
                self.handleLogin((value as? String) ?? "")
            case let .failure(error):
                self.setPhase(.failed("自动登录失败：\(error.localizedDescription)"))
            }
        }
    }

    private func handleLogin(_ json: String) {
        guard !released else { return }
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            setPhase(.failed("登录响应无法解析。"))
            return
        }
        let authResult = object["authResult"] as? String ?? ""
        guard authResult == "0" else {
            if authResult == "5" {
                setPhase(.failed("iDRAC 会话数已达上限（RAC0218）。请在「会话管理」中释放不再使用的会话。"))
            } else {
                setPhase(.failed("iDRAC 拒绝登录（authResult=\(authResult)）：\(object["errorMsg"] as? String ?? "")"))
            }
            return
        }
        guard let base = profile.baseURL,
              let forward = object["forwardUrl"] as? String,
              let url = URL(string: forward, relativeTo: base)?.absoluteURL else {
            setPhase(.failed("登录响应缺少跳转地址。"))
            return
        }
        setPhase(.openingViewer)
        webView.load(URLRequest(url: url))
    }

    // MARK: - Viewer

    /// Reads the values the viewer URL needs, then opens it as a popup.
    private func openViewer() {
        guard !released, !didOpenViewer else { return }
        didOpenViewer = true
        let script = """
        const xhr = (url, headers) => new Promise((resolve) => {
          const x = new XMLHttpRequest();
          x.open('GET', url, true);
          if (headers) { for (const k in headers) x.setRequestHeader(k, headers[k]); }
          x.onreadystatechange = function () { if (x.readyState === 4) resolve(x.status === 200 ? x.responseText : ''); };
          x.onerror = function () { resolve(''); };
          x.send(null);
        });
        const headers = { 'ST2': top.TOKEN_VALUE, 'X_SYSMGMT_OPTIMIZE': 'true' };
        const ip = await xhr('/session?aimGetIntProp=rp_int_apcp_port', headers);
        const sv = await xhr('/session?getSsnVar=aimSession', headers);
        const sp = await xhr('/session?aimGetProp=hostname', headers);
        const parse = (t) => { try { return JSON.parse(t); } catch (e) { return {}; } };
        return JSON.stringify({
          st2: String(top.TOKEN_VALUE || ''),
          tokenName: String(top.TOKEN_NAME1 || ''),
          tokenKey: String(top.TOKEN_VALUE1 || ''),
          aimSession: String((parse(sv).getSsnVar || {}).aimSession || ''),
          kvmPort: Number((parse(ip).aimGetIntProp || {}).rp_int_apcp_port || 5900),
          hostName: String((parse(sp).aimGetProp || {}).hostname || '')
        });
        """
        webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(value):
                self.buildAndOpen((value as? String) ?? "{}")
            case let .failure(error):
                self.setPhase(.failed("读取控制台参数失败：\(error.localizedDescription)"))
            }
        }
    }

    private func buildAndOpen(_ json: String) {
        guard !released else { return }
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            setPhase(.failed("控制台参数无法解析。"))
            return
        }
        let st2 = object["st2"] as? String ?? ""
        let tokenName = object["tokenName"] as? String ?? ""
        let tokenKey = object["tokenKey"] as? String ?? ""
        let aimSession = object["aimSession"] as? String ?? ""
        // Prefer the configured port: behind a port forward the reachable public port
        // differs from the value the device reports for its own interface.
        kvmPort = profile.consolePort > 0 ? profile.consolePort : (object["kvmPort"] as? Int ?? 10203)
        hostName = object["hostName"] as? String ?? ""

        guard !st2.isEmpty, !aimSession.isEmpty else {
            setPhase(.failed("控制台启动参数不完整（缺少会话令牌）。"))
            return
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = profile.host
        components.port = profile.port
        components.path = "/virtualconsolehtml5.html"
        components.queryItems = [
            URLQueryItem(name: "ipAddr", value: profile.host),
            URLQueryItem(name: "kvmPort", value: String(kvmPort)),
            URLQueryItem(name: "vmPriv", value: "false"),
            URLQueryItem(name: "title", value: hostName.isEmpty ? profile.host : hostName),
            // `lang` selects the viewer's own resource table, which `assignLocale()`
            // reads to build `strLanguage`. iDRAC7 only ships a subset of locales and an
            // unknown value leaves `strLanguage` undefined, which aborts `launchKVM`
            // partway through. The on-screen text comes from the opener's `localeObj`
            // (the iDRAC session language, already Chinese), so `en` here keeps the UI
            // Chinese while guaranteeing a locale table exists.
            URLQueryItem(name: "lang", value: "en"),
            URLQueryItem(name: "aimSession", value: aimSession),
            URLQueryItem(name: "ST2", value: st2),
            URLQueryItem(name: "TokenName", value: tokenName),
            URLQueryItem(name: "TokenKey", value: tokenKey),
        ]
        guard let url = components.url else {
            setPhase(.failed("无法构造控制台地址。"))
            return
        }
        webView.evaluateJavaScript("window.open('\(url.absoluteString)', '_blank', 'width=1280,height=800'); void 0;") { [weak self] _, error in
            if let error {
                self?.setPhase(.failed("无法打开控制台窗口：\(error.localizedDescription)"))
            }
        }
    }

    /// Monitor the protocol continuously, including disconnects after a successful login.
    private func observeViewer(_ viewer: WKWebView, attempts: Int = 0) {
        guard !released, viewer === viewerWebView else { return }
        viewer.evaluateJavaScript("JSON.stringify(window.__rackpilotConsoleState || {})") { [weak self, weak viewer] result, _ in
            guard let self, let viewer, !self.released, viewer === self.viewerWebView else { return }
            if let text = result as? String, let data = text.data(using: .utf8),
               let state = try? JSONDecoder().decode(ConsolePageState.self, from: data) {
                if let message = state.failure {
                    self.setPhase(.failed(message))
                } else if state.running && state.noSignal {
                    self.setPhase(.noSignal)
                } else if state.running && state.hasVideo {
                    self.setPhase(.streaming)
                } else if state.running {
                    self.setPhase(.waitingForVideo)
                } else if attempts >= 60 {
                    self.setPhase(.failed("视频会话未连接，请检查远程控制权限、会话共享及证书。"))
                } else {
                    self.setPhase(.connecting)
                }
            } else if attempts >= 60 {
                self.setPhase(.failed("无法读取控制台状态，请重新连接。"))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak viewer] in
                guard let viewer else { return }
                self?.observeViewer(viewer, attempts: attempts + 1)
            }
        }
    }

}

// MARK: - WKNavigationDelegate

extension ConsoleLaunchController: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            guard !released else { return }
            let url = webView.url?.absoluteString ?? ""
            if webView === self.webView {
                if url.contains("login.html") || url.contains("sclogin.html") {
                    submitLogin()
                    return
                }
                if url.contains("start.html") { return }
                if url.contains("index.html") {
                    openViewer()
                }
                return
            }
            if webView === viewerWebView {
                setPhase(.connecting)
                observeViewer(webView)
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        MainActor.assumeIsolated {
            setPhase(.failed("页面加载失败：\(error.localizedDescription)"))
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // -999 is NSURLErrorCancelled and happens routinely here: opening the viewer
        // popup interrupts the host page's own navigation. Reporting it as a failure
        // hid the real state behind a bogus error message.
        if (error as NSError).code == NSURLErrorCancelled { return }
        MainActor.assumeIsolated {
            setPhase(.failed("无法打开 iDRAC 页面：\(error.localizedDescription)"))
        }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        MainActor.assumeIsolated {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust,
                  let fingerprint = CertificateInspector.fingerprint(for: trust) else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            if CertificateTrustStore.shared.isTrusted(fingerprint, for: challenge.protectionSpace.host) {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                setPhase(.failed("iDRAC 证书指纹未受信任，请先在主窗口确认证书。"))
            }
        }
    }
}

// MARK: - WKUIDelegate

extension ConsoleLaunchController: WKUIDelegate {
    /// Returns a real child web view so the viewer keeps access to its opener.
    nonisolated func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        MainActor.assumeIsolated {
            guard !released else { return nil }
            // Only the viewer page belongs in the console. The certificate popup is
            // a separate origin and must never be promoted based on a launch flag.
            let child = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
            child.navigationDelegate = self
            child.uiDelegate = self
            if navigationAction.request.url?.path == "/virtualconsolehtml5.html", viewerWebView == nil {
                viewerWebView = child
                onViewerCreated?(child)
                return child
            }
            // Cap the parked windows: the viewer occasionally re-opens itself, and
            // without a limit every cycle would leave another window behind.
            guard auxiliaryWindows.count < 4 else {
                child.loadHTMLString("<html></html>", baseURL: nil)
                return child
            }
            // Secondary window (the remote-presence certificate notice). WebKit only
            // loads a popup that is attached to a window, so give it a tiny off-screen
            // one and keep it out of the user's way.
            // The window must be big enough to lay the viewer out properly: a 1x1 window
            // made the page compute a 1x1 canvas, which left the console blank and broke
            // mouse mapping and keyboard focus entirely. It is still off-screen.
            let auxWindow = NSWindow(
                contentRect: NSRect(x: -4000, y: -4000, width: 1280, height: 800),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            auxWindow.isReleasedWhenClosed = false
            auxWindow.contentView = child
            auxWindow.orderFront(nil)
            auxiliaryWindows.append(auxWindow)
            return child
        }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}
