# RackPilot 功能覆盖清单（FEATURE-PARITY）

目标设备：Dell PowerEdge R720xd / iDRAC7 Enterprise / 固件 2.65.65.65 / Redfish 1.4.0。

状态定义：

- `Pending` 未实现 · `Researching` 研究中 · `Implemented` 已实现原生 UI · `Verified` 已真机验证
- `WebFallback` 暂用内嵌网页（**不计入原生实现率**） · `Blocked` 存在明确阻塞 · `NotApplicable` 设备不具备

验证列说明：`接口` = 已通过只读脚本在真机确认资源/字段存在；`UI` = 应用内页面尚未在真机点击验证。

## 1. 连接与认证

| ID | Web 菜单 | 功能 | 协议 | 接口 | 状态 | 验证 | 备注 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| CON-001 | 登录页 | iDRAC 地址/端口配置 | — | 本地配置 | Implemented | UI 未验证 | 存 UserDefaults |
| CON-002 | 登录页 | 用户名/密码登录 | Redfish | `POST /redfish/v1/SessionService/Sessions` | Implemented | 接口 | 失败回退 Basic |
| CON-003 | — | 自签名证书指纹确认 | TLS | URLSession challenge | Implemented | UI 未验证 | SHA-256 固定 |
| CON-004 | — | Redfish 会话管理 | Redfish | `X-Auth-Token` + `DELETE` 会话 | Implemented | 接口 | |
| CON-005 | — | 会话失效自动重认证 | Redfish | 401 → 重建会话重试一次 | Implemented | UI 未验证 | |
| CON-006 | — | 连接状态检测 | Redfish | `GET /redfish/v1/` | Implemented | 接口 | |
| CON-007 | — | 请求超时处理 | — | URLSession 超时 | Implemented | UI 未验证 | |
| CON-008 | — | Keychain 凭据保存 | — | Security.framework | Implemented | UI 未验证 | |
| CON-009 | 退出 | 退出登录与会话清理 | Redfish | `DELETE` 会话 | Implemented | UI 未验证 | |
| CON-010 | — | Web 会话管理（控制台自动登录） | Web | `POST /data/login` | Implemented | 接口 | 静态页 404，需真机验证 |

## 2. 系统概览

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| SYS-001 | 服务器基本信息/型号/服务标签 | Redfish | `Systems/System.Embedded.1` | Implemented | 接口 |
| SYS-002 | BIOS / iDRAC / LC 版本 | Redfish | System + Manager | Implemented | 接口 |
| SYS-003 | 操作系统信息 | Redfish | 无对应字段 | Blocked | — |
| SYS-004 | 主机名称 | Redfish | `HostName` | Implemented | 接口 |
| SYS-005 | 健康状态与硬件异常汇总 | Redfish | `Status.HealthRollup` | Implemented | 接口 |
| SYS-006 | 电源状态与快速电源操作 | Redfish | `ComputerSystem.Reset` | Implemented | 接口 |
| SYS-007 | 系统 ID LED 控制 | Redfish | `PATCH IndicatorLED` | Implemented | 接口 |
| SYS-008 | 最近事件 | Redfish | `Logs/Sel` | Implemented | 接口 |
| SYS-009 | 虚拟控制台预览 | Web | HTML5 控制台 | WebFallback | — |
| SYS-010 | 系统资源清册 | Redfish | Processors/Memory/PCIe/Storage | Implemented | 接口 |
| SYS-011 | 工作记录（Work Notes） | — | Redfish 无对应资源 | Blocked | — |
| SYS-012 | 服务模块信息（iSM） | — | Redfish 无对应资源 | Blocked | — |

