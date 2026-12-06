// SPDX-License-Identifier: Apache-2.0
//
//  ConsoleWindowHost.swift
//  RackPilot
//
//  Standalone Virtual Console window.
//
//  The window performs the iDRAC web login, opens the HTML5 viewer as a popup (which
//  the viewer requires for `window.opener`), starts it with `launchKVM`, and displays
//  the popup's web view in place of its own.
//

import SwiftUI
import WebKit

struct ConsoleWindowHost: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = ConsoleWindowModel()
    @State private var zoom: CGFloat = 1.0
    @State private var isFullScreen = false
    @State private var confirmCtrlAltDelete = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            content
        }
        .frame(minWidth: 1024, minHeight: 720)
        .task(id: environment.selectedProfile?.id) {
            if environment.isConnected, let profile = environment.selectedProfile {
                model.start(profile: profile, password: environment.sessionPassword ?? "")
            }
        }
        .onDisappear { model.release() }
        .confirmationDialog("发送 Ctrl+Alt+Delete？", isPresented: $confirmCtrlAltDelete) {
            Button("发送", role: .destructive) { model.sendCtrlAltDelete() }
        } message: {
            Text("此组合键可能使服务器操作系统重启，具体行为取决于主机设置。")
        }
    }

    @ViewBuilder
    private var content: some View {
        if environment.isConnected {
            ZStack {
                // The host web view stays in the hierarchy: removing it would break the
                // popup's opener relationship and stop the console.
                ConsoleHostWebView(webView: model.hostWebView)
                    .frame(width: 1, height: 1)
                    .opacity(0.01)

                if let viewer = model.viewerWebView {
                    ConsoleViewerContainer(webView: viewer, zoom: zoom)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 14) {
                        ProgressView()
                        Text(model.statusText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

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
                model.restart(profile: environment.selectedProfile, password: environment.sessionPassword ?? "")
            } label: {
                Label("重新连接", systemImage: "arrow.clockwise")
            }
            .disabled(!environment.isConnected)

            Button { model.release() } label: {
                Label("断开", systemImage: "xmark.circle")
            }
            .disabled(model.viewerWebView == nil)

            Divider().frame(height: 18)

            Button { zoom = max(0.5, zoom - 0.1) } label: { Image(systemName: "minus.magnifyingglass") }
            Button { zoom = min(2.0, zoom + 0.1) } label: { Image(systemName: "plus.magnifyingglass") }
            Button("100%") { zoom = 1.0 }

            Divider().frame(height: 18)

            Button { confirmCtrlAltDelete = true } label: {
                Label("Ctrl+Alt+Delete", systemImage: "keyboard")
            }
            .disabled(!model.canSendKeys)

            Button { toggleFullScreen() } label: {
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

    private func toggleFullScreen() {
        guard let window = NSApplication.shared.keyWindow else { return }
        window.toggleFullScreen(nil)
        isFullScreen.toggle()
    }
}

// MARK: - View model

@MainActor
final class ConsoleWindowModel: ObservableObject {
    @Published private(set) var viewerWebView: WKWebView?
    @Published private(set) var statusText = "准备中…"
    @Published private(set) var canSendKeys = false

    private var controller: ConsoleLaunchController?
    @Published private var hostWebViewStorage: WKWebView?
    private let emptyHostWebView = WKWebView(frame: .zero)

    /// Hidden host web view; must stay attached while the console is open.
    var hostWebView: WKWebView { hostWebViewStorage ?? emptyHostWebView }

    func start(profile: ConnectionProfile, password: String) {
        release()
        let controller = ConsoleLaunchController(profile: profile, password: password)
        self.controller = controller
        hostWebViewStorage = controller.hostWebView

        controller.onPhaseChange = { [weak self] phase in
            guard let self else { return }
            self.canSendKeys = phase == .streaming || phase == .noSignal || phase == .waitingForVideo
            switch phase {
            case .loggingIn: self.statusText = "正在登录 iDRAC Web…"
            case .openingViewer: self.statusText = "正在打开控制台窗口…"
            case .connecting: self.statusText = "正在连接视频会话…"
            case .waitingForVideo: self.statusText = "视频会话已建立，等待画面…"
            case .streaming: self.statusText = "控制台已连接"
            case .noSignal: self.statusText = "控制台已连接，但服务器没有视频信号输出"
            case let .failed(message): self.statusText = message
            }
        }
        controller.onViewerCreated = { [weak self] viewer in
            self?.viewerWebView = viewer
            self?.statusText = "正在加载控制台…"
        }
        controller.launch()
    }

    func restart(profile: ConnectionProfile?, password: String) {
        guard let profile else { return }
        start(profile: profile, password: password)
    }

    func sendCtrlAltDelete() {
        guard let viewer = viewerWebView else { return }
        viewer.evaluateJavaScript(ConsolePageBridge.ctrlAltDeleteScript) { [weak self] _, error in
            if error != nil { self?.statusText = "按键发送失败，请检查控制台是否已连接或处于只读模式。" }
        }
    }

    func release() {
        controller?.release()
        controller = nil
        hostWebViewStorage = nil
        viewerWebView = nil
        statusText = "已断开"
        canSendKeys = false
    }
}

// MARK: - Web view containers

/// Holds the host web view off-screen so the popup keeps its opener.
///
/// The web view is attached in `updateNSView`, not `makeNSView`: the model replaces it
/// once the launch controller exists, and only `updateNSView` sees that change.
struct ConsoleHostWebView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ container: NSView, context: Context) {
        guard webView.superview !== container else {
            webView.frame = container.bounds
            return
        }
        container.subviews.forEach { $0.removeFromSuperview() }
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
    }
}

/// Displays the viewer popup's web view.
struct ConsoleViewerContainer: NSViewRepresentable {
    let webView: WKWebView
    let zoom: CGFloat

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)
        container.autoresizesSubviews = true
        webView.autoresizingMask = [.width, .height]
        webView.frame = container.bounds
        container.addSubview(webView)
        webView.pageZoom = zoom
        DispatchQueue.main.async { webView.window?.makeFirstResponder(webView) }
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        webView.pageZoom = zoom
        if webView.superview !== nsView {
            webView.autoresizingMask = [.width, .height]
            webView.frame = nsView.bounds
            nsView.subviews.forEach { $0.removeFromSuperview() }
            nsView.addSubview(webView)
            DispatchQueue.main.async {
                webView.window?.makeFirstResponder(webView)
                webView.evaluateJavaScript("window.dispatchEvent(new Event('resize')); void 0;")
            }
        }
        webView.frame = nsView.bounds
    }
}
