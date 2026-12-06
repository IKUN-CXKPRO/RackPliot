# 测试说明（TESTING）

## 1. 构建

```bash
xcodebuild -project RackPilot.xcodeproj -scheme RackPilot -configuration Debug \
  -destination 'platform=macOS' build
```

环境：Xcode 27.2、Swift 6.4.2（工程使用 Swift 5 语言模式）、macOS 27.0、部署目标 macOS 14.0。

### 必需的编译标志

工程构建设置中包含：

```
OTHER_SWIFT_FLAGS = "-Xfrontend -disable-sandbox"
```

原因：在禁止 `sandbox-exec` 的环境中，`swift-plugin-server` 无法启动，
SwiftUI/Observation 的宏（`@State`、`@StateObject`、`@Observable` 等）会报
`external macro implementation type ... could not be found`。
加上该标志后宏插件可正常加载。在标准 Xcode 环境中该标志是无害的。

> 因为同样的原因，本项目统一使用 `ObservableObject` + `@Published`，而不是 `@Observable`。

## 2. 单元测试

测试目标：`RackPilotTests`（`Tests/RackPilotTests/RedfishDecodingTests.swift`），覆盖：

- `JSONValue` 解码与点号键路径（`Members@odata.count` 等 Redfish 特殊键）
- `RedfishResource` 状态、动作、OEM 动作、允许值解析
- `RedfishCollection` 成员解析
- `LogEntry` 字段与两种时间偏移格式
- `RedfishClient.normalize` 路径归一化
- `HealthState.rollup` 与 `Format` 格式化

### 运行方式

```bash
xcodebuild -project RackPilot.xcodeproj -scheme RackPilot -configuration Debug \
  -destination 'platform=macOS' test
```

**当前环境限制**：在本机该命令会失败，原因是测试宿主（沙箱 App）无法与测试运行器建立连接
（`The test runner hung before establishing connection.`）。这是环境限制，不是测试断言失败。

已使用的等价验证方式（结果：**19/19 断言通过**）：

```bash
xcrun swiftc -swift-version 5 -Xfrontend -disable-sandbox \
  RackPilot/Core/Models/JSONValue.swift \
  RackPilot/Core/Models/RedfishResource.swift \
  RackPilot/Core/Errors/RackPilotError.swift \
  RackPilot/Core/Security/CertificateTrustStore.swift \
  RackPilot/Core/Networking/HTTPClient.swift \
  RackPilot/Services/Redfish/RedfishClient.swift \
  RackPilot/Shared/Utilities/Formatters.swift \
  /tmp/main.swift -o /tmp/verifybin && /tmp/verifybin
```

（`/tmp/main.swift` 为与 XCTest 用例同构的断言脚本；XCTest 用例本身已随工程编译通过。）

## 3. 应用启动验证

- `open -a <DerivedData>/Build/Products/Debug/RackPilot.app` → 进程正常存活。
- 直接执行 `.../Contents/MacOS/RackPilot` 会在 `_libsecinit_appsandbox` 触发 SIGTRAP：
  这是沙箱 App 未经 LaunchServices 启动的已知限制，**不是应用缺陷**。

## 4. 真机验证

### 已完成（只读）

| 项目 | 方式 | 结果 |
| --- | --- | --- |
| Redfish 资源树 | `Research/Redfish/walk_redfish.py`（仅 GET） | 359 个资源，337 个可达 |
| Redfish 动作面 | 同上 + `summarize_discovery.py` | 见 `RED-DISCOVERY.md` |
| WS-Man 类集合 | `Research/WSMan/wsman_probe.py`（仅 Enumerate） | 可用类见 `API-MAPPING.md` |
| Web 登录 | `POST /data/login` | 200，返回 `forwardUrl` 与会话 Cookie |
| 端口开放情况 | TCP 探测 | 80/443/22/23/161/623/5900/10203 |

### 服务层只读冒烟（真机，已通过）

`Research/Verification/run_smoke.sh` 使用应用自身的 `RedfishClient` / `WSManClient` / `iDRACService`
对真机执行**只读**验证（仅 GET 与 WS-Man Enumerate），最近一次结果 **ALL PASS**：

| 检查 | 结果 |
| --- | --- |
| 证书首次连接被拒绝 → 固定指纹后放行 | 通过 |
| Redfish 会话认证 / 登出 | 通过 |
| 服务根（Redfish 1.4.0）、系统、iDRAC（2.65.65.65） | 通过 |
| 温度 4 / 电压 28 / 电源模块 2 | 通过（`Sensors/*` 不可用时自动回退到 `Thermal`/`Power` 内嵌数组） |
| 存储：控制器 1 / 物理盘 14 / 虚拟盘 7 | 通过 |
| 日志：SEL 400 条 / LC 400 条（`$top`+`$skip` 多页） | 通过 |
| BIOS 属性 92 项、账户 16、角色 4 | 通过 |
| 网络协议、虚拟介质 2、固件清册 17、任务队列 | 通过 |
| WS-Man `DCIM_License` | 通过（1 条） |
| 功耗 20 W、健康汇总 | 通过 |

运行方式：

```bash
IDRAC_HOST=10.0.0.1 IDRAC_USER=root IDRAC_PASS='***' ./Research/Verification/run_smoke.sh
```

> 该次验证时服务器处于 **关机** 状态（`PowerState=Off`），因此设备未返回风扇读数；
> 这是设备状态而非客户端缺陷。

### 未完成

- 应用 UI 尚未在真机上逐页点击验证（`FEATURE-PARITY.md` 中"UI 未验证"）。
- 虚拟控制台窗口内的自动登录与画面显示未验证（静态 UI 页在探测客户端返回 404）。
- 所有写操作（电源、BIOS、日志清除、用户、存储动作、固件上传、配置导入）**均未执行**，
  需要用户明确授权后再验证。

### 研究脚本使用

```bash
IDRAC_PASS='***' python3 Research/Redfish/walk_redfish.py
python3 Research/Redfish/summarize_discovery.py
IDRAC_PASS='***' python3 Research/WSMan/wsman_probe.py
```

原始响应写入 `Research/Raw/`（已被 `.gitignore` 忽略，且包含设备标识信息，禁止入库）。
`RED-DISCOVERY.md` 由 `summarize_discovery.py` 自动脱敏后生成。

## 5. 禁止事项

- 不得为了测试执行破坏性或影响服务器运行的操作（关机、重启、RAID、固件、日志清除、恢复出厂）。
- 不得把真实密码、Session Token、Cookie、未脱敏抓包提交到仓库。

## 2026-12-06 控制台回归

- Debug 构建成功。`xcodebuild ... -only-testing:RackPilotTests/ConsolePageBridgeTests test` 六项测试通过。
- 用同一生产 ConsoleLaunchController/桥接代码的 WKWebView 探针，在真实固件上见到服务器登录画面、
  两个加密 WebSocket 持续接收数据、解码帧率回调有效。图片和原始响应仅放临时目录，不入库。
- 原实现可复现启动标志已为 true，但没有画面，默认画布仍为 300×150。
- 断开/重连 UI、真实内置键盘仍需完成最终复验。测试版本主窗口启动曾阻塞于 macOS Keychain 访问，
  不将此项记录为已通过。Ctrl+Alt+Delete 只做模拟协议测试，未发送给真实主机。