## 3. 日志

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| LOG-001 | System Event Log | Redfish | `Managers/.../Logs/Sel` | Implemented | 接口 |
| LOG-002 | Lifecycle Log | Redfish | `Managers/.../Logs/Lclog` | Implemented | 接口 |
| LOG-003 | 日志详情 | Redfish | 条目原始字段 | Implemented | 接口 |
| LOG-004 | 严重性筛选 | — | 客户端过滤 | Implemented | 接口 |
| LOG-005 | 类型筛选 | — | 客户端过滤 | Implemented | 接口 |
| LOG-006 | 关键词搜索 | — | 客户端过滤 | Implemented | 接口 |
| LOG-007 | 日期范围筛选 | — | 客户端过滤 | Implemented | 接口 |
| LOG-008 | 分页 | — | 客户端分页 | Implemented | 接口 |
| LOG-009 | 日志导出（CSV） | — | 本地导出 | Implemented | UI 未验证 |
| LOG-010 | 日志清除 | Redfish | `LogService.ClearLog` | Implemented | 接口（未执行） |
| LOG-011 | 日志备注 | — | Redfish 无对应资源 | Blocked | — |
| LOG-012 | 远程 Syslog 设置 | — | Redfish 无对应资源 | Blocked | — |
| LOG-013 | Syslog 服务器与端口 | — | Redfish 无对应资源 | Blocked | — |

## 4. 电源

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| PWR-001 | 开机 / 强制关机 / 正常关机 | Redfish | `Reset`: On/ForceOff/GracefulShutdown | Implemented | 接口 |
| PWR-002 | 热重启 / 冷重启 | Redfish | ForceRestart；冷重启需先 ForceOff 再 On | Implemented | 接口 |
| PWR-003 | NMI | Redfish | `ResetType=Nmi` | Implemented | 接口 |
| PWR-004 | 按电源键 | Redfish | `PushPowerButton` | Implemented | 接口 |
| PWR-005 | 当前/平均/峰值/最低功耗 | Redfish | `PowerControl.PowerMetrics` | Implemented | 接口 |
| PWR-006 | 累计耗电量 | Redfish | `PowerMetrics.EnergykWh` | Implemented | 接口 |
| PWR-007 | 历史趋势 | Redfish | 轮询 + Swift Charts | Implemented | UI 未验证 |
| PWR-008 | 电源设备读数 | Redfish | `Power/PowerSupplies/*` | Implemented | 接口 |
| PWR-009 | 功耗告警阈值 | Redfish | `PowerLimit`（只读） | Implemented | 接口 |
| PWR-010 | 功耗上限策略设置 | — | Redfish 无写接口 | Blocked | — |
| PWR-011 | 电源冗余策略 | Redfish | `Power/Redundancy`（只读） | Implemented | 接口 |
| PWR-012 | 热备份配置 | — | Redfish 无写接口 | Blocked | — |
| PWR-013 | 主电源设备选择 | — | Redfish 无写接口 | Blocked | — |
| PWR-014 | 功率因数校正 | — | Redfish 无写接口 | Blocked | — |
| PWR-015 | 系统空余功率 | Redfish | `PowerControl` 相关字段 | Implemented | 接口 |
| PWR-016 | 功耗统计重置 | — | Redfish 无对应动作 | Blocked | — |

## 5. 温度与散热

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| THM-001 | 全部温度传感器 | Redfish | `Sensors/Temperatures` | Implemented | 接口 |
| THM-002 | CPU / 主板 / 进风 / 排风温度 | Redfish | 同上（按名称） | Implemented | 接口 |
| THM-003 | 温度警告与严重阈值 | Redfish | `UpperThresholdNonCritical/Critical` | Implemented | 接口 |
| THM-004 | 历史温度曲线 | Redfish | 轮询 + Charts | Implemented | UI 未验证 |
| THM-005 | 温度数据导出（CSV） | — | 本地导出 | Implemented | UI 未验证 |
| THM-006 | 风扇转速与健康 | Redfish | `Sensors/Fans` | Implemented | 接口 |
| THM-007 | 散热配置 | — | Redfish 无写接口 | Blocked | — |
| THM-008 | 自动风扇控制 | — | iDRAC 默认自动，RackPilot 不干预 | NotApplicable | — |
| THM-009 | 手动风扇控制（扩展） | IPMI | 规划中 | Pending | — |

