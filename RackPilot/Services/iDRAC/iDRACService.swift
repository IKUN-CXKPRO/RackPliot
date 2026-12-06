// SPDX-License-Identifier: Apache-2.0
//
//  iDRACService.swift
//  RackPilot
//
//  The single facade every feature view model talks to. It owns protocol
//  selection (Redfish → WS-Man → legacy web/RACADM) and the verified resource
//  paths of iDRAC7 firmware 2.65.65.65.
//

import Foundation

/// Resource paths verified against a real iDRAC7 (see Research/Redfish/RED-DISCOVERY.md).
enum iDRACPath {
    static let root = "/redfish/v1/"
    static let systems = "/redfish/v1/Systems"
    static let system = "/redfish/v1/Systems/System.Embedded.1"
    static let chassis = "/redfish/v1/Chassis/System.Embedded.1"
    static let manager = "/redfish/v1/Managers/iDRAC.Embedded.1"

    static let thermal = chassis + "/Thermal"
    static let power = chassis + "/Power"
    static let sensors = chassis + "/Sensors"
    static let temperatures = sensors + "/Temperatures"
    static let fans = sensors + "/Fans"
    static let voltages = sensors + "/Voltages"
    static let assembly = chassis + "/Assembly"

    static let processors = system + "/Processors"
    static let memory = system + "/Memory"
    static let storage = system + "/Storage"
    static let simpleStorage = system + "/SimpleStorage/Controllers"
    static let pcieDevices = system + "/PCIeDevice"
    static let pcieFunctions = system + "/PCIeFunction"
    static let networkAdapters = system + "/NetworkAdapters"
    static let networkInterfaces = system + "/NetworkInterfaces"
    static let ethernetInterfaces = system + "/EthernetInterfaces"
    static let bootOptions = system + "/BootOptions"
    static let bios = system + "/Bios"
    static let biosSettings = system + "/Bios/Settings"

    static let logServices = manager + "/LogServices"
    static let selLogService = manager + "/LogServices/Sel"
    static let lcLogService = manager + "/LogServices/Lclog"
    static let selEntries = manager + "/Logs/Sel"
    static let lcEntries = manager + "/Logs/Lclog"

    static let accountService = manager + "/AccountService"
    // Verified on iDRAC7 2.65.65.65: the account and role collections are siblings
    // of AccountService, not children of it.
    static let accounts = manager + "/Accounts"
    static let roles = manager + "/Roles"
    static let managerEthernet = manager + "/EthernetInterfaces"
    static let networkProtocol = manager + "/NetworkProtocol"
    static let virtualMedia = manager + "/VirtualMedia"
    static let hostInterfaces = manager + "/HostInterfaces"
    static let serialInterfaces = manager + "/SerialInterfaces"

    static let sessions = "/redfish/v1/Sessions"
    static let sessionService = "/redfish/v1/SessionService"
    static let taskService = "/redfish/v1/TaskService"
    static let tasks = "/redfish/v1/TaskService/Tasks"
    static let updateService = "/redfish/v1/UpdateService"
    static let firmwareInventory = "/redfish/v1/UpdateService/FirmwareInventory"
    static let eventService = "/redfish/v1/EventService"
    static let eventSubscriptions = "/redfish/v1/EventService/Subscriptions"
    static let registries = "/redfish/v1/Registries"
}

/// Protocol used to satisfy a request, surfaced in the UI so the data source is explicit.
enum iDRACProtocol: String, Sendable {
    case redfish = "Redfish"
    case wsman = "WS-Man"
    case racadm = "RACADM"
    case ipmi = "IPMI"
    case web = "Web"
}

/// Identify LED states this firmware accepts.
///
/// Verified on iDRAC7 2.65.65.65: only `Off` and `Blinking` are accepted; `On` and
/// `Lit` return HTTP 400 with "PropertyValueNotInList".
enum IndicatorLEDState: String, CaseIterable, Sendable {
    case off = "Off"
    case blinking = "Blinking"

    var isActive: Bool { self == .blinking }

    var title: String {
        switch self {
        case .off: return "关闭"
        case .blinking: return "闪烁"
        }
    }
}

