// SPDX-License-Identifier: Apache-2.0

import SwiftUI

struct DeviceConfigurationView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var groups: [String] = []
    @State private var selected = "iDRAC.VirtualConsole"
    @State private var search = ""
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("设备高级配置").font(.title2.bold())
            Text("读取当前固件提供的配置组，补充目录服务、串口、控制台、自动恢复、日志等专用页面未覆盖的属性。带 # 标记的设备属性只读。")
                .foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            if loading { ProgressView("发现配置组…") }
            HStack(alignment: .top, spacing: 18) {
                VStack {
                    TextField("搜索配置组", text: $search).textFieldStyle(.roundedBorder)
                    List(selection: $selected) {
                        ForEach(groups.filter { search.isEmpty || title($0).localizedCaseInsensitiveContains(search) || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { group in
                            VStack(alignment: .leading) { Text(title(group)); Text(group).font(.caption).foregroundStyle(.secondary) }.tag(group)
                        }
                    }
                }.frame(width: 230)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(title(selected)).font(.headline)
                        NativeConfigurationEditor(group: selected).id(selected)
                    }.padding(8)
                }
            }
        }.padding(24).task {
            guard let service = environment.service else { return }
            loading = true
            do { groups = try await service.configurationGroups() }
            catch { self.error = error.localizedDescription }
            loading = false
        }
    }
    private func title(_ group: String) -> String {
        let key = group.replacingOccurrences(of: "iDRAC.", with: "")
        return ["ActiveDirectory":"Active Directory", "LDAP":"LDAP 目录服务", "LDAPRoleGroup":"LDAP 角色", "ADGroup":"AD 角色组",
                "VirtualConsole":"虚拟控制台设置", "VirtualMedia":"虚拟介质设置", "AutoOSLock":"自动系统锁定",
                "ASRConfig":"自动系统恢复", "Serial":"串口设置", "SerialRedirection":"串口重定向", "IPMISOL":"LAN 上串行",
                "SysLog":"远程系统日志", "Logging":"日志设置", "ServiceModule":"服务模块", "SupportAssist":"SupportAssist",
                "ServerBoot":"首次启动设备", "Time":"日期与时间", "NTPConfigGroup":"NTP", "SmartCard":"智能卡验证",
                "vFlashSD":"vFlash SD 卡", "vFlashPartition":"vFlash 分区", "SNMP.Alert":"陷阱目标", "EmailAlert":"邮件目标",
                "NIC":"网卡配置", "WebServer":"Web 服务", "SSH":"SSH 服务", "RedfishEventing":"Redfish 事件",
                "LocalSecurity":"本地安全", "IPBlocking":"IP 封锁", "OS-BMC":"操作系统至 iDRAC 直通"][key] ?? key
    }
}
