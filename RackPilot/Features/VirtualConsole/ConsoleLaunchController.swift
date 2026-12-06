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
//  4. Call `launchKVM(user, pass, port, ip)` in the popup. The viewer renders its
//     toolbar but never opens a socket until this is called - it expects to be started
//     from its own login form, which is why a hand-built URL left a blank canvas.
//     The socket it opens is `wss://<host>:<kvmPort>/`.
//

import Foundation
import WebKit

/// Progress of a console launch.
enum ConsoleLaunchPhase: Equatable {
    case loggingIn
    case openingViewer
    case connecting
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

    /// Guards against starting the viewer twice.
    ///
    /// A second `connectRPViewer()` call tears down the first session (the page ends up
    /// with sockets closing at 1006), and `didFinish` can fire more than once.
    private var hasStartedViewer = false

    /// Viewer pages opened after the first one.
    ///
    /// The viewer re-opens itself once the session is established, and it is that second
    /// window that reports `bLaunchViewer = true` and receives video frames. The first
    /// window renders the toolbar but never connects, which is what produced a blank
    /// console.
    private var viewerCandidates: [WKWebView] = []
    private var isPromoted = false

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
        setPhase(.loggingIn)
        guard let base = profile.baseURL else {
            setPhase(.failed("连接配置无效。"))
            return
        }
        webView.load(URLRequest(url: base.appendingPathComponent("index.html")))
    }

    private func setPhase(_ new: ConsoleLaunchPhase) {
        phase = new
        onPhaseChange?(new)
    }

    /// Ends the console session.
    func release() {
        hasStartedViewer = false
        isPromoted = false
        viewerCandidates.removeAll()
        for window in auxiliaryWindows {
            window.orderOut(nil)
        }
        auxiliaryWindows.removeAll()
        viewerWebView?.evaluateJavaScript("try { closeMe(); } catch (e) {}") { _, _ in }
        viewerWebView?.stopLoading()
        viewerWebView?.removeFromSuperview()
        viewerWebView = nil
        webView.evaluateJavaScript("try { const x = new XMLHttpRequest(); x.open('GET','/data/logout',true); x.send(null); } catch (e) {}") { _, _ in }
        webView.stopLoading()
    }

    // MARK: - Login

    private func submitLogin() {
        guard !didSubmitLogin else { return }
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
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            setPhase(.failed("控制台参数无法解析。"))
            return
        }
        let st2 = object["st2"] as? String ?? ""
        let tokenName = object["tokenName"] as? String ?? ""
        let tokenKey = object["tokenKey"] as? String ?? ""
        let aimSession = object["aimSession"] as? String ?? ""
        kvmPort = object["kvmPort"] as? Int ?? 5900
        hostName = object["hostName"] as? String ?? ""

        guard !st2.isEmpty, !aimSession.isEmpty else {
            setPhase(.failed("控制台启动参数不完整（缺少会话令牌）。"))
            return
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = profile.host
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
        webView.evaluateJavaScript("window.open('\(url.absoluteString)', '_blank', 'width=1280,height=800');") { [weak self] _, error in
            if let error {
                self?.setPhase(.failed("无法打开控制台窗口：\(error.localizedDescription)"))
            }
        }
    }

    /// Starts the viewer, which is what actually opens the video socket.
    ///
    /// `launchKVM` sizes the canvas from `canvasParentDiv.clientWidth/Height`. That
    /// element is still 0×0 right after the popup finishes loading, because SwiftUI has
    /// not laid the container out yet, so starting immediately produced a 0×0 canvas
    /// and a blank console. The call is therefore delayed until the container reports a
    /// usable size.
    private func startViewer(in viewer: WKWebView) {
        guard !hasStartedViewer else { return }
        hasStartedViewer = true
        setPhase(.connecting)
        // NOTE: this body is evaluated *inside* a function by `callAsyncJavaScript`,
        // so wrapping it in an IIFE would discard the return value. Return directly.
        let script = """
          if (typeof launchKVM !== 'function') { return 'no-launchKVM'; }
          var holder = document.getElementById('canvasParentDiv');
          if (!holder) { return 'no-canvas-holder'; }
          // Do NOT restyle canvasParentDiv: the page lays out its own toolbar and
          // canvas area, and overriding the size pushed the canvas outside the visible
          // region (a blank white window). Only require that layout has happened.
          var w = holder.clientWidth;
          var h = holder.clientHeight;
          if (!(w > 0 && h > 0)) { return 'zero-size'; }

          // launchKVM() is used rather than calling the RPViewer setters directly: it is
          // the only path that registers the ~20 registerRP*Callback handlers the
          // viewer's state machine needs. Without them the socket opens and is dropped
          // with code 1006 and the session never reports RUNNING.
          //
          // It must be called exactly once: the function flips its module-level
          // bLaunchViewer flag and a second call tears the session down instead.
          launchKVM(userArg, passArg, String(portArg), hostArg);
          return 'started:' + w + 'x' + h;
        """

        let arguments: [String: Any] = [
            "userArg": profile.username,
            "passArg": password,
            "portArg": kvmPort,
            "hostArg": profile.host,
        ]

        // Retry until the page reports a non-zero viewport, then start once.
        func attempt(_ remaining: Int) {
            viewer.evaluateJavaScript("JSON.stringify({w: window.innerWidth, h: window.innerHeight})") { [weak self] sizeResult, _ in
                guard let self else { return }
                let size = (sizeResult as? String) ?? ""
                let usable = !size.contains("\"w\":0") && !size.isEmpty && size != "null"
                guard usable || remaining <= 0 else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        attempt(remaining - 1)
                    }
                    return
                }
                viewer.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { result in
                    switch result {
                    case let .success(value):
                        if let text = value as? String, text.hasPrefix("started") {
                            self.pollForFrames(in: viewer, remaining: 40)
                        } else {
                            self.setPhase(.failed("启动控制台失败：\(value as? String ?? "未知错误")"))
                        }
                    case let .failure(error):
                        self.setPhase(.failed("启动控制台失败：\(error.localizedDescription)"))
                    }
                }
            }
        }
        attempt(25)
    }

    /// Reports whether the server is actually sending video.
    ///
    /// A running session with no picture means the iDRAC has no signal to capture, not
    /// that the viewer failed - the two need very different next steps, so the status
    /// line distinguishes them.
    private func detectVideoSignal(in viewer: WKWebView) {
        let script = """
        (function () {
          var canvas = document.getElementById('kvmCanvas');
          var text = document.body ? document.body.innerText : '';
          var noSignal = /无信号|no[ ]*signal/i.test(text);
          return JSON.stringify({
            noSignal: noSignal,
            w: canvas ? canvas.width : 0,
            h: canvas ? canvas.height : 0
          });
        })();
        """
        viewer.evaluateJavaScript(script) { [weak self] result, _ in
            guard let self, let text = result as? String, text.contains("\"noSignal\":true") else { return }
            self.setPhase(.noSignal)
        }
    }

    /// Promotes whichever viewer window actually reaches a running session.
    ///
    /// The viewer opens more than one window with the same URL; only the one whose
    /// `bLaunchViewer` turns true has a live video session, so that is the one to show.
    private func watchForLiveViewer() {
        guard !isPromoted, !viewerCandidates.isEmpty else { return }
        for candidate in viewerCandidates {
            candidate.evaluateJavaScript("typeof bLaunchViewer !== 'undefined' && !!bLaunchViewer") { [weak self] result, _ in
                guard let self, !self.isPromoted else { return }
                if let live = result as? Bool, live {
                    self.isPromoted = true
                    self.viewerWebView = candidate
                    self.onViewerCreated?(candidate)
                    self.setPhase(.streaming)
                    // The promoted view leaves an off-screen window, so give the page a
                    // resize it can observe and take keyboard focus: without both, the
                    // canvas keeps its old geometry and key events go nowhere.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        candidate.window?.makeFirstResponder(candidate)
                        candidate.evaluateJavaScript("window.dispatchEvent(new Event('resize'));")
                    }
                    self.detectVideoSignal(in: candidate)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            self.watchForLiveViewer()
        }
    }

    /// Watches the canvas until it receives a real frame.
    ///
    /// The viewer starts at the HTML default size and only grows once video data
    /// arrives, so a canvas larger than that default is a reliable "frames flowing"
    /// signal and lets the status line stop saying "connecting".
    private func pollForFrames(in viewer: WKWebView, remaining: Int) {
        guard remaining > 0 else {
            setPhase(.failed("控制台已连接，但未收到画面数据。请确认 iDRAC 的远程控制已启用。"))
            return
        }
        // The page sets bLaunchViewer = true only once the session is RUNNING, which is
        // the reliable "picture is live" signal. Canvas size alone is misleading: it is
        // already the right size before any frame arrives.
        let script = """
        (function () {
          var c = document.getElementById('kvmCanvas');
          return JSON.stringify({
            running: (typeof bLaunchViewer !== 'undefined') ? !!bLaunchViewer : false,
            w: c ? c.width : 0,
            h: c ? c.height : 0,
            sockets: (window.__rackpilotSocketStates || []).join(',')
          });
        })();
        """
        viewer.evaluateJavaScript(script) { [weak self] result, _ in
            guard let self else { return }
            let text = (result as? String) ?? ""
            if text.contains("\"running\":true") {
                self.setPhase(.streaming)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.pollForFrames(in: viewer, remaining: remaining - 1)
            }
        }
    }
}

// MARK: - WKNavigationDelegate

extension ConsoleLaunchController: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated {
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
            // The popup finished loading; start the viewer.
            startViewer(in: webView)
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
            let url = navigationAction.request.url?.absoluteString ?? ""
            let child = WKWebView(frame: webView.bounds, configuration: configuration)
            child.navigationDelegate = self
            child.uiDelegate = self
            if viewerWebView == nil {
                viewerWebView = child
                onViewerCreated?(child)
                return child
            }
            // A second viewer page is a candidate for the live session; park it but keep
            // watching it.
            if url.contains("virtualconsolehtml5.html") {
                viewerCandidates.append(child)
                watchForLiveViewer()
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
