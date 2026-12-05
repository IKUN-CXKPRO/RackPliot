// SPDX-License-Identifier: Apache-2.0
//
//  ConsoleWindowHost.swift
//  RackPilot
//
//  Standalone Virtual Console window.
//
//  The window performs the iDRAC web login automatically, resolves the HTML5 viewer
//  URL from the live session and then displays the viewer. On close it releases the
//  web session so the device does not run out of session slots.
//

import SwiftUI
import WebKit

struct ConsoleWindowHost: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = ConsoleWindowModel()
    @State private var zoom: CGFloat = 1.0
    @State private var isFullScreen = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            content
        }
        .frame(minWidth: 960, minHeight: 680)
        .onDisappear { model.release() }
    }

    @ViewBuilder
    private var content: some View {
        if environment.isConnected, let profile = environment.selectedProfile {
            switch model.phase {
            case .idle, .launching:
                VStack(spacing: 14) {
                    ProgressView()
                    Text(model.statusText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task(id: profile.id) {
                    await model.launch(profile: profile, password: environment.sessionPassword ?? "")
                }

            case let .running(url):
                ConsoleViewerWebView(url: url, zoom: zoom, configuration: model.viewerConfiguration)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

            case let .failed(message):
                EmptyStateView(
                    title: "无法启动虚拟控制台",
                    message: message,
                    systemImage: "display.trianglebadge.exclamationmark"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    Button("重试") {
                        Task {
                            await model.launch(profile: profile, password: environment.sessionPassword ?? "")
                        }
                    }
                    .padding(.bottom, 24)
                }
            }
        } else {
            EmptyStateView(
                title: "尚未连接",
                message: "请先在主窗口连接到 iDRAC，然后重新打开虚拟控制台。",
                systemImage: "display.trianglebadge.exclamationmark"
            )
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button {
                model.relaunch(profile: environment.selectedProfile, password: environment.sessionPassword ?? "")
            } label: {
                Label("重新连接", systemImage: "arrow.clockwise")
            }
            .disabled(!environment.isConnected)

            Button {
                model.release()
            } label: {
                Label("断开", systemImage: "xmark.circle")
            }
            .disabled(!model.isRunning)

            Divider().frame(height: 18)

            Button { zoom = max(0.5, zoom - 0.1) } label: { Image(systemName: "minus.magnifyingglass") }
            Button { zoom = min(2.0, zoom + 0.1) } label: { Image(systemName: "plus.magnifyingglass") }
            Button("100%") { zoom = 1.0 }

            Divider().frame(height: 18)

            Button { sendCtrlAltDelete() } label: {
                Label("Ctrl+Alt+Delete", systemImage: "keyboard")
            }
            .disabled(!model.isRunning)

            Button {
                toggleFullScreen()
            } label: {
                Label(isFullScreen ? "退出全屏" : "全屏", systemImage: "arrow.up.left.and.arrow.down.right")
            }

            Spacer()

            Text(model.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(10)
    }

    /// Sends Ctrl+Alt+Delete to the viewer.
    ///
    /// The HTML5 viewer exposes its keyboard handler on the page, so the key
    /// combination is dispatched as synthetic keyboard events inside the viewer.
    private func sendCtrlAltDelete() {
        model.sendCtrlAltDelete()
    }

    private func toggleFullScreen() {
        guard let window = NSApplication.shared.keyWindow else { return }
        window.toggleFullScreen(nil)
        isFullScreen.toggle()
    }
}

// MARK: - View model

@MainActor
final class ConsoleWindowModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case launching
        case running(URL)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var statusText = "准备中…"

    private var controller: ConsoleLaunchController?
    private weak var viewerWebView: WKWebView?

    /// Data store carrying the login cookie; handed to the viewer web view.
    var viewerConfiguration: WKWebViewConfiguration? { controller?.configuration }

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    func launch(profile: ConnectionProfile, password: String) async {
        // Release any previous session first so a reconnect never doubles the slot usage.
        release()
        phase = .launching
        statusText = "正在登录 iDRAC Web 并获取控制台参数…"

        let controller = ConsoleLaunchController(profile: profile, password: password)
        self.controller = controller

        switch await controller.launch() {
        case let .ready(url):
            phase = .running(url)
            statusText = "控制台已连接（\(url.host ?? "")）"
        case let .failed(message):
            phase = .failed(message)
            statusText = message
        }
    }

    func relaunch(profile: ConnectionProfile?, password: String) {
        guard let profile else { return }
        Task { await launch(profile: profile, password: password) }
    }

    func attachViewer(_ webView: WKWebView) {
        viewerWebView = webView
    }

    func sendCtrlAltDelete() {
        guard let webView = viewerWebView else { return }
        let script = """
        (function () {
          const target = document.querySelector('canvas') || document.body || document;
          const fire = (type, keyCode) => target.dispatchEvent(new KeyboardEvent(type, {
            key: 'Delete', code: 'Delete', keyCode: keyCode, which: keyCode,
            ctrlKey: true, altKey: true, bubbles: true, cancelable: true
          }));
          fire('keydown', 46);
          fire('keyup', 46);
          return true;
        })();
        """
        webView.evaluateJavaScript(script) { _, _ in }
    }

    /// Releases the web session created for the console.
    func release() {
        controller?.releaseSession()
        controller = nil
        viewerWebView = nil
        if case .running = phase {
            phase = .idle
            statusText = "已断开"
        }
    }
}

// MARK: - Viewer

/// Displays the resolved HTML5 viewer URL.
///
/// `configuration` must be the one used for login: the session cookie lives in its
/// data store, and a freshly created store would send the viewer to the login page.
struct ConsoleViewerWebView: NSViewRepresentable {
    let url: URL
    let zoom: CGFloat
    let configuration: WKWebViewConfiguration?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = self.configuration ?? {
            let fallback = WKWebViewConfiguration()
            fallback.websiteDataStore = .nonPersistent()
            return fallback
        }()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.setValue(false, forKey: "drawsBackground")
        webView.pageZoom = zoom
        context.coordinator.onViewerReady = { [weak webView] in
            guard let webView else { return }
            NotificationCenter.default.post(name: .consoleViewerReady, object: webView)
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        webView.pageZoom = zoom
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            webView.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var loadedURL: URL?
        var onViewerReady: (() -> Void)?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onViewerReady?()
        }

        func webView(
            _ webView: WKWebView,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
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
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            webView.load(navigationAction.request)
            return nil
        }
    }
}

extension Notification.Name {
    static let consoleViewerReady = Notification.Name("RackPilotConsoleViewerReady")
}