## 6. 硬件

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| HW-001 | CPU 信息 | Redfish | `Systems/.../Processors` | Implemented | 接口 |
| HW-002 | 内存与插槽 | Redfish | `Systems/.../Memory` | Implemented | 接口 |
| HW-003 | 主板信息 | Redfish | `Chassis/.../Assembly` | Implemented | 接口 |
| HW-004 | PCIe 设备与功能 | Redfish | `PCIeDevice` / `PCIeFunction` | Implemented | 接口 |
| HW-005 | 网卡 | Redfish | `NetworkAdapters` / `EthernetInterfaces` | Implemented | 接口 |
| HW-006 | 风扇 / 电源 / 电池 | Redfish | Sensors + PowerSupplies | Implemented | 接口 |
| HW-007 | 电压传感器 | Redfish | `Sensors/Voltages` | Implemented | 接口 |
| HW-008 | 机箱入侵检测 | — | 传感器集合未包含 | Blocked | — |
| HW-009 | 硬件清册与健康 | Redfish | 各资源 `Status` | Implemented | 接口 |
| HW-010 | 硬件故障详情 | Redfish | 健康状态 + SEL | Implemented | 接口 |

## 7. 存储

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| STO-001 | RAID 控制器 | Redfish | `Storage/RAID.Integrated.1-1` | Implemented | 接口 |
| STO-002 | 物理磁盘 | Redfish | `Storage/Drives/*` | Implemented | 接口 |
| STO-003 | 虚拟磁盘 | Redfish | `Storage/Volumes/*` | Implemented | 接口 |
| STO-004 | 磁盘背板 | Redfish | `Chassis/Links/Contains` | Implemented | 接口 |
| STO-005 | 容量 / 健康 / RAID 状态 | Redfish | 资源字段 | Implemented | 接口 |
| STO-006 | 控制器电池与缓存 | Redfish | `StorageControllers` | Implemented | 接口 |
| STO-007 | 热备盘状态 | Redfish | `HotspareType`（只读） | Implemented | 接口 |
| STO-008 | 磁盘定位（闪烁） | — | Redfish 无对应动作 | Blocked | — |
| STO-009 | 虚拟磁盘创建 | — | Redfish 无 Action | Blocked | — |
| STO-010 | 虚拟磁盘删除 | — | Redfish 无 Action | Blocked | — |
| STO-011 | 卷一致性检查 | Redfish | `Volume.CheckConsistency` | Implemented | 接口（未执行） |
| STO-012 | 卷初始化 | Redfish | `Volume.Initialize` | Implemented | 接口（未执行） |
| STO-013 | 磁盘安全擦除 | Redfish | `Drive.SecureErase` | Implemented | 接口（未执行） |
| STO-014 | 外部配置管理 | — | Redfish 无 Action | Blocked | — |
| STO-015 | 存储任务与进度 | Redfish | `TaskService/Tasks` | Implemented | 接口 |

## 8. 虚拟控制台

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| KVM-001 | 独立控制台窗口 | Web | WKWebView、原页面临时凭据启动 | WebFallback | 真机已见登录画面；原生窗口集成待最终复验 |
| KVM-002 | 自动登录（免重复输入） | Web | `POST /data/login` + forwardUrl | Implemented | 接口 |
| KVM-003 | 键盘鼠标输入 | Web | HTML5 控制台自身 | WebFallback | — |
| KVM-004 | 全屏 / 缩放 | AppKit | 窗口与 pageZoom | Implemented | UI 未验证 |
| KVM-005 | Ctrl+Alt+Delete | Web | `applyMacro()`，索引 0，带确认和只读检查 | WebFallback | 本地回归通过；未向真机发送 |
| KVM-006 | 连接状态显示 | Web | 协议回调、解码帧率、无信号通知 | Implemented | JavaScriptCore 六项回归通过；真机视频可达 |
| KVM-007 | 断开 / 重新连接 | Web | 重新加载 | Implemented | UI 未验证 |
| KVM-008 | 控制台设置 | — | Redfish 无对应资源 | Blocked | — |
| KVM-009 | 最大会话数 / 活动会话 | Redfish | `GraphicalConsole.MaxConcurrentSessions`（只读） | Implemented | 接口 |
| KVM-010 | 远程存在端口配置 | Redfish | `NetworkProtocol.KVMIP.Port`（只读） | Implemented | 接口 |
| KVM-011 | 视频加密设置 | — | Redfish 无写接口 | Blocked | — |
| KVM-012 | 自动系统锁定 / 会话共享 | — | Redfish 无写接口 | Blocked | — |

