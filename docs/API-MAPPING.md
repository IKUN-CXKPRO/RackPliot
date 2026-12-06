# API 映射（API-MAPPING）

所有路径均来自真机只读发现（`Research/Redfish/RED-DISCOVERY.md`），未做任何猜测。
`iDRACPath`（`RackPilot/Services/iDRAC/iDRACService.swift`）是代码中的唯一路径来源。

## 1. Redfish 基础

| 用途 | 方法 | 路径 |
| --- | --- | --- |
| 服务根 / 能力发现 | GET | `/redfish/v1/` |
| 登录（会话） | POST | `/redfish/v1/SessionService/Sessions` → `X-Auth-Token` + `Location` |
| 登出 | DELETE | 会话 `Location` |
| 会话列表 | GET | `/redfish/v1/Sessions` |
| 备用认证 | — | HTTP Basic（会话不可用时回退） |

## 2. 系统 / 机箱 / 管理器

| 用途 | 方法 | 路径 |
| --- | --- | --- |
| 系统 | GET | `/redfish/v1/Systems/System.Embedded.1` |
| 机箱 | GET | `/redfish/v1/Chassis/System.Embedded.1` |
| iDRAC | GET | `/redfish/v1/Managers/iDRAC.Embedded.1` |
| 标识 LED | PATCH | 系统资源 `IndicatorLED` |
| 电源动作 | POST | `.../Systems/System.Embedded.1/Actions/ComputerSystem.Reset` |
| iDRAC 重启 | POST | `.../Managers/iDRAC.Embedded.1/Actions/Manager.Reset` |
| 机箱电源 | POST | `.../Chassis/System.Embedded.1/Actions/Chassis.Reset` |
| 处理器 / 内存 | GET | `Systems/.../Processors`、`Systems/.../Memory` |
| PCIe | GET | `Systems/.../PCIeDevice`、`Systems/.../PCIeFunction` |
| 网络 | GET | `Systems/.../NetworkAdapters`、`Systems/.../EthernetInterfaces` |
| 启动项 | GET | `Systems/.../BootOptions` |
| 组件清单 | GET | `Chassis/.../Assembly` |

## 3. 传感器与电源

| 用途 | 方法 | 路径 |
| --- | --- | --- |
| 散热汇总 | GET | `Chassis/.../Thermal` |
| 温度传感器 | GET | `Chassis/.../Sensors/Temperatures`，失败时回退 `Chassis/.../Thermal` 的 `Temperatures` 数组 |
| 风扇 | GET | `Chassis/.../Sensors/Fans`，失败时回退 `Thermal` 的 `Fans` 数组 |
| 电压 | GET | `Chassis/.../Sensors/Voltages`，失败时回退 `Chassis/.../Power` 的 `Voltages` 数组 |
| 电源汇总 | GET | `Chassis/.../Power` |
| 电源模块 | GET | `Chassis/.../Power/PowerSupplies/PSU.Slot.N` |
| 冗余 | GET | `Chassis/.../Power/Redundancy/*`、`Thermal/Redundancy/*` |

## 4. 存储

| 用途 | 方法 | 路径 |
| --- | --- | --- |
| 控制器集合 | GET | `Systems/.../Storage` |
| 控制器 | GET | `Systems/.../Storage/RAID.Integrated.1-1` |
| 物理盘 | GET | `Systems/.../Storage/Drives/Disk.Bay.N:Enclosure.Internal.0-1:RAID.Integrated.1-1` |
| 虚拟盘 | GET | `Systems/.../Storage/Volumes/Disk.Virtual.N:RAID.Integrated.1-1` |
| 卷一致性检查 | POST | `.../Volumes/{id}/Actions/Volume.CheckConsistency` |
| 卷初始化 | POST | `.../Volumes/{id}/Actions/Volume.Initialize`（`InitializeType`: Fast/Slow） |
| 磁盘安全擦除 | POST | `.../Drives/{id}/Actions/Drive.SecureErase` |
| 背板 | GET | `Chassis/...` 的 `Links.Contains` 中 `Enclosure.*` |

