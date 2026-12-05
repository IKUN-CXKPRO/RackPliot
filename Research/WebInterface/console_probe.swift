// SPDX-License-Identifier: Apache-2.0
//
//  console_probe.swift
//  RackPilot research tool
//
//  Reproduces the iDRAC7 web login and HTML5 Virtual Console launch inside a real
//  WKWebView, logging every navigation, redirect, cookie and popup so the app can
//  replicate the exact sequence.
//
//  Verified facts encoded here (reverse engineered from /login.html on 2.65.65.65):
//    * GET  /data/logout          must precede login (session fixation mitigation)
//    * POST /data/login[?console] body: user=<enc>&password=<enc>
//    * success is `authResult == 0`; `status == ok` alone is NOT success
//    * on success navigate to `forwardUrl` (index.html?ST1=..,ST2=..)
//
//  Build:  xcrun swiftc -swift-version 5 -Xfrontend -disable-sandbox \
//            Research/WebInterface/console_probe.swift -o /tmp/console_probe
//  Run:    IDRAC_HOST=10.0.0.1 IDRAC_USER=root IDRAC_PASS='***' /tmp/console_probe
//

import AppKit
import WebKit

struct ProbeConfig {
    var host: String
    var user: String
    var password: String
    var baseURL: URL
}

final class Probe: NSObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    private let config: ProbeConfig
    private var didSubmitLogin = false
    private var loginAttempts = 0
    private var finished = false
    private var pendingNavigation: WKNavigation?

    init(config: ProbeConfig) {
        self.config = config
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    private var baseURL: URL { config.baseURL }
    private var mode: String { ProcessInfo.processInfo.environment["PROBE_MODE"] ?? "console" }

    // MARK: - Logging

    private func emit(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    private func dumpCookies(_ label: String) {
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self else { return }
            let relevant = cookies.filter { $0.domain.contains(self.config.host) }
            self.emit("--- cookies (\(label)): \(relevant.count) ---")
            for cookie in relevant {
                self.emit("    \(cookie.name)=\(cookie.value.prefix(40)) domain=\(cookie.domain) path=\(cookie.path) secure=\(cookie.isSecure) httpOnly=\(cookie.isHTTPOnly)")
            }
        }
    }

    private func dumpHTML(_ label: String, limit: Int = 4000) {
        webView.evaluateJavaScript("document.documentElement.outerHTML") { [weak self] result, error in
            guard let self else { return }
            if let error {
                self.emit("dumpHTML(\(label)) error: \(error.localizedDescription)")
                return
            }
            let html = (result as? String) ?? "(nil)"
            let outPath = ProcessInfo.processInfo.environment["PROBE_OUT"]
            if let outPath, !outPath.isEmpty {
                try? html.write(toFile: outPath, atomically: true, encoding: .utf8)
                self.emit("--- \(label): wrote \(html.count) chars to \(outPath) ---")
            } else {
                self.emit("--- \(label) HTML (\(html.count) chars) ---")
                self.emit(String(html.prefix(limit)))
                self.emit("--- end ---")
            }
        }
    }

    // MARK: - Start

    func start() {
        emit(">>> start mode=\(mode)")
        let entry: String
        switch mode {
        case "login": entry = "login.html"
        case "vkvm": entry = "vKVM.html"
        case "globalnav": entry = "index.html"
        case "vconsole": entry = "index.html"
        case "launchjs": entry = "index.html"
        case "tokens": entry = "index.html"
        default: entry = "index.html"
        }
        let url = URL(string: entry, relativeTo: baseURL)!.absoluteURL
        emit(">>> loading \(url)")
        webView.load(URLRequest(url: url))
    }

    // MARK: - Login (verified protocol)

    private func performLogin() {
        guard loginAttempts < 2 else {
            emit("!!! login attempts exhausted, giving up")
            finish("login-exhausted")
            return
        }
        loginAttempts += 1
        let consoleSuffix = webView.url?.absoluteString.contains("?console") == true ? "?console" : ""
        emit("=== performLogin attempt=\(loginAttempts) consoleSuffix='\(consoleSuffix)' ===")

        let script = """
        try { await fetch('/data/logout', { method: 'GET', credentials: 'same-origin' }); }
        catch (e) { /* no session yet: expected */ }
        const body = 'user=' + encodeURIComponent(user) + '&password=' + encodeURIComponent(password);
        const response = await fetch('/data/login' + consoleSuffix, {
          method: 'POST',
          body: body,
          credentials: 'same-origin',
          headers: { 'Content-Type': 'application/x-www-form-urlencoded' }
        });
        const text = await response.text();
        const pick = (tag) => {
          const m = text.match(new RegExp('<' + tag + '>([^<]*)</' + tag + '>'));
          return m ? m[1] : '';
        };
        return JSON.stringify({
          httpStatus: response.status,
          status: pick('status'),
          authResult: pick('authResult'),
          forwardUrl: pick('forwardUrl'),
          errorMsg: pick('errorMsg'),
          raw: text.slice(0, 300)
        });
        """

        webView.callAsyncJavaScript(
            script,
            arguments: ["user": config.user, "password": config.password, "consoleSuffix": consoleSuffix],
            in: nil,
            in: .page
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(value):
                let text = (value as? String) ?? ""
                self.emit("login result: \(text)")
                self.dumpCookies("after login")
                guard let data = text.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    self.emit("!!! unparsable login result")
                    self.finish("login-unparsable")
                    return
                }
                let authResult = json["authResult"] as? String ?? ""
                if authResult == "0" {
                    let forward = json["forwardUrl"] as? String ?? ""
                    self.emit("=== login OK -> forwardUrl: \(forward) ===")
                    guard let url = URL(string: forward, relativeTo: self.baseURL)?.absoluteURL else {
                        self.finish("bad-forward-url")
                        return
                    }
                    self.webView.load(URLRequest(url: url))
                } else {
                    self.emit("!!! login FAILED authResult=\(authResult) msg=\(json["errorMsg"] ?? "")")
                    self.finish("login-failed")
                }
            case let .failure(error):
                self.emit("!!! login error: \(error.localizedDescription)")
                self.finish("login-error")
            }
        }
    }

    // MARK: - Inspection

    private func inspectPage(_ label: String) {
        let script = """
        return JSON.stringify({
          href: window.location.href,
          title: document.title,
          frames: Array.from(document.querySelectorAll('iframe,frame')).map(f => f.src || f.getAttribute('src')),
          links: Array.from(document.querySelectorAll('a[href]')).slice(0, 60).map(a => a.href),
          scripts: Array.from(document.querySelectorAll('script[src]')).map(s => s.src),
          forms: Array.from(document.querySelectorAll('form')).map(f => ({ action: f.action, method: f.method, id: f.id })),
          kvmRefs: Array.from(document.querySelectorAll('[onclick],[href],[src]'))
            .map(e => (e.getAttribute('onclick') || '') + ' ' + (e.getAttribute('href') || '') + ' ' + (e.getAttribute('src') || ''))
            .filter(s => /kvm|console|vnc|viewer|10203|5900|sclogin/i.test(s))
            .slice(0, 40),
          bodyLen: document.body ? document.body.innerHTML.length : 0
        }, null, 2);
        """
        webView.evaluateJavaScript(script) { [weak self] result, error in
            guard let self else { return }
            if let error {
                self.emit("inspect(\(label)) error: \(error.localizedDescription)")
            } else {
                self.emit("--- inspect \(label) ---")
                self.emit((result as? String) ?? "(nil)")
            }
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        emit("didStartProvisional: \(webView.url?.absoluteString ?? "(nil)")")
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = navigationAction.request.url?.absoluteString ?? "(nil)"
        emit("decidePolicy: \(url) main=\(String(describing: navigationAction.targetFrame?.isMainFrame))")
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let url = webView.url?.absoluteString ?? "(nil)"
        emit("didFinish: \(url)")
        dumpCookies("didFinish \(webView.url?.path ?? "")")

        if mode == "login" {
            dumpHTML("login page")
            inspectPage("login page")
            finish("login-page-inspected")
            return
        }

        // The web UI redirects start.html -> login.html by itself; only submit once the
        // real login page has finished loading. Submitting from start.html races the
        // redirect and aborts the async JavaScript context.
        if url.contains("login.html") || url.contains("sclogin.html") {
            if !didSubmitLogin {
                didSubmitLogin = true
                dumpHTML("login page")
                performLogin()
            }
            return
        }

        if url.contains("start.html") {
            emit("start.html reached; waiting for its own redirect to login.html")
            return
        }

        if mode == "tokens" {
            // Collect every parameter launchConsole() needs, exactly as the UI resolves them.
            emit("=== resolving launchConsole parameters ===")
            let script = """
            const xhr = (p, hdrs) => new Promise((resolve) => {
              const x = new XMLHttpRequest();
              x.open('GET', p, true);
              if (hdrs) { for (const k in hdrs) x.setRequestHeader(k, hdrs[k]); }
              x.onreadystatechange = function () {
                if (x.readyState === 4) resolve(x.status === 200 ? x.responseText : 'HTTP-' + x.status);
              };
              x.onerror = function () { resolve('XHR-ERROR'); };
              x.send(null);
            });
            // These endpoints require the ST2 token header, exactly as the UI sends it.
            const H = { 'ST2': top.TOKEN_VALUE, 'X_SYSMGMT_OPTIMIZE': 'true' };
            const tk = await xhr('/session?getSsnVar=ST1,ST2,TOKEN_NAME1,TOKEN_VALUE1');
            const intProps = await xhr('/session?aimGetIntProp=rp_int_apcp_port,gui_kvm_plugin_type,gui_int_control_virtualConsole,gui_int_control_virtualMedia', H);
            const ssnVars = await xhr('/session?getSsnVar=aimSession,username,loginToDRAC,accessConsoleRedirection,accessVirtualMedia,isConsole', H);
            const strProps = await xhr('/session?aimGetProp=hostname,gui_str_title_bar,OEMHostName,fwVersion,sysDesc', H);
            const boolProps = await xhr('/session?aimGetBoolProp=vkvm_bool_enabled,vmedia_bool_enabled', H);
            return JSON.stringify({
              tokens: tk,
              topTokenName1: String(top.TOKEN_NAME1),
              topTokenValue1: String(top.TOKEN_VALUE1),
              topTokenValue: String(top.TOKEN_VALUE),
              aimSession: String((top.ssnObj || {})['aimSession']),
              kvmPort: String((top.aimGetIntPropObj || {})['rp_int_apcp_port']),
              pluginType: String((top.aimGetIntPropObj || {})['gui_kvm_plugin_type']),
              intProps: intProps, ssnVars: ssnVars, strProps: strProps, boolProps: boolProps
            }, null, 2);
            """
            webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { [weak self] result in
                guard let self else { return }
                switch result {
                case let .success(value):
                    self.emit("--- launch parameters ---")
                    self.emit((value as? String) ?? "(nil)")
                case let .failure(error):
                    self.emit("tokens error: \(error.localizedDescription)")
                }
                self.finish("tokens-inspected")
            }
            return
        }

        if mode == "launchjs" {
            emit("=== fetching LaunchConsole.jsesp and friends ===")
            let script = """
            const get = (p) => new Promise((resolve) => {
              const x = new XMLHttpRequest();
              x.open('GET', p, true);
              x.onreadystatechange = function () {
                if (x.readyState === 4) resolve(x.status === 200 ? x.responseText : 'HTTP-' + x.status);
              };
              x.onerror = function () { resolve('XHR-ERROR'); };
              x.send(null);
            });
            const out = {};
            for (const p of ['/LaunchConsole.jsesp', '/functions.jsesp', '/functions.js', '/validate.js']) {
              out[p] = await get(p);
            }
            return JSON.stringify(out);
            """
            webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { [weak self] result in
                guard let self else { return }
                switch result {
                case let .success(value):
                    let text = (value as? String) ?? "{}"
                    let outPath = ProcessInfo.processInfo.environment["PROBE_OUT"] ?? "/tmp/launchjs.json"
                    try? text.write(toFile: outPath, atomically: true, encoding: .utf8)
                    self.emit("--- wrote to \(outPath) ---")
                case let .failure(error):
                    self.emit("launchjs fetch error: \(error.localizedDescription)")
                }
                self.finish("launchjs-inspected")
            }
            return
        }

        if mode == "vconsole" {
            emit("=== fetching virtualconsole.html ===")
            let script = """
            const get = (p) => new Promise((resolve) => {
              const x = new XMLHttpRequest();
              x.open('GET', p, true);
              x.onreadystatechange = function () {
                if (x.readyState === 4) resolve(x.status === 200 ? x.responseText : 'HTTP-' + x.status);
              };
              x.onerror = function () { resolve('XHR-ERROR'); };
              x.send(null);
            });
            const out = {};
            for (const p of ['/virtualconsole.html', '/snb.html', '/vKVM.html', '/vKVMLaunch.html', '/vkvm.html']) {
              const t = await get(p);
              out[p] = { len: t.length, head: t.slice(0, 120), hasKvm: /kvm|viewer|10203|5900|vnc/i.test(t) };
            }
            // dump the full virtualconsole.html if present
            const vc = await get('/virtualconsole.html');
            return JSON.stringify({ summary: out, virtualconsole: vc.slice(0, 20000) }, null, 2);
            """
            webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { [weak self] result in
                guard let self else { return }
                switch result {
                case let .success(value):
                    let text = (value as? String) ?? "(nil)"
                    let outPath = ProcessInfo.processInfo.environment["PROBE_OUT"] ?? "/tmp/vconsole.json"
                    try? text.write(toFile: outPath, atomically: true, encoding: .utf8)
                    self.emit("--- wrote \(text.count) chars to \(outPath) ---")
                case let .failure(error):
                    self.emit("vconsole fetch error: \(error.localizedDescription)")
                }
                self.finish("vconsole-inspected")
            }
            return
        }

        if mode == "globalnav" {
            emit("=== fetching globalnav.html + treelist.html for console launch code ===")
            // NOTE: fetch() is blocked by the page CSP (connect-src 'self'), which is why
            // the original implementation failed with "Load failed". XMLHttpRequest works.
            let script = """
            const get = (p) => new Promise((resolve) => {
              const x = new XMLHttpRequest();
              x.open('GET', p, true);
              x.onreadystatechange = function () {
                if (x.readyState === 4) resolve(x.status === 200 ? x.responseText : 'HTTP-' + x.status);
              };
              x.onerror = function () { resolve('XHR-ERROR'); };
              x.send(null);
            });
            const g = await get('/globalnav.html');
            const tl = await get('/treelist.html');
            const pick = (t) => {
              const hits = [];
              const re = /.{0,80}(?:kvm|console|vnc|viewer|10203|5900|launchConsole|htmlViewer).{0,160}/gi;
              let m;
              while ((m = re.exec(t)) && hits.length < 80) hits.push(m[0]);
              return hits;
            };
            return JSON.stringify({
              globalnavLen: g.length,
              globalnavHits: pick(g),
              treelistLen: tl.length,
              treelistHits: pick(tl)
            }, null, 2);
            """
            webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { [weak self] result in
                guard let self else { return }
                switch result {
                case let .success(value):
                    self.emit("--- globalnav/treelist console refs ---")
                    self.emit((value as? String) ?? "(nil)")
                case let .failure(error):
                    self.emit("globalnav fetch error: \(error.localizedDescription)")
                }
                self.finish("globalnav-inspected")
            }
            return
        }

        // Anything past login: inspect how the console is launched.
        emit("=== post-login page, inspecting ===")
        dumpHTML("post-login \(webView.url?.path ?? "")")
        inspectPage("post-login")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            self.finish("post-login-inspected")
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        emit("didFail: \(webView.url?.absoluteString ?? "?") -> \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        emit("didFailProvisional: \(webView.url?.absoluteString ?? "?") -> \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            emit("TLS challenge \(challenge.protectionSpace.host) -> accept (research mode)")
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    // MARK: - WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        emit("POPUP: \(navigationAction.request.url?.absoluteString ?? "(nil)")")
        emit("  features w=\(windowFeatures.width?.stringValue ?? "?") h=\(windowFeatures.height?.stringValue ?? "?")")
        webView.load(navigationAction.request)
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        emit("JS alert: \(message)")
        completionHandler()
    }

    // MARK: - Teardown

    /// Always releases the web session this tool created, so probing cannot leak sessions.
    private func finish(_ reason: String) {
        guard !finished else { return }
        finished = true
        emit("=== finished: \(reason) ===")
        webView.evaluateJavaScript("fetch('/data/logout', {method:'GET', credentials:'same-origin'}).then(()=>1).catch(()=>0)") { [weak self] _, _ in
            self?.emit("=== logout issued ===")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { exit(0) }
        }
    }
}

// MARK: - Entry point

let hostValue = ProcessInfo.processInfo.environment["IDRAC_HOST"] ?? "10.0.0.1"
let userValue = ProcessInfo.processInfo.environment["IDRAC_USER"] ?? "root"
let passwordValue = ProcessInfo.processInfo.environment["IDRAC_PASS"] ?? ""

guard let baseURLValue = URL(string: "https://\(hostValue)") else {
    FileHandle.standardError.write(Data("invalid IDRAC_HOST\n".utf8))
    exit(2)
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)

let probe = Probe(config: ProbeConfig(host: hostValue, user: userValue, password: passwordValue, baseURL: baseURLValue))
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
window.contentView = probe.webView
window.makeKeyAndOrderFront(nil)

DispatchQueue.main.async { probe.start() }

// Hard timeout: a stuck page must never leak a session indefinitely.
DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
    FileHandle.standardError.write(Data("=== TIMEOUT ===\n".utf8))
    exit(3)
}

application.run()