## 9. 虚拟介质

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| VM-001 | 虚拟介质状态 | Redfish | `Managers/.../VirtualMedia` | Implemented | 接口 |
| VM-002 | 远程镜像挂载 | Redfish | `VirtualMedia.InsertMedia` | Implemented | 接口（未执行） |
| VM-003 | 弹出介质 | Redfish | `VirtualMedia.EjectMedia` | Implemented | 接口（未执行） |
| VM-004 | 本地 ISO 直接挂载 | — | 需 iDRAC 可访问的 URI | Blocked | — |
| VM-005 | 远程文件共享挂载 | Redfish | 同 InsertMedia（NFS/CIFS/HTTP URI） | Implemented | 接口（未执行） |
| VM-006 | 一次性启动设置 | Redfish | `Boot.BootSourceOverrideTarget` | Implemented | 接口 |
| VM-007 | 挂载状态与错误提示 | Redfish | 重新读取资源 | Implemented | UI 未验证 |

## 10. BIOS 与启动

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| BIO-001 | BIOS 设置读取 | Redfish | `Systems/.../Bios` | Implemented | 接口 |
| BIO-002 | BIOS 属性修改（待应用） | Redfish | `PATCH Bios/Settings` | Implemented | 接口（未执行） |
| BIO-003 | 待应用设置查看/清除 | Redfish | `Bios/Settings` | Implemented | 接口 |
| BIO-004 | 启动模式 / 启动顺序 | Redfish | `Boot` + `BootOptions` | Implemented | 接口 |
| BIO-005 | 一次性启动设备 | Redfish | `PATCH Boot.BootSourceOverrideTarget/Enabled` | Implemented | 接口（未执行） |
| BIO-006 | 系统配置文件 | Redfish | OEM 导出/导入 | Implemented | 接口 |
| BIO-007 | 配置任务创建 | Redfish | `TaskService` | Implemented | 接口 |
| BIO-008 | 重启后应用状态 | Redfish | 重新读取 Bios/Settings | Implemented | UI 未验证 |

## 11. iDRAC 设置

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| IDC-001 | IPv4 / IPv6 / DNS | Redfish | `Managers/.../EthernetInterfaces` | Implemented | 接口 |
| IDC-002 | VLAN | Redfish | `VLAN`（只读展示） | Implemented | 接口 |
| IDC-003 | 网络接口写配置 | Redfish | `PATCH EthernetInterfaces` | Implemented | 接口（未执行） |
| IDC-004 | 专用/共享网络模式 | — | Redfish 无写接口 | Blocked | — |
| IDC-005 | Web / SSH / Telnet / SNMP / IPMI / KVMIP 服务与端口 | Redfish | `NetworkProtocol` | Implemented | 接口 |
| IDC-006 | 服务端口修改 | Redfish | `PATCH NetworkProtocol` | Implemented | 接口（未执行） |
| IDC-007 | 时间与 NTP | Redfish | `NetworkProtocol.NTP` + `DateTime` | Implemented | 接口 |
| IDC-008 | 时区配置 | Redfish | `DateTimeLocalOffset`（只读） | Implemented | 接口 |
| IDC-009 | iDRAC 重置 | Redfish | `Manager.Reset` | Implemented | 接口（未执行） |
| IDC-010 | 恢复出厂设置 | Redfish | OEM 导入/重置能力 | Pending | — |