> 控制器与卷资源上**没有**创建/删除虚拟磁盘、导入外部配置、指派热备的 Action（真机确认）。

## 5. 日志

| 用途 | 方法 | 路径 |
| --- | --- | --- |
| 日志服务集合 | GET | `Managers/iDRAC.Embedded.1/LogServices` |
| SEL 服务 | GET | `.../LogServices/Sel` |
| SEL 条目 | GET | `.../Logs/Sel` |
| LC 服务 | GET | `.../LogServices/Lclog` |
| LC 条目 | GET | `.../Logs/Lclog` |
| 清除日志 | POST | `.../LogServices/{Sel|Lclog}/Actions/LogService.ClearLog` |

分页（真机验证）：单次最多返回 50 条；`Members@odata.nextLink` 不可靠（SEL 为空字符串），
因此客户端使用 `$top=50` + `$skip=N` 显式翻页，直到返回空页或达到声明的 `Members@odata.count`。

## 6. BIOS

| 用途 | 方法 | 路径 |
| --- | --- | --- |
| 当前属性 | GET | `Systems/.../Bios`（`Attributes`） |
| 待应用属性 | GET/PATCH | `Systems/.../Bios/Settings` |
| 清除待应用 | DELETE | `Systems/.../Bios/Settings` |
| 改密码 | POST | `.../Bios/Actions/Bios.ChangePassword` |
| 恢复默认 | POST | `.../Bios/Actions/Bios.ResetBios` |

## 7. 账户与会话

| 用途 | 方法 | 路径 |
| --- | --- | --- |
| 账户服务 | GET | `Managers/.../AccountService` |
| 账户集合 | GET/POST | `Managers/.../Accounts`（**注意**：是 `AccountService` 的兄弟节点，不是子节点） |
| 单个账户 | PATCH/DELETE | `Managers/.../Accounts/{id}`（共 16 个槽位，部分槽位为空） |
| 角色 | GET | `Managers/.../Roles`（Administrator / Operator / ReadOnly / None） |
| 会话 | GET/DELETE | `/redfish/v1/Sessions`、`/redfish/v1/Sessions/{id}` |

## 8. 网络与虚拟介质

| 用途 | 方法 | 路径 |
| --- | --- | --- |
| 管理网口 | GET/PATCH | `Managers/.../EthernetInterfaces`、`.../EthernetInterfaces/NIC.1` |
| 服务与端口 | GET/PATCH | `Managers/.../NetworkProtocol`（HTTP/HTTPS/SSH/Telnet/SNMP/IPMI/KVMIP/NTP） |
| 主机接口 | GET | `Managers/.../HostInterfaces` |
| 串口 | GET | `Managers/.../SerialInterfaces` |
| 虚拟介质 | GET | `Managers/.../VirtualMedia/{CD,RemovableDisk}` |
| 挂载 | POST | `.../VirtualMedia/CD/Actions/VirtualMedia.InsertMedia` |
| 弹出 | POST | `.../VirtualMedia/CD/Actions/VirtualMedia.EjectMedia` |

## 9. 固件、任务、事件

| 用途 | 方法 | 路径 |
| --- | --- | --- |
| 更新服务 | GET | `/redfish/v1/UpdateService` |
| 固件清册 | GET | `/redfish/v1/UpdateService/FirmwareInventory` |
| 固件上传 | POST | `/redfish/v1/UpdateService/FirmwareInventory`（`HttpPushUri`） |
| 简单更新 | POST | `/redfish/v1/UpdateService/Actions/UpdateService.SimpleUpdate` |
| Dell 安装 | POST | `/redfish/v1/UpdateService/Actions/Oem/DellUpdateService.Install` |
| 任务服务 / 任务 | GET/DELETE | `/redfish/v1/TaskService`、`/redfish/v1/TaskService/Tasks`、`/Tasks/{id}` |
| 事件服务 | GET | `/redfish/v1/EventService` |
| 订阅 | GET | `/redfish/v1/EventService/Subscriptions` |
| 测试事件 | POST | `/redfish/v1/EventService/Actions/EventService.SubmitTestEvent` |

