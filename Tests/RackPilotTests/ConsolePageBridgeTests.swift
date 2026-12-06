// SPDX-License-Identifier: Apache-2.0

import XCTest
import JavaScriptCore
@testable import RackPilot

final class ConsolePageBridgeTests: XCTestCase {
    private func context() -> JSContext {
        let context = JSContext()!
        context.evaluateScript("""
        var window = this;
        var location = {pathname:'/virtualconsolehtml5.html'};
        var RPViewer = {
          RP_SESSION_STATE: {SESSION_RUNNING:0, SESSION_LINK_INTERRUPTED:1,
            SESSION_RETURNTONORMAL_FROM_LINK_INTERRUPT:2, SESSION_RECONNECTING:3,
            SESSION_RECONNECTED:4, RECONNECT_FAILED:5},
          RP_LOGIN_RESULT: {LOGIN_SUCCESS:0, LOGIN_INUSE:1},
          RP_VIDEO_STOPPED_REASON: {VIDEO_NO_SIGNAL:0, VIDEO_CALIBRATING:1}
        };
        var launchCalls = 0, originalStatus = -1, statistics;
        var htmlViewer = {registerRPStatisticsCallback: function(callback) { statistics = callback; }};
        function sessionStatusCallback(status) { originalStatus = status; }
        function loginResponseCallback() {}
        function sessionReadonlyCallback() {}
        function sessionTermCallback() {}
        function viewerAPIErrorCallback() {}
        function videoStoppedCallback() { return 'firmware message'; }
        function launchKVM() { launchCalls++; return 'original result'; }
        var macro = {selectedIndex:3}, applied = -1;
        var document = {getElementById:function() {return macro;}};
        function applyMacro() { applied = macro.selectedIndex; }
        """)
        context.evaluateScript(ConsolePageBridge.observationScript)
        XCTAssertNil(context.exception)
        XCTAssertGreaterThan(context.evaluateScript("viewerAPIErrorCallback.length")!.toInt32(), 0)
        return context
    }

    func testLaunchDoesNotClaimRunningOrStartTwice() {
        let js = context()
        XCTAssertEqual(js.evaluateScript("launchKVM()")?.toString(), "original result")
        XCTAssertEqual(js.evaluateScript("launchCalls")?.toInt32(), 1)
        XCTAssertEqual(js.evaluateScript("__rackpilotConsoleState.running")?.toBool(), false)
        XCTAssertEqual(js.evaluateScript("__rackpilotConsoleState.hasVideo")?.toBool(), false)
    }

    func testVideoRequiresDecoderFramesAndTracksLinkLoss() {
        let js = context()
        js.evaluateScript("launchKVM(); sessionStatusCallback(0);")
        XCTAssertEqual(js.evaluateScript("originalStatus")?.toInt32(), 0)
        XCTAssertEqual(js.evaluateScript("__rackpilotConsoleState.hasVideo")?.toBool(), false)
        js.evaluateScript("statistics({getFrameRate:function(){return 3;}})")
        XCTAssertEqual(js.evaluateScript("__rackpilotConsoleState.hasVideo")?.toBool(), true)
        js.evaluateScript("sessionStatusCallback(1)")
        XCTAssertEqual(js.evaluateScript("__rackpilotConsoleState.running")?.toBool(), false)
        XCTAssertEqual(js.evaluateScript("__rackpilotConsoleState.hasVideo")?.toBool(), false)
    }

    func testNoSignalUsesProtocolAndPreservesFirmwareMessage() {
        let js = context()
        XCTAssertEqual(js.evaluateScript("videoStoppedCallback(0)")?.toString(), "firmware message")
        XCTAssertEqual(js.evaluateScript("__rackpilotConsoleState.noSignal")?.toBool(), true)
        js.evaluateScript("launchKVM(); statistics({getFrameRate:function(){return 1;}})")
        XCTAssertEqual(js.evaluateScript("__rackpilotConsoleState.noSignal")?.toBool(), false)
    }

    func testMacroUsesFirmwareAndRestoresSelection() {
        let js = context()
        js.evaluateScript("sessionStatusCallback(0)")
        XCTAssertEqual(js.evaluateScript(ConsolePageBridge.ctrlAltDeleteScript)?.toBool(), true)
        XCTAssertNil(js.exception)
        XCTAssertEqual(js.evaluateScript("applied")?.toInt32(), 0)
        XCTAssertEqual(js.evaluateScript("macro.selectedIndex")?.toInt32(), 3)
    }

    func testReadOnlyAndDisconnectedSessionsCannotSendMacro() {
        let js = context()
        js.evaluateScript(ConsolePageBridge.ctrlAltDeleteScript)
        XCTAssertNotNil(js.exception)
        js.exception = nil
        js.evaluateScript("sessionStatusCallback(0); sessionReadonlyCallback(true)")
        js.evaluateScript(ConsolePageBridge.ctrlAltDeleteScript)
        XCTAssertNotNil(js.exception)
        js.exception = nil
        XCTAssertEqual(js.evaluateScript("applied")?.toInt32(), -1)
    }

    func testTerminationAndReconnectFailureAreReported() {
        let js = context()
        js.evaluateScript("sessionStatusCallback(0); sessionTermCallback(0)")
        XCTAssertEqual(js.evaluateScript("__rackpilotConsoleState.running")?.toBool(), false)
        XCTAssertFalse(js.evaluateScript("__rackpilotConsoleState.failure")!.isNull)
        js.evaluateScript("sessionStatusCallback(5)")
        XCTAssertEqual(js.evaluateScript("__rackpilotConsoleState.failure")?.toString(), "视频会话重新连接失败。")
    }
}
