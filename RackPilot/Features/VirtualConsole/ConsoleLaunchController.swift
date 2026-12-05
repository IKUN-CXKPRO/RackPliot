// SPDX-License-Identifier: Apache-2.0
//
//  ConsoleLaunchController.swift
//  RackPilot
//
//  Drives the iDRAC7 web session inside a WKWebView and builds the HTML5 viewer URL.
//
//  Why this exists instead of "open /vKVM.html":
//    * `/vKVM.html` does not exist on iDRAC7 2.65.65.65 (verified: HTTP 404).
//    * The real viewer is `virtualconsolehtml5.html`, opened by `launchConsole()` in
//      `LaunchConsole.jsesp` with nine query parameters taken from the live session.
//    * A login is only successful when `authResult == 0`; `status == ok` is returned
//      for wrong passwords as well, so checking `forwardUrl` alone silently produced
//      a token-less navigation that bounced straight back to the login page.
//    * `fetch()` is blocked by the page CSP (`connect-src 'self'`), which is what
//      surfaced as "Load failed" in the first implementation. XMLHttpRequest works.
//

import Foundation
import WebKit

/// Result of a console launch attempt.
enum ConsoleLaunchOutcome {
    case ready(URL)
    case failed(String)
}

/// Owns the WKWebView used to establish a web session and resolve launch parameters.
@MainActor
final class ConsoleLaunchController: NSObject {
    private let profile: ConnectionProfile
    private let password: String
    private let webView: WKWebView
    private var continuation: CheckedContinuation<ConsoleLaunchOutcome, Never>?
    private var didSubmitLogin = false
    private var hasFinished = false
    private var timeoutTask: Task<Void, Never>?

    /// Tokens resolved from the authenticated page's globals.
    private var st2 = ""
    private var tokenName = ""
    private var tokenKey = ""
    private var aimSession = ""
    private var kvmPort = 10203
    private var pluginType = 2
    private var canAttachMedia = false
    private var canUseConsole = false
    private var hostName = ""

    /// Configuration shared with the viewer web view.
    ///
    /// The login cookie lives in this configuration's data store, so the viewer must
    /// be created from the very same store or it lands on the login page again.
    let configuration: WKWebViewConfiguration