## 10. Dell OEM（系统配置）

| 用途 | 方法 | 路径 |
| --- | --- | --- |
| 导出配置 | POST | `Managers/.../Actions/Oem/EID_674_Manager.ExportSystemConfiguration` |
| 导入配置 | POST | `Managers/.../Actions/Oem/EID_674_Manager.ImportSystemConfiguration` |
| 导入预览 | POST | `Managers/.../Actions/Oem/EID_674_Manager.ImportSystemConfigurationPreview` |

`ShareParameters.ShareType` 允许值：`LOCAL`、`NFS`、`CIFS`、`HTTP`、`HTTPS`。

## 11. WS-Man（DCIM）

端点：`https://<host>/wsman`，HTTP Basic 认证，SOAP 1.2。

| 类 | 用途 | 动作 |
| --- | --- | --- |
| `DCIM_License` | 许可证 | Enumerate |
| `DCIM_SoftwareIdentity` | 已安装软件 | Enumerate |
| `DCIM_JobService` | 作业服务 | Enumerate / Invoke |
| `DCIM_BIOSService` | BIOS 服务 | Enumerate / Invoke |
| `DCIM_TimeService` | 时间服务 | Enumerate |
| `DCIM_Chassis` / `DCIM_SystemView` / `DCIM_ComputerSystem` | 系统视图 | Enumerate |
| `DCIM_ControllerView` / `DCIM_PhysicalDiskView` / `DCIM_VirtualDiskView` / `DCIM_EnclosureView` | 存储视图 | Enumerate |
| `DCIM_PowerSupplyView` / `DCIM_FanView` / `DCIM_MemoryView` / `DCIM_NICView` / `DCIM_PCIDeviceView` | 硬件视图 | Enumerate |
| `DCIM_BIOSString` / `DCIM_BIOSInteger` | BIOS 属性 | Enumerate |

不可用（真机返回 `Class not found`）：`DCIM_AccountService`、`DCIM_AccountView`、`DCIM_RoleView`、
`DCIM_SELLogView`、`DCIM_LCLogView`、`DCIM_PowerMeter`、`DCIM_AlertService`、`DCIM_SNMPService`、
`DCIM_SyslogService`、`DCIM_VirtualMediaService`、`DCIM_vFlashService`、`DCIM_UpdateService`、
`DCIM_DiagnosticsService`、`DCIM_SupportAssistService`、`DCIM_ConfigurationService`、
`DCIM_SystemConfigurationService`、`DCIM_iDRACService` 等。

> 客户端对 `InvalidResourceURI` 做最多 3 次退避重试（部分类存在间歇性故障）。

## 12. iDRAC7 Web 私有接口（研究中）

| 用途 | 方法 | 路径 | 结果 |
| --- | --- | --- | --- |
| Web 登录 | POST | `/data/login`（`user`/`password`） | 200，返回 `<status>ok</status>` 与 `forwardUrl=index.html?ST1=…,ST2=…`，并下发 `-http-session-` Cookie |
| UI 入口 | GET | `/index.html`、`/start.html`、`/vKVM.html` | `index.html`/`vKVM.html` → 302 `start.html`；`start.html` 在当前探测客户端返回 **404** |
| 传统 CGI | GET/POST | `/cgi-bin/login` | 200，返回 `<RC>0x3009</RC>`、空 `SID`（参数名待确认） |
| 数据接口 | GET | `/data?get=…` | 未认证时 401，需要正确的会话/令牌组合 |