## 12. 用户与安全

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| USR-001 | 用户列表 | Redfish | `AccountService/Accounts` | Implemented | 接口 |
| USR-002 | 用户创建 | Redfish | `POST Accounts` | Implemented | 接口（未执行） |
| USR-003 | 用户删除 | Redfish | `DELETE Accounts/{id}` | Implemented | 接口（未执行） |
| USR-004 | 启用 / 禁用 | Redfish | `PATCH Enabled` | Implemented | 接口（未执行） |
| USR-005 | 密码修改 | Redfish | `PATCH Accounts/{id}` 的 `Password` | Implemented | 接口（未执行） |
| USR-006 | 角色与权限 | Redfish | `AccountService/Roles` | Implemented | 接口 |
| USR-007 | 当前登录会话 | Redfish | `/redfish/v1/Sessions` | Implemented | 接口 |
| USR-008 | 会话终止 | Redfish | `DELETE Sessions/{id}` | Implemented | 接口（未执行） |
| USR-009 | SSL 证书管理 | — | Redfish 无对应资源 | Blocked | — |
| USR-010 | LDAP / Active Directory | — | Redfish 无对应资源 | Blocked | — |
| USR-011 | 登录安全策略 | Redfish | `AccountService` 锁定策略（只读） | Implemented | 接口 |
| USR-012 | IP 访问限制 | — | Redfish 无对应资源 | Blocked | — |

## 13. 告警

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| ALT-001 | 事件服务状态 | Redfish | `EventService` | Implemented | 接口 |
| ALT-002 | 事件订阅列表 | Redfish | `EventService/Subscriptions` | Implemented | 接口 |
| ALT-003 | 邮件、SNMP、消息 ID 测试 | RACADM | `testemail` / `testtrap` / `eventfilters test` | Implemented | 本地测试通过；未发送真实通知 |
| ALT-004 | 告警启用/禁用与类别 | RACADM | `iDRAC.IPMILan.AlertEnable`，类别为本地筛选 | Implemented | 真机读取；写入未执行 |
| ALT-005 | 邮件目标 1–4 / SMTP 及认证 | RACADM / Web | `iDRAC.EmailAlert.n`、`RemoteHosts`、`postset?trapmail` | Implemented | 真机读取；保存未执行 |
| ALT-006 | SNMP 协议、团体字、端口及目标 1–8 | RACADM | `iDRAC.SNMP`、`iDRAC.SNMP.Alert.n` | Implemented | 真机读取；保存未执行 |
| ALT-007 | 事件过滤器、严重性、7 种通知通道 | RACADM | `eventfilters get/set -c <descriptor>` | Implemented | 真机全量读取；保存未执行 |
| ALT-008 | 自动事件响应策略 | RACADM | 设备 `Permitted Filter Actions` 约束 + 二次确认 + 回读 | Implemented | 本地校验；未触发真实电源操作 |

| ALT-009 | 远程 Syslog、功耗日志 | RACADM | `iDRAC.SysLog` | Implemented | 真机读取；保存未执行 |
| ALT-010 | 温度统计复现间隔 0–365 天 | RACADM | `eventfilters set -c idrac.alert.system.tmps.<severity> -r` | Implemented | 真机读取；保存未执行 |
| ALT-011 | Redfish 重试次数、重试间隔 | RACADM | `iDRAC.RedfishEventing` | Implemented | 真机读取；保存未执行 |
| ALT-012 | Redfish 忽略证书错误 | RACADM / Web | 当前 RACADM 标记只读；Web 写接口待调查 | Researching | 界面只读展示，不能宣称配置已覆盖 |

## 14. Lifecycle Controller

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| LC-001 | LC 状态与版本 | Redfish | Manager / FirmwareInventory | Implemented | 接口 |
| LC-002 | Lifecycle 日志 | Redfish | `Logs/Lclog` | Implemented | 接口 |
| LC-003 | 系统硬件清册 | Redfish | 各资源集合 | Implemented | 接口 |
| LC-004 | 配置任务 | Redfish | `TaskService` | Implemented | 接口 |
| LC-005 | 系统配置导出 | Redfish | `OemManager.ExportSystemConfiguration` | Implemented | 接口（未执行） |
| LC-006 | 系统配置导入 | Redfish | `OemManager.ImportSystemConfiguration` | Implemented | 接口（未执行） |
| LC-007 | 导入预览 | Redfish | `OemManager.ImportSystemConfigurationPreview` | Implemented | 接口（未执行） |
| LC-008 | 服务器配置备份/恢复 | Redfish | 导出 + 导入组合 | Implemented | 接口（未执行） |