    init(profile: ConnectionProfile, password: String) {
        self.profile = profile
        self.password = password

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        self.configuration = configuration
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    var view: WKWebView { webView }

    // MARK: - Launch

    /// Establishes a web session and returns the viewer URL to display.
    ///
    /// The flow mirrors the browser exactly:
    /// `index.html` -> `start.html` -> `login.html` -> POST `/data/login` ->
    /// `index.html?ST1=..,ST2=..` -> read session globals -> build viewer URL.
    func launch(timeout: TimeInterval = 45) async -> ConsoleLaunchOutcome {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                self.finish(.failed("启动超时（\(Int(timeout)) 秒）。请检查 iDRAC 是否可达。"))
            }
            guard let base = profile.baseURL else {
                finish(.failed("连接配置无效。"))
                return
            }
            webView.load(URLRequest(url: base.appendingPathComponent("index.html")))
        }
    }

    private func finish(_ outcome: ConsoleLaunchOutcome) {
        guard !hasFinished else { return }
        hasFinished = true
        timeoutTask?.cancel()
        timeoutTask = nil
        continuation?.resume(returning: outcome)
        continuation = nil
    }

    // MARK: - Login

    /// Submits credentials using the protocol reverse engineered from `login.html`.
    private func submitLogin() {
        guard !didSubmitLogin else { return }
        didSubmitLogin = true

        let script = """
        const xhr = (method, url, body) => new Promise((resolve) => {
          const x = new XMLHttpRequest();
          x.open(method, url, true);
          if (body) x.setRequestHeader('Content-Type', 'application/x-www-form-urlencoded');
          x.onreadystatechange = function () {
            if (x.readyState === 4) resolve({ status: x.status, text: x.responseText });
          };
          x.onerror = function () { resolve({ status: 0, text: 'XHR-ERROR' }); };
          x.send(body || null);
        });
        // The login page always calls GET /data/logout first (session fixation mitigation).
        await xhr('GET', '/data/logout', null);
        const body = 'user=' + encodeURIComponent(user) + '&password=' + encodeURIComponent(password);
        const response = await xhr('POST', '/data/login', body);
        const pick = (tag) => {
          const m = response.text.match(new RegExp('<' + tag + '>([^<]*)</' + tag + '>'));
          return m ? m[1] : '';
        };
        return JSON.stringify({
          httpStatus: response.status,
          authResult: pick('authResult'),
          forwardUrl: pick('forwardUrl'),
          errorMsg: pick('errorMsg')
        });
        """

        webView.callAsyncJavaScript(
            script,
            arguments: ["user": profile.username, "password": password],
            in: nil,
            in: .page
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(value):
                self.handleLoginResult((value as? String) ?? "")
            case let .failure(error):
                // `callAsyncJavaScript` awaits the promise, so no unsupported value
                // is ever bridged and the "unsupported result type" error cannot occur.
                self.finish(.failed("自动登录失败：\(error.localizedDescription)"))
            }
        }
    }

    private func handleLoginResult(_ json: String) {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            finish(.failed("自动登录失败：登录响应无法解析。"))
            return
        }
        let authResult = object["authResult"] as? String ?? ""
        guard authResult == "0" else {
            let message = object["errorMsg"] as? String ?? ""
            if authResult == "5" {
                finish(.failed("iDRAC 会话数已达上限（RAC0218）。请在「会话管理」中释放不再使用的会话。"))
            } else {
                finish(.failed("自动登录失败：iDRAC 拒绝登录（authResult=\(authResult)）。\(message)"))
            }
            return
        }
        let forward = object["forwardUrl"] as? String ?? ""
        guard let base = profile.baseURL,
              let url = URL(string: forward, relativeTo: base)?.absoluteURL else {
            finish(.failed("自动登录失败：登录响应缺少跳转地址。"))
            return
        }
        webView.load(URLRequest(url: url))
    }

    // MARK: - Parameter resolution

    /// Reads the session globals and properties the viewer URL needs.
    private func resolveParameters() {
        let script = """
        const xhr = (url, headers) => new Promise((resolve) => {
          const x = new XMLHttpRequest();
          x.open('GET', url, true);
          if (headers) { for (const k in headers) x.setRequestHeader(k, headers[k]); }
          x.onreadystatechange = function () {
            if (x.readyState === 4) resolve(x.status === 200 ? x.responseText : '');
          };
          x.onerror = function () { resolve(''); };
          x.send(null);
        });
        // These endpoints require the ST2 header, exactly as the web UI sends it.
        const headers = { 'ST2': top.TOKEN_VALUE, 'X_SYSMGMT_OPTIMIZE': 'true' };
        const intProps = await xhr('/session?aimGetIntProp=rp_int_apcp_port,gui_kvm_plugin_type', headers);
        const ssnVars = await xhr('/session?getSsnVar=aimSession,accessConsoleRedirection,accessVirtualMedia', headers);
        const boolProps = await xhr('/session?aimGetBoolProp=vmedia_bool_enabled', headers);
        const strProps = await xhr('/session?aimGetProp=hostname', headers);
        const parse = (t) => { try { return JSON.parse(t); } catch (e) { return {}; } };
        const ip = parse(intProps).aimGetIntProp || {};
        const sv = parse(ssnVars).getSsnVar || {};
        const bp = parse(boolProps).aimGetBoolProp || {};
        const sp = parse(strProps).aimGetProp || {};
        return JSON.stringify({
          st2: String(top.TOKEN_VALUE || ''),
          tokenName: String(top.TOKEN_NAME1 || ''),
          tokenKey: String(top.TOKEN_VALUE1 || ''),
          aimSession: String(sv.aimSession || ''),
          kvmPort: Number(ip.rp_int_apcp_port || 5900),
          pluginType: Number(ip.gui_kvm_plugin_type || 2),
          canConsole: String(sv.accessConsoleRedirection || '0') === '1',
          canMedia: String(sv.accessVirtualMedia || '0') === '1',
          mediaEnabled: String(bp.vmedia_bool_enabled || 'false') === 'true',
          hostName: String(sp.hostname || '')
        });
        """

        webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(value):
                self.buildViewerURL(from: (value as? String) ?? "")
            case let .failure(error):
                self.finish(.failed("读取控制台启动参数失败：\(error.localizedDescription)"))
            }
        }
    }

    private func buildViewerURL(from json: String) {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            finish(.failed("控制台启动参数无法解析。"))
            return
        }

        st2 = object["st2"] as? String ?? ""
        tokenName = object["tokenName"] as? String ?? ""
        tokenKey = object["tokenKey"] as? String ?? ""
        aimSession = object["aimSession"] as? String ?? ""
        kvmPort = object["kvmPort"] as? Int ?? 5900
        pluginType = object["pluginType"] as? Int ?? 2
        canUseConsole = object["canConsole"] as? Bool ?? false
        canAttachMedia = (object["canMedia"] as? Bool ?? false) && (object["mediaEnabled"] as? Bool ?? false)
        hostName = object["hostName"] as? String ?? ""

        guard canUseConsole else {
            finish(.failed("当前账户没有「访问控制台重定向」权限。"))
            return
        }
        guard pluginType == 2 else {
            finish(.failed("iDRAC 当前控制台插件类型为 \(pluginType)，不是 HTML5。请在 iDRAC Web 中将插件类型设置为 HTML5。"))
            return
        }

        let tokens = WebSessionTokens(st2: st2, tokenName: tokenName, tokenKey: tokenKey, aimSession: aimSession)
        guard tokens.isComplete else {
            finish(.failed("控制台启动参数不完整（缺少会话令牌）。"))
            return
        }

        let parameters = ConsoleLaunchParameters(
            kvmPort: kvmPort,
            pluginType: pluginType,
            virtualMediaPrivilege: canAttachMedia,
            title: hostName.isEmpty ? profile.host : hostName,
            language: "en",
            tokens: tokens
        )
        guard let url = parameters.viewerURL(host: profile.host) else {
            finish(.failed("无法构造控制台地址。"))
            return
        }
        finish(.ready(url))
    }

    /// Releases the web session created for the console.
    ///
    /// Called when the console window closes; leaking it blocks other logins.
    func releaseSession() {
        webView.evaluateJavaScript("""
        try {
          const x = new XMLHttpRequest();
          x.open('GET', '/data/logout', true);
          x.send(null);
        } catch (e) {}
        """) { _, _ in }
        webView.stopLoading()
    }
}

// MARK: - WKNavigationDelegate

extension ConsoleLaunchController: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            guard !hasFinished else { return }
            let url = webView.url?.absoluteString ?? ""
            // Submit only once the real login page has loaded. Submitting from
            // start.html races its own redirect and aborts the script context.
            if url.contains("login.html") || url.contains("sclogin.html") {
                submitLogin()
                return
            }
            if url.contains("start.html") {
                return
            }
            if url.contains("index.html") {
                resolveParameters()
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated {
            finish(.failed("页面加载失败：\(error.localizedDescription)"))
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated {
            finish(.failed("无法打开 iDRAC 页面：\(error.localizedDescription)"))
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
            if CertificateTrustStore.shared.isTrusted(fingerprint, for: profile.host) {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                finish(.failed("iDRAC 证书指纹未受信任，请先在主窗口确认证书。"))
            }
        }
    }
}

// MARK: - WKUIDelegate

extension ConsoleLaunchController: WKUIDelegate {
    /// The viewer may open popups; loading them in the same view keeps the session cookie.
    nonisolated func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        webView.load(navigationAction.request)
        return nil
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