结论：控制台自动登录链路已实现但需在真机浏览器/WKWebView 中验证；私有数据接口尚不可用于功能补齐。

## 13. 端口（真机开放）

`80`、`443`、`22`(SSH)、`23`(Telnet)、`161`(SNMP)、`623`(IPMI)、`5900`(KVMIP/VNC)、`10203`(HTML5 KVM)。

## 控制台启动修正（2026-12-06）

`virtualconsolehtml5.html` 的 onload 已通过 `/session?setTempCredential=<aimSession>`
获取临时凭据并调用 `launchKVM`。宿主不得再用真实密码调用该函数；该函数再次调用会切换到退出路径。
`bLaunchViewer` 在 connect 返回时立即变为 true，不能用来证明认证成功或收到视频。
保留同一 viewer WKWebView，证书确认弹窗单独管理，不再以启动标志提升其他页面。
观察 login/session/videoStopped 回调，结合 `registerRPStatisticsCallback` 的实际解码帧率更新状态。
桥接包装函数需声明形参，固件会把 `length == 0` 的函数视作空值。
原生 Ctrl+Alt+Delete 使用页面 `applyMacro()` 的第 0 项；禁止模拟 DOM KeyboardEvent 代替协议宏。
TLS 仍沿用用户已确认的证书指纹，不关闭视频加密或全局证书校验。

## 原生警报管理（2026-12-06）

实际固件通过 `eventfilters get -c idrac.alert.all` 返回逐事件 ID、类别、子类别、严重性、当前响应、
允许响应、当前通知、允许通知及部分事件的 Recurrence。不能用新版固件的告警模型代替。
单项保存使用 `idrac.alert.<category>.<subcategory>.<severity>`，并先重读许可值，再保存，再回读核对。

- 总开关：`get/set iDRAC.IPMILan.AlertEnable`。
- 陷阱：`get/set iDRAC.SNMP`（TrapFormat、AlertPort、AgentCommunity 等）；
  `iDRAC.SNMP.Alert.1` 至 `.8`（DestAddr、Enable、SNMPv3Username）。
  注意：RACADM 名称有 `SNMP.Alert`，Web configgroup 路径使用 `SNMPAlert`，两者不能混用。
- 收件人：`iDRAC.EmailAlert.1` 至 `.4` 的 Enable、Address、CustomMsg。
- SMTP：读取 `/data?get=alert_bool_smtp_auth_enable,alert_str_smtp_user,alert_str_smtp_address,alert_smtp_port`；
  端口通过 **PUT** `/sysmgmt/2012/server/configgroup/iDRAC.RemoteHosts`；
  地址/认证通过 **POST** `/postset?trapmail`。使用独立 Web Cookie 和 ST2，会话随断开退出。
- 日志：`iDRAC.SysLog`（SysLogEnable、Server1–3、Port、PowerLogEnable、PowerLogInterval）。
- 复现：仅固件返回 Recurrence 的温度统计事件，`eventfilters ... -r 0...365`。
- Redfish 事件：`iDRAC.RedfishEventing.DeliveryRetryAttempts` 和 `DeliveryRetryIntervalInSeconds`；
  `#IgnoreCertificateErrors` 在 RACADM 返回中只读，暂不提供可写开关。
- 测试：`testemail -i 1...4`、`testtrap -i 1...8`、`eventfilters test -i <MessageID>`，
  消息 ID 测试可能触发已配置电源响应，应用内必须确认；开发过程未执行。

官方参考：[Dell iDRAC7/8 RACADM eventfilters](https://www.dell.com/support/manuals/en-us/poweredge-r730xd/idrac8_2.70.70.70_racadm/eventfilters?guid=guid-d0cb9d08-4b57-4457-b1d2-f37adbeda2a6)。
命令语法以当前设备 `eventfilters help set` / `help testemail` / `help testtrap` 返回为最终依据。
