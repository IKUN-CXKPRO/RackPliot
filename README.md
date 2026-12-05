# RackPilot

Native Server Management for macOS.

> A native macOS server management application for Dell PowerEdge, supporting iDRAC, Redfish, IPMI and remote KVM.

RackPilot 是一个使用 Swift + SwiftUI + AppKit 从零实现的 macOS 原生服务器管理工具，当前阶段面向
**Dell PowerEdge R720xd / iDRAC7 Enterprise（固件 2.65.65.65，Redfish 1.4.0）**，
目标是在不打开浏览器的情况下完成 iDRAC7 Web 管理后台的日常管理操作。

RackPilot 是独立的开源项目，**并非 Dell 官方产品**，与 Dell 不存在任何商业合作或官方授权关系。

## 许可证

本项目采用 **Apache License 2.0**（SPDX: `Apache-2.0`）开源，完整文本见 [`LICENSE`](LICENSE)。
第三方依赖与许可证见 [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md)。

## 能力概览

| 领域 | 状态 |
| --- | --- |
| 连接与认证（Keychain、证书指纹固定、Redfish 会话、自动重认证） | 已实现 |
| 系统概览 / 系统信息 / 硬件清册 | 已实现 |
| 存储（控制器、物理盘、虚拟盘、可用动作） | 已实现（受限于 Redfish 能力） |
| 电源（读数、曲线、全部 Redfish 电源动作） | 已实现 |
| 温度与风扇（阈值、实时曲线） | 已实现 |
| 日志（SEL / Lifecycle，筛选、分页、导出、清除） | 已实现 |
| BIOS 属性与待应用设置 | 已实现 |
| iDRAC 网络与服务、用户/角色/会话、告警事件服务 | 已实现 |
| 虚拟介质、固件清单与上传、作业队列、许可证、Lifecycle 配置导出导入 | 已实现 |
| 独立虚拟控制台窗口（WKWebView + 自动 Web 登录） | 已实现，待真机验证 |
| 存储配置类操作、SMTP/SNMP 告警目标、vFlash、SupportAssist | 受阻，见 `docs/FEATURE-PARITY.md` |

## 通信协议选择

1. **Redfish**（首选）—— 真实设备上共发现 359 个资源，见 `Research/Redfish/RED-DISCOVERY.md`。
2. **WS-Man / DCIM**（补齐 Redfish 缺口，如许可证）—— 可用类集合见 `Research/WSMan/wsman_probe.py`。
3. **RACADM / IPMI / Web 私有接口** —— 已在 `docs/ROADMAP.md` 中规划，尚未实现。

## 构建

```bash
xcodebuild -project RackPilot.xcodeproj -scheme RackPilot -configuration Debug \
  -destination 'platform=macOS' build
```

> 本仓库在工程构建设置中加入了 `OTHER_SWIFT_FLAGS = "-Xfrontend -disable-sandbox"`，
> 用于在禁止 `sandbox-exec` 的环境中加载 SwiftUI/Observation 宏插件。详见 `docs/TESTING.md`。

## 目录结构

```
RackPilot.xcodeproj
RackPilot/
  App/          应用入口、全局环境、导航、主窗口
  Core/         错误、模型、网络、证书固定、Keychain、持久化
  Services/     Redfish / WS-Man / iDRAC 门面（后续 RACADM、IPMI、Web）
  Features/     各功能页面与 ViewModel
  Shared/       通用组件与格式化工具
Tests/          单元测试
Research/       协议研究脚本与脱敏报告（原始响应不入库）
docs/           架构、功能覆盖、API 映射、路线图、测试说明
```

## 安全约定

- 不硬编码任何服务器地址、账号或密码；密码只存 Keychain。
- 自签名证书通过 SHA-256 指纹固定，用户确认后才信任，不做全局 TLS 校验关闭。
- 高风险操作（关机、重启、NMI、磁盘擦除、日志清除、用户删除、BIOS 写入、网络变更、固件上传）
  在应用内二次确认。
- 仓库不包含任何真实凭据、会话令牌、Cookie 或未脱敏抓包。

## 文档

- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md)
- [`docs/FEATURE-PARITY.md`](docs/FEATURE-PARITY.md)
- [`docs/API-MAPPING.md`](docs/API-MAPPING.md)
- [`docs/ROADMAP.md`](docs/ROADMAP.md)
- [`docs/TESTING.md`](docs/TESTING.md)