## 15. 固件

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| FW-001 | 固件清册 | Redfish | `UpdateService/FirmwareInventory` | Implemented | 接口 |
| FW-002 | BIOS / iDRAC / RAID / 网卡固件 | Redfish | 同上（按组件） | Implemented | 接口 |
| FW-003 | 固件上传（HTTP Push） | Redfish | `POST FirmwareInventory` | Implemented | 接口（未执行） |
| FW-004 | 兼容性检查 | — | 设备侧任务结果 | Pending | — |
| FW-005 | 更新任务与进度 | Redfish | `TaskService` | Implemented | 接口 |
| FW-006 | 固件回滚 / 安装 | Redfish | `DellUpdateService.Install`（`InstallUpon`） | Implemented | 接口（未执行） |
| FW-007 | 更新结果与日志 | Redfish | LC 日志 | Implemented | 接口 |

## 16. 作业队列

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| JOB-001 | 作业列表 / 类型 / 状态 | Redfish | `TaskService/Tasks` | Implemented | 接口 |
| JOB-002 | 作业进度 | Redfish | `PercentComplete` | Implemented | 接口 |
| JOB-003 | 创建时间 / 详情 | Redfish | 任务字段 | Implemented | 接口 |
| JOB-004 | 作业取消与删除 | Redfish | `DELETE Tasks/{id}` | Implemented | 接口（未执行） |
| JOB-005 | 计划执行任务 | — | Redfish 无对应资源 | Blocked | — |
| JOB-006 | 待重启任务 | Redfish | 任务状态 | Implemented | 接口 |
| JOB-007 | 错误详情 | Redfish | 任务字段 | Implemented | 接口 |

## 17. 许可证

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| LIC-001 | 当前许可证与 Enterprise 状态 | WS-Man | `DCIM_License` | Implemented | 接口 |
| LIC-002 | 许可证详情 | WS-Man | `DCIM_License` 属性 | Implemented | 接口 |
| LIC-003 | 许可证导入/导出 | — | WS-Man 类不可用 | Blocked | — |
| LIC-004 | 已安装软件清单 | WS-Man | `DCIM_SoftwareIdentity` | Implemented | 接口 |

## 18. 诊断与其他

| ID | 功能 | 协议 | 接口 | 状态 | 验证 |
| --- | --- | --- | --- | --- | --- |
| DIG-001 | 健康汇总与异常传感器 | Redfish | Status + Sensors | Implemented | 接口 |
| DIG-002 | 严重事件汇总 | Redfish | SEL 过滤 | Implemented | 接口 |
| DIG-003 | SupportAssist / 技术支持报告 | — | Redfish 无对应服务 | Blocked | — |
| DIG-004 | 系统崩溃信息 | — | Redfish 无对应资源 | Blocked | — |
| DIG-005 | 机箱入侵状态 | — | 传感器集合未包含 | Blocked | — |
| DIG-006 | vFlash 管理 | — | Redfish 未暴露 | Blocked | — |
| DIG-007 | 已连接介质 | Redfish | `VirtualMedia` | Implemented | 接口 |
| DIG-008 | 主机操作系统设置 | — | Redfish 无对应资源 | Blocked | — |
| DIG-009 | 服务根能力自检 | Redfish | `/redfish/v1/` | Implemented | 接口 |

## 19. 覆盖率统计

统计口径：仅统计上表条目；`WebFallback` 不计入原生实现率。

| 指标 | 数值 |
| --- | --- |
| 条目总数 | 177 |
| 原生实现（Implemented） | 133 |
| WebFallback | 2 |
| Blocked（当前固件/协议不支持） | 37 |
| Pending | 4 |
| NotApplicable | 1 |
| **原生实现率** | 75.1% |
| **整体功能覆盖率**（含 WebFallback） | 76.3% |

> Blocked 项的根因均为「iDRAC7 2.65.65.65 的 Redfish 1.4 / 可用 WS-Man 类集合未暴露对应能力」，
> 需要 RACADM（SSH/Telnet）、IPMI 或 Web 私有接口补齐，详见 `docs/ROADMAP.md`。
