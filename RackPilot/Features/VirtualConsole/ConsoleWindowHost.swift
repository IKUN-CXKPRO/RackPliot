// SPDX-License-Identifier: Apache-2.0
//
//  ConsoleWindowHost.swift
//  RackPilot
//
//  Standalone Virtual Console window. It reuses the iDRAC7 HTML5 console in a
//  WKWebView and performs the web login automatically so the user does not have
//  to type credentials again.
//

import SwiftUI
import WebKit

struct ConsoleWindowHost: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var path = "/vKVM.html"
    @State private var status = "准备中…"
    @State private var reloadToken = UUID()
    @State private var zoom: CGFloat = 1.0
    @State private var isFullScreen = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if environment.isConnected, let profile = environment.selectedProfile {
                ConsoleWebView(
                    baseURL: profile.baseURL ?? URL(string: "https://\(profile.host)")!,
                    username: profile.username,
                    password: environment.sessionPassword ?? "",
                    path: path,
                    reloadToken: reloadToken,
                    zoom: zoom,
                    status: $status
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyStateView(
                    title: "尚未连接",
                    message: "请先在主窗口连接到 iDRAC，然后重新打开虚拟控制台。",
                    systemImage: "display.trianglebadge.exclamationmark"
                )
            }
        }
        .frame(minWidth: 900, minHeight: 640)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            TextField("控制台路径", text: $path)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
            Button("打开") { reloadToken = UUID() }
            Button {
                reloadToken = UUID()
            } label: {
                Label("重新连接", systemImage: "arrow.clockwise")
            }
            Divider().frame(height: 18)
            Button {
                zoom = max(0.5, zoom - 0.1)
            } label: { Image(systemName: "minus.magnifyingglass") }
            Button {
                zoom = min(2.0, zoom + 0.1)
            } label: { Image(systemName: "plus.magnifyingglass") }
            Button("100%") { zoom = 1.0 }
            Divider().frame(height: 18)
            Button {
                toggleFullScreen()
            } label: {
                Label(isFullScreen ? "退出全屏" : "全屏", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            Spacer()
            Text(status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(10)
    }

    private func toggleFullScreen() {
        guard let window = NSApplication.shared.keyWindow else { return }
        window.toggleFullScreen(nil)
        isFullScreen.toggle()
    }
}

/// WKWebView wrapper performing the iDRAC7 web login and pinning the certificate.
struct ConsoleWebView: NSViewRepresentable {
    var baseURL: URL
    var username: String
    var password: String
    var path: String
    var reloadToken: UUID
    var zoom: CGFloat
    @Binding var status: String

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.webView = webView
        context.coordinator.load()
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        webView.pageZoom = zoom
        if context.coordinator.lastToken != reloadToken {
            context.coordinator.lastToken = reloadToken
            context.coordinator.load()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: ConsoleWebView
        weak var webView: WKWebView?
        var lastToken: UUID?
        private var didLogin = false
        private var pendingPath: String?

        init(_ parent: ConsoleWebView) {
            self.parent = parent
            self.pendingPath = parent.path
        }

        func load() {
            didLogin = false
            pendingPath = parent.path
            var url = parent.baseURL
            url.appendPathComponent("index.html")
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            parent.status = "正在连接 \(url.host ?? "")…"
            webView?.load(request)
        }

        private func performLogin() {
            guard let webView, !didLogin else { return }
            didLogin = true
            let user = parent.username
            let password = parent.password
            let target = pendingPath ?? parent.path
            let script = """
            (async () => {
              try {
                const body = new URLSearchParams({ user: \(Self.jsString(user)), password: \(Self.jsString(password)) });
                const response = await fetch('/data/login', { method: 'POST', body: body, credentials: 'same-origin' });
                const text = await response.text();
                const match = text.match(/<forwardUrl>([^<]+)<\\/forwardUrl>/);
                if (match && match[1]) {
                  window.location.href = '/' + match[1].replace(/^\\//, '');
                } else {
                  window.location.href = \(Self.jsString(target));
                }
              } catch (error) {
                document.title = 'RackPilotLoginError:' + error;
              }
            })();
            """
            webView.evaluateJavaScript(script) { [weak self] _, error in
                if let error {
                    self?.parent.status = "自动登录失败：\(error.localizedDescription)"
                } else {
                    self?.parent.status = "已提交登录，正在打开控制台…"
                }
            }
        }

        private static func jsString(_ value: String) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: [value])) ?? Data("[\"\"]".utf8)
            let json = String(data: data, encoding: .utf8) ?? "[\"\"]"
            return String(json.dropFirst().dropLast())
        }

        // MARK: WKNavigationDelegate

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.status = "已加载：\(webView.url?.path ?? "")"
            if !didLogin { performLogin() }
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            parent.status = "加载失败：\(error.localizedDescription)"
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            parent.status = "无法打开页面：\(error.localizedDescription)"
        }

        func webView(
            _ webView: WKWebView,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust,
                  let fingerprint = CertificateInspector.fingerprint(for: trust)
            else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            let host = parent.baseURL.host ?? ""
            if CertificateTrustStore.shared.isTrusted(fingerprint, for: host) {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                parent.status = "证书未受信任：\(fingerprint.shortDescription)"
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            // The HTML5 console opens popups; load them in the same view.
            if let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}
