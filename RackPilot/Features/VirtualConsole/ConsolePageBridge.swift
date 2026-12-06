// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Only protocol state crosses the bridge; credentials and payloads stay in the viewer.
struct ConsolePageState: Decodable {
    var running: Bool
    var hasVideo: Bool
    var noSignal: Bool
    var readOnly: Bool
    var failure: String?
}

enum ConsolePageBridge {
    /// Installed before the firmware page's onload starts the temporary-credential flow.
    /// Wrappers preserve the firmware callbacks, including their return values.
    static let observationScript = """
    (() => {
      if (location.pathname !== '/virtualconsolehtml5.html') return;
      const state = window.__rackpilotConsoleState = {
        running: false, hasVideo: false, noSignal: false, readOnly: false, failure: null
      };
      const wrap = (name, observe) => {
        const original = window[name];
        if (typeof original !== 'function') return;
        // iDRAC's isNullorEmpty treats functions with length == 0 as empty.
        window[name] = function (a, b, c, d) {
          observe.apply(this, arguments);
          return original.apply(this, arguments);
        };
      };
      wrap('sessionStatusCallback', status => {
        const states = RPViewer.RP_SESSION_STATE;
        state.running = [states.SESSION_RUNNING,
          states.SESSION_RETURNTONORMAL_FROM_LINK_INTERRUPT, states.SESSION_RECONNECTED].includes(status);
        if (!state.running) state.hasVideo = false;
        if (status === states.RECONNECT_FAILED) state.failure = '视频会话重新连接失败。';
      });
      wrap('loginResponseCallback', status => {
        const codes = RPViewer.RP_LOGIN_RESULT;
        if (status === codes.LOGIN_SUCCESS) { state.running = true; state.failure = null; }
        else if (status !== codes.LOGIN_INUSE) state.failure = 'KVM 登录失败（代码 ' + status + '）。';
      });
      wrap('sessionReadonlyCallback', readOnly => { state.readOnly = !!readOnly; });
      wrap('sessionTermCallback', () => {
        state.running = false;
        state.hasVideo = false;
        state.failure = '视频会话已终止，请重新连接。';
      });
      wrap('viewerAPIErrorCallback', () => { state.failure = '控制台页面报告协议错误。'; });
      wrap('videoStoppedCallback', reason => {
        state.running = true;
        state.hasVideo = false;
        state.noSignal = reason === RPViewer.RP_VIDEO_STOPPED_REASON.VIDEO_NO_SIGNAL;
        if (!state.noSignal && reason !== RPViewer.RP_VIDEO_STOPPED_REASON.VIDEO_CALIBRATING)
          state.failure = '视频捕获已停止（代码 ' + reason + '）。';
      });
      // Statistics are emitted by the video decoder, including the OffscreenCanvas path.
      // A socket handshake or preallocated canvas alone does not prove a video frame.
      wrap('launchKVM', () => {
        htmlViewer.registerRPStatisticsCallback(stats => {
          if (stats.getFrameRate() > 0) {
            state.running = true;
            state.hasVideo = true;
            state.noSignal = false;
            state.failure = null;
          }
        });
      });
    })();
    """

    static let ctrlAltDeleteScript = """
    (() => {
      const state = window.__rackpilotConsoleState;
      if (!state || !state.running) throw new Error('视频会话尚未连接。');
      if (state.readOnly) throw new Error('当前控制台为只读会话。');
      const macro = document.getElementById('cboMacro');
      if (!macro || typeof applyMacro !== 'function') throw new Error('控制台不支持键盘宏。');
      const previous = macro.selectedIndex;
      try {
        macro.selectedIndex = 0;
        applyMacro();
      } finally { macro.selectedIndex = previous; }
      return true;
    })();
    """
}