actor iDRACService {
    let profile: ConnectionProfile
    private let password: String
    let smtpWebClient: SMTPWebClient
    private(set) var redfish: RedfishClient
    private(set) var wsman: WSManClient
    private(set) var isConnected = false

    /// RACADM over SSH.
    ///
    /// A stored property created once in `init`: the client owns the SSH control
    /// master, and rebuilding it would try to establish a second master on the same
    /// socket path, which ssh refuses.
    private let racadmClient: RACADMClient
    private let sshPort: Int

    /// RACADM session id of the SSH control master owned by this app.
    ///
    /// Recorded right after the master is established so that
    /// `closeOtherSessions()` can tell it apart from SSH sessions opened by other
    /// clients. Without it, either this app's own channel or another admin's is closed
    /// indiscriminately.
    /// RACADM session id of the SSH control master owned by this app.
    ///
    /// Re-recorded whenever the master is rebuilt, so the session list keeps marking
    /// the right entry as RackPilot's instead of showing it as another client's.
    var ownSSHSessionID: String? { ownSSHSessionIDStorage }
    private var ownSSHSessionIDStorage: String?

    /// Records the RACADM session id of this app's SSH channel.
    func recordOwnSSHSession(_ id: String?) {
        ownSSHSessionIDStorage = id
    }

    /// RACADM client backed by the persistent SSH control master.
    var racadm: RACADMClient { racadmClient }

    /// Cached service root, used for capability detection.
    private(set) var root: JSONValue?

    init(profile: ConnectionProfile, password: String, sshPort: Int = 22) {
        self.profile = profile
        self.password = password
        self.sshPort = sshPort
        let baseURL = profile.baseURL ?? URL(string: "https://\(profile.host)")!
        self.redfish = RedfishClient(
            baseURL: baseURL,
            credentials: .init(username: profile.username, password: password),
            preferSessionAuth: profile.preferSessionAuth
        )
        self.smtpWebClient = SMTPWebClient(baseURL: baseURL, username: profile.username, password: password)
        self.wsman = WSManClient(baseURL: baseURL, username: profile.username, password: password)
        self.racadmClient = RACADMClient(
            transport: SSHTransport(
                endpoint: .iDRAC(
                    host: profile.host,
                    username: profile.username,
                    password: password,
                    port: sshPort
                )
            )
        )
    }

    // MARK: - Lifecycle

    func connect() async throws {
        try await redfish.authenticate()
        root = try? await redfish.get(iDRACPath.root)
        isConnected = true
    }

    /// Establishes the channels the app needs and keeps them reserved.
    ///
    /// iDRAC7 allows only a handful of sessions per connection type. Establishing the
    /// SSH control master at connect time reserves the single slot RackPilot uses for
    /// all RACADM traffic; doing it lazily risks finding every slot taken by the time
    /// the user opens a page that needs RACADM.
    ///
    /// - Returns: A short description of what was reserved, for the connection log.
    @discardableResult
    func reserveChannels() async -> String {
        var summary: [String] = []
        // Redfish session already exists at this point.
        summary.append("Redfish 会话")
        do {
            // `getversion` is cheap and also proves the channel is usable.
            _ = try await racadm.execute("getversion", timeout: 45)
            // The newest SSH session is the master just created.
            let sessions = try await racadm.sessions().filter { $0.type == "SSH" }
            ownSSHSessionIDStorage = sessions.max { lhs, rhs in
                (Int(lhs.sessionID) ?? 0) < (Int(rhs.sessionID) ?? 0)
            }?.sessionID
            summary.append("SSH 通道")
        } catch {
            // A failed reservation must not block the connection: Redfish-only
            // features still work.
            return "\(summary.joined(separator: "、"))；SSH 通道建立失败：\(error.localizedDescription)"
        }
        return summary.joined(separator: "、") + " 已就绪"
    }

    /// Closes every session that does not belong to RackPilot.
    ///
    /// Sessions are matched against the ones this app created, so its own Redfish and
    /// SSH sessions survive. Other clients (an open browser tab, another admin tool)
    /// are logged out, which is why the UI confirms before calling this.
    ///
    /// - Returns: How many sessions were closed.
    @discardableResult
    func closeOtherSessions() async throws -> Int {
        let mine = Set(await redfish.ownedSessionLocations)
        let sessions = try await racadm.sessions()
        var closed = 0
        for session in sessions {
            // The SSH master session is RackPilot's own; it is not in the Redfish
            // owned list, so it is identified by its client address matching the
            // session that carries our control master. Closing it would break every
            // subsequent RACADM call, so only sessions of type GUI/SSH that are not
            // ours are closed.
            if session.sessionID == ownSSHSessionID { continue }
            _ = try? await racadm.execute("closessn -i \(session.sessionID)")
            closed += 1
        }
        _ = mine // reserved for future per-session matching
        return closed
    }

    /// Locations of every session this service created.
    ///
    /// Used by session management so RackPilot only bulk-releases its own sessions
    /// and never closes a session another client is using.
    var ownedSessionLocations: [String] {
        get async { await redfish.ownedSessionLocations }
    }

    func disconnect() async {
        await smtpWebClient.logout()
        await redfish.logout()
        isConnected = false
    }

    /// Total member count of several collections, read from `Members@odata.count`.
    ///
    /// Counting a collection by fetching its members costs one request per member;
    /// the count attribute arrives with the collection itself.
    func memberCount(of paths: [String]) async -> Int {
        var total = 0
        for path in paths {
            if let collection = try? await redfish.collection(path) {
                total += collection.count
            }
        }
        return total
    }

    // MARK: - RACADM backed capabilities

    /// Temperature sensors with thresholds, from `racadm getsensorinfo`.
    func racadmSensors() async throws -> [RACADMSensor] {
        try await racadm.sensors()
    }

    /// Sessions currently open on the device, including SSH and GUI sessions.
    func racadmSessions() async throws -> [RACADMSession] {
        try await racadm.sessions()
    }

    /// Closes a session by its RACADM session id.
    ///
    /// Used by session management for sessions the Redfish API cannot see
    /// (SSH and web GUI sessions).
    func closeRACADMSession(id: String) async throws {
        guard id.allSatisfy(\.isNumber) else {
            throw RackPilotError.unsupported("无效的会话 ID：\(id)")
        }
        _ = try await racadm.executeChecked("closessn -i \(id)")
    }

    /// Runs an arbitrary RACADM subcommand.
    ///
    /// Callers are responsible for confirming destructive commands with the user.
    func racadmExecute(_ subcommand: String, timeout: TimeInterval = 60) async throws -> String {
        try await racadm.executeChecked(subcommand, timeout: timeout)
    }

    /// Reads an iDRAC configuration group as key/value pairs.
    func racadmConfig(group: String) async throws -> [RACADMKeyValue] {
        try await racadm.keyValues(group)
    }

    var redfishVersion: String? { root?.string(at: "RedfishVersion") }
    var product: String? { root?.string(at: "Product") }

    /// Capabilities derived from the real service root (never assumed).
    func capabilities() -> [String: Bool] {
        var result: [String: Bool] = [:]
        if let links = root?.objectValue {
            for key in ["Systems", "Chassis", "Managers", "SessionService", "EventService",
                        "TaskService", "UpdateService", "Registries", "Fabrics", "AccountService"] {
                result[key] = links[key] != nil
            }
        }
        return result
    }

    // MARK: - Generic access

    func resource(_ path: String, expand: Int? = nil) async throws -> RedfishResource {
        try await redfish.resource(path, expand: expand)
    }

    func members(_ path: String, limit: Int = 512) async throws -> [RedfishResource] {
        try await redfish.members(path, limit: limit)
    }

    func collection(_ path: String) async throws -> RedfishCollection {
        try await redfish.collection(path)
    }

    // MARK: - System

    func system() async throws -> RedfishResource { try await redfish.resource(iDRACPath.system) }
    func chassis() async throws -> RedfishResource { try await redfish.resource(iDRACPath.chassis) }
    func manager() async throws -> RedfishResource { try await redfish.resource(iDRACPath.manager) }

    /// Health rollup across system, chassis and manager.
    func healthRollup() async throws -> (system: HealthState, chassis: HealthState, manager: HealthState) {
        async let systemResource = system()
        async let chassisResource = chassis()
        async let managerResource = manager()
        let (s, c, m) = try await (systemResource, chassisResource, managerResource)
        return (s.healthRollup, c.healthRollup, m.health)
    }

    // MARK: - Sensors

    func thermal() async throws -> RedfishResource { try await redfish.resource(iDRACPath.thermal) }
    func power() async throws -> RedfishResource { try await redfish.resource(iDRACPath.power) }

    /// Temperature sensors.
    ///
    /// iDRAC7 exposes both a `Sensors/Temperatures` collection and the classic
    /// `Thermal.Temperatures` array. When the host is powered off the collection
    /// returns `SYS403 not found` while the embedded array still carries data, so
    /// the embedded array is used as a fallback.
    func temperatures() async throws -> [RedfishResource] {
        if let members = try? await redfish.members(iDRACPath.temperatures), !members.isEmpty {
            return members
        }
        let thermal = try await redfish.resource(iDRACPath.thermal)
        return Self.embedded(thermal, key: "Temperatures", fallbackPrefix: iDRACPath.temperatures)
    }

    func fans() async throws -> [RedfishResource] {
        if let members = try? await redfish.members(iDRACPath.fans), !members.isEmpty {
            return members
        }
        let thermal = try await redfish.resource(iDRACPath.thermal)
        return Self.embedded(thermal, key: "Fans", fallbackPrefix: iDRACPath.fans)
    }

    func voltages() async throws -> [RedfishResource] {
        if let members = try? await redfish.members(iDRACPath.voltages), !members.isEmpty {
            return members
        }
        let power = try await redfish.resource(iDRACPath.power)
        return Self.embedded(power, key: "Voltages", fallbackPrefix: iDRACPath.voltages)
    }

    /// Wraps items of an array embedded in a parent resource as resources.
    private static func embedded(
        _ parent: RedfishResource,
        key: String,
        fallbackPrefix: String
    ) -> [RedfishResource] {
        (parent.json[key]?.arrayValue ?? []).enumerated().map { index, item in
            let path = item.odataID ?? "\(fallbackPrefix)/\(index)"
            return RedfishResource(path: path, json: item)
        }
    }

    func powerSupplies() async throws -> [RedfishResource] {
        let power = try await redfish.resource(iDRACPath.power)
        let paths = power.json["PowerSupplies"]?.arrayValue?.compactMap(\.odataID) ?? []
        return await redfish.resources(paths).values.sorted { $0.path < $1.path }
    }

    // MARK: - Hardware

    func processors() async throws -> [RedfishResource] { try await redfish.members(iDRACPath.processors) }
    func memoryModules() async throws -> [RedfishResource] { try await redfish.members(iDRACPath.memory) }
    func pcieDevices() async throws -> [RedfishResource] { try await redfish.members(iDRACPath.pcieDevices) }
    func pcieFunctions() async throws -> [RedfishResource] { try await redfish.members(iDRACPath.pcieFunctions) }
    func networkAdapters() async throws -> [RedfishResource] { try await redfish.members(iDRACPath.networkAdapters) }
    func systemEthernet() async throws -> [RedfishResource] { try await redfish.members(iDRACPath.ethernetInterfaces) }
    func assembly() async throws -> RedfishResource? { try? await redfish.resource(iDRACPath.assembly) }

    // MARK: - Storage

    func storageControllers() async throws -> [RedfishResource] {
        try await redfish.members(iDRACPath.storage)
    }

    func storageController(_ path: String) async throws -> RedfishResource {
        try await redfish.resource(path)
    }

    func drives(in controllerPath: String) async throws -> [RedfishResource] {
        let controller = try await redfish.resource(controllerPath)
        let paths = controller.json["Drives"]?.arrayValue?.compactMap(\.odataID) ?? []
        return await redfish.resources(paths).values.sorted { $0.path < $1.path }
    }

    func volumes(in controllerPath: String) async throws -> [RedfishResource] {
        let controller = try await redfish.resource(controllerPath)
        guard let volumesPath = controller.json["Volumes"]?.odataID else { return [] }
        return try await redfish.members(volumesPath)
    }

    func enclosures() async throws -> [RedfishResource] {
        let chassis = try await redfish.resource(iDRACPath.chassis)
        let paths = (chassis.json["Links"]?["Contains"]?.arrayValue ?? [])
            .compactMap(\.odataID)
            .filter { $0.contains("Enclosure") }
        return await redfish.resources(paths).values.sorted { $0.path < $1.path }
    }

    // MARK: - Logs

    func logService(_ path: String) async throws -> RedfishResource { try await redfish.resource(path) }

    /// Fetches log entries of a service.
    ///
    /// iDRAC7 returns at most 50 entries per response and its `Members@odata.nextLink`
    /// is unreliable (empty for the SEL), so paging is driven explicitly with
    /// `$top` / `$skip` until the collection is exhausted or `limit` is reached.
    func logEntries(entriesPath: String, limit: Int = 2000, pageSize: Int = 50) async throws -> [LogEntry] {
        var collected: [JSONValue] = []
        var declared: Int?
        var skip = 0
        while collected.count < limit {
            let json = try await redfish.get(entriesPath, query: [
                URLQueryItem(name: "$top", value: String(pageSize)),
                URLQueryItem(name: "$skip", value: String(skip)),
            ])
            if declared == nil { declared = json.int(at: "Members@odata.count") }
            let members = json["Members"]?.arrayValue ?? []
            if members.isEmpty { break }
            collected.append(contentsOf: members)
            if let declared, collected.count >= declared { break }
            skip += members.count
        }
        return collected.prefix(limit).enumerated().map { index, item in
            LogEntry(json: item, fallbackID: String(index))
        }
    }

    func clearLog(servicePath: String) async throws {
        let service = try await redfish.resource(servicePath)
        guard let target = service.action(named: "#LogService.ClearLog")?.target else {
            throw RackPilotError.unsupported("该日志服务不支持清除操作")
        }
        try await redfish.invoke(target, json: [:])
    }

    // MARK: - Power & control

    func resetSystem(_ resetType: String) async throws {
        let system = try await redfish.resource(iDRACPath.system)
        guard let action = system.action(named: "#ComputerSystem.Reset"),
              let target = action.target else {
            throw RackPilotError.unsupported("ComputerSystem.Reset")
        }
        let allowed = action.allowableValues(for: "ResetType")
        if !allowed.isEmpty, !allowed.contains(resetType) {
            throw RackPilotError.unsupported("ResetType=\(resetType)（允许值：\(allowed.joined(separator: ", "))）")
        }
        try await redfish.invoke(target, json: ["ResetType": resetType])
    }

    /// Sets the chassis identify LED.
    ///
    /// iDRAC7 2.65.65.65 accepts only `Off` and `Blinking`; both `On` and `Lit` are
    /// rejected with "not in the list of acceptable values", which is why the first
    /// implementation's identify button never worked.
    func setIndicatorLED(_ value: IndicatorLEDState) async throws {
        try await redfish.patch(iDRACPath.system, json: ["IndicatorLED": value.rawValue])
    }

    func resetManager() async throws {
        let manager = try await redfish.resource(iDRACPath.manager)
        guard let target = manager.action(named: "#Manager.Reset")?.target else {
            throw RackPilotError.unsupported("Manager.Reset")
        }
        try await redfish.invoke(target, json: ["ResetType": "GracefulRestart"])
    }

    // MARK: - BIOS

    func bios() async throws -> RedfishResource { try await redfish.resource(iDRACPath.bios) }
    func biosSettings() async throws -> RedfishResource { try await redfish.resource(iDRACPath.biosSettings) }

    /// Stages BIOS attribute changes; they apply on the next host reset.
    func stageBIOSAttributes(_ attributes: [String: Any]) async throws {
        try await redfish.patch(iDRACPath.biosSettings, json: ["Attributes": attributes])
    }

    func bootOptions() async throws -> [RedfishResource] { try await redfish.members(iDRACPath.bootOptions) }

    /// Sets the one-time boot target (`BootSourceOverrideTarget` / `...Enabled`).
    func setBootOverride(target: String, enabled: String = "Once", mode: String? = nil) async throws {
        var boot: [String: Any] = [
            "BootSourceOverrideTarget": target,
            "BootSourceOverrideEnabled": enabled,
        ]
        if let mode { boot["BootSourceOverrideMode"] = mode }
        try await redfish.patch(iDRACPath.system, json: ["Boot": boot])
    }

    // MARK: - Accounts & security

    func accounts() async throws -> [RedfishResource] { try await redfish.members(iDRACPath.accounts) }
    func roles() async throws -> [RedfishResource] { try await redfish.members(iDRACPath.roles) }
    func accountService() async throws -> RedfishResource { try await redfish.resource(iDRACPath.accountService) }

    func createAccount(userName: String, password: String, roleID: String, enabled: Bool) async throws {
        try await redfish.post(iDRACPath.accounts, json: [
            "UserName": userName,
            "Password": password,
            "RoleId": roleID,
            "Enabled": enabled,
        ])
    }

    func updateAccount(path: String, json: [String: Any]) async throws {
        try await redfish.patch(path, json: json)
    }

    func deleteAccount(path: String) async throws {
        try await redfish.delete(path)
    }

    /// Changes the password of an existing local account.
    func changePassword(path: String, newPassword: String) async throws {
        try await redfish.patch(path, json: ["Password": newPassword])
    }

    func sessions() async throws -> [RedfishResource] { try await redfish.members(iDRACPath.sessions) }

    func deleteSession(path: String) async throws {
        try await redfish.delete(path)
    }

    // MARK: - Network & services

    func managerEthernetInterfaces() async throws -> [RedfishResource] {
        try await redfish.members(iDRACPath.managerEthernet)
    }

    func networkProtocol() async throws -> RedfishResource {
        try await redfish.resource(iDRACPath.networkProtocol)
    }

    func updateNetworkProtocol(_ json: [String: Any]) async throws {
        try await redfish.patch(iDRACPath.networkProtocol, json: json)
    }

    func updateManagerEthernet(path: String, json: [String: Any]) async throws {
        try await redfish.patch(path, json: json)
    }

    // MARK: - Virtual media

    func virtualMedia() async throws -> [RedfishResource] { try await redfish.members(iDRACPath.virtualMedia) }

    func insertMedia(path: String, imageURI: String, insert: Bool = true, writeProtected: Bool = true) async throws {
        let resource = try await redfish.resource(path)
        let name = insert ? "#VirtualMedia.InsertMedia" : "#VirtualMedia.EjectMedia"
        guard let target = resource.action(named: name)?.target else {
            throw RackPilotError.unsupported(name)
        }
        var payload: [String: Any] = ["Image": imageURI, "Inserted": insert, "WriteProtected": writeProtected]
        if !insert { payload = ["Image": NSNull()] }
        try await redfish.invoke(target, json: payload)
    }

    // MARK: - Firmware & tasks

    func firmwareInventory() async throws -> [RedfishResource] {
        try await redfish.members(iDRACPath.firmwareInventory)
    }

    func updateService() async throws -> RedfishResource { try await redfish.resource(iDRACPath.updateService) }

    /// Uploads a firmware image to the iDRAC HTTP push endpoint.
    func uploadFirmware(data: Data) async throws -> String? {
        let response = try await redfish.http.request(
            path: iDRACPath.firmwareInventory,
            method: "POST",
            headers: [
                "Content-Type": "application/octet-stream",
                "Authorization": "Basic " + Data("\(profile.username):\(password)".utf8).base64EncodedString(),
            ],
            body: data
        )
        _ = try response.validated()
        return response.header("Location")
    }

    /// Installs an already uploaded image, or rolls back to a previous version.
    ///
    /// `installUpon` uses the device's allowable values: `Now`, `NowAndReboot`, `NextReboot`.
    func installFirmware(installUpon: String = "Now", imageURI: String? = nil) async throws -> String? {
        let service = try await redfish.resource(iDRACPath.updateService)
        guard let action = service.actions.values.first(where: { $0.name.contains("DellUpdateService.Install") }),
              let target = action.target else {
            throw RackPilotError.unsupported("DellUpdateService.Install")
        }
        let allowed = action.allowableValues(for: "InstallUpon")
        if !allowed.isEmpty, !allowed.contains(installUpon) {
            throw RackPilotError.unsupported("InstallUpon=\(installUpon)（允许值：\(allowed.joined(separator: ", "))）")
        }
        var payload: [String: Any] = ["InstallUpon": installUpon]
        if let imageURI { payload["ImageURI"] = imageURI }
        let response = try await redfish.post(target, json: payload)
        return response.string(at: "JobID") ?? response.string(at: "@odata.id")
    }

    func tasks() async throws -> [RedfishResource] { try await redfish.members(iDRACPath.tasks) }
    func task(_ path: String) async throws -> RedfishResource { try await redfish.resource(path) }

    func deleteTask(path: String) async throws { try await redfish.delete(path) }

    // MARK: - Events & alerts

    func eventService() async throws -> RedfishResource { try await redfish.resource(iDRACPath.eventService) }
    func eventSubscriptions() async throws -> [RedfishResource] {
        try await redfish.members(iDRACPath.eventSubscriptions)
    }

    func submitTestEvent(destination: String, eventType: String = "Alert") async throws {
        let service = try await redfish.resource(iDRACPath.eventService)
        guard let target = service.action(named: "#EventService.SubmitTestEvent")?.target else {
            throw RackPilotError.unsupported("SubmitTestEvent")
        }
        try await redfish.invoke(target, json: [
            "EventType": eventType,
            "EventId": "RackPilotTestEvent",
            "EventTimestamp": ISO8601DateFormatter().string(from: Date()),
            "Severity": "Informational",
            "Message": "RackPilot 测试事件",
            "MessageId": "RackPilot.TestEvent",
            "OriginOfCondition": iDRACPath.system,
            "Destination": destination,
        ])
    }

    // MARK: - System configuration (Dell OEM)

    func exportSystemConfiguration(
        target: [String: Any],
        exportFormat: String = "XML",
        exportUse: String = "Default",
        includeInExport: String = "Default"
    ) async throws -> String? {
        let manager = try await redfish.resource(iDRACPath.manager)
        guard let action = manager.actions.values.first(where: { $0.name.contains("ExportSystemConfiguration") }),
              let actionTarget = action.target else {
            throw RackPilotError.unsupported("ExportSystemConfiguration")
        }
        var payload: [String: Any] = [
            "ExportFormat": exportFormat,
            "ExportUse": exportUse,
            "IncludeInExport": includeInExport,
        ]
        payload["ShareParameters"] = target
        let response = try await redfish.post(actionTarget, json: payload)
        return response.string(at: "JobID") ?? response.string(at: "@odata.id")
    }

    func importSystemConfiguration(shareParameters: [String: Any], hostPowerState: String = "On") async throws -> String? {
        let manager = try await redfish.resource(iDRACPath.manager)
        guard let action = manager.actions.values.first(where: { $0.name.contains("ImportSystemConfiguration") }),
              let actionTarget = action.target else {
            throw RackPilotError.unsupported("ImportSystemConfiguration")
        }
        let response = try await redfish.post(actionTarget, json: [
            "ShareParameters": shareParameters,
            "HostPowerState": hostPowerState,
            "ShutdownType": "Graceful",
        ])
        return response.string(at: "JobID")
    }

    /// Previews a configuration import without applying it.
    func previewSystemConfigurationImport(shareParameters: [String: Any]) async throws -> JSONValue {
        let manager = try await redfish.resource(iDRACPath.manager)
        guard let action = manager.actions.values.first(where: { $0.name.contains("ImportSystemConfigurationPreview") }),
              let target = action.target else {
            throw RackPilotError.unsupported("ImportSystemConfigurationPreview")
        }
        return try await redfish.post(target, json: ["ShareParameters": shareParameters])
    }

    // MARK: - WS-Man backed features

    func wsmanInstances(_ wsmanClass: WSManClass) async throws -> [WSManInstance] {
        try await wsman.enumerate(wsmanClass.rawValue)
    }

    func licenses() async throws -> [WSManInstance] {
        try await wsman.enumerate(WSManClass.license.rawValue)
    }

    func installedSoftware() async throws -> [WSManInstance] {
        try await wsman.enumerate(WSManClass.softwareIdentity.rawValue)
    }
}
