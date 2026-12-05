// SPDX-License-Identifier: Apache-2.0
//
//  WSManClient.swift
//  RackPilot
//
//  Native WS-Management client for the Dell DCIM profile. Used for the parts of
//  iDRAC7 that Redfish 1.4 does not expose (job creation, storage configuration
//  services, alert destinations, licenses, vFlash, ...).
//
//  Notes verified against a real R720xd / iDRAC7 2.65.65.65:
//  * Enumerate works for the DCIM view classes listed in `WSManClass`.
//  * The stack intermittently answers `InvalidResourceURI` ("Class not found")
//    for classes that do exist, so every request is retried with backoff.
//

import Foundation

/// A single DCIM instance returned by WS-Man, flattened to string properties.
struct WSManInstance: Identifiable, Hashable, Sendable {
    var className: String
    var properties: [String: String]

    var id: String {
        properties["InstanceID"] ?? properties["FQDD"] ?? properties["Name"] ?? className
    }

    func value(_ key: String) -> String? {
        guard let value = properties[key], !value.isEmpty else { return nil }
        return value
    }

    func int(_ key: String) -> Int? { value(key).flatMap(Int.init) }
    func bool(_ key: String) -> Bool? {
        switch value(key)?.lowercased() {
        case "true", "1", "yes", "enabled": return true
        case "false", "0", "no", "disabled": return false
        default: return nil
        }
    }

    var displayPairs: [(String, String)] {
        properties
            .filter { !$0.key.hasPrefix("__") }
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map { ($0.key, $0.value) }
    }
}

struct WSManFault: LocalizedError, Sendable {
    var subcode: String
    var reason: String
    var detail: String?

    var errorDescription: String? {
        if let detail, !detail.isEmpty {
            return "WS-Man 故障 \(subcode)：\(reason)（\(detail)）"
        }
        return "WS-Man 故障 \(subcode)：\(reason)"
    }
}

/// DCIM classes verified to enumerate on iDRAC7 2.65.65.65.
enum WSManClass: String, CaseIterable, Sendable {
    case chassis = "DCIM_Chassis"
    case systemView = "DCIM_SystemView"
    case computerSystem = "DCIM_ComputerSystem"
    case controllerView = "DCIM_ControllerView"
    case physicalDiskView = "DCIM_PhysicalDiskView"
    case virtualDiskView = "DCIM_VirtualDiskView"
    case enclosureView = "DCIM_EnclosureView"
    case powerSupplyView = "DCIM_PowerSupplyView"
    case fanView = "DCIM_FanView"
    case memoryView = "DCIM_MemoryView"
    case iDRACCardView = "DCIM_iDRACCardView"
    case biosString = "DCIM_BIOSString"
    case biosInteger = "DCIM_BIOSInteger"
    case softwareIdentity = "DCIM_SoftwareIdentity"
    case jobService = "DCIM_JobService"
    case nicView = "DCIM_NICView"
    case timeService = "DCIM_TimeService"
    case pciDeviceView = "DCIM_PCIDeviceView"
    case usbDeviceView = "DCIM_USBDeviceView"
    case biosService = "DCIM_BIOSService"
    case license = "DCIM_License"

    var displayName: String {
        switch self {
        case .chassis: return "机箱"
        case .systemView: return "系统"
        case .computerSystem: return "计算机系统"
        case .controllerView: return "存储控制器"
        case .physicalDiskView: return "物理磁盘"
        case .virtualDiskView: return "虚拟磁盘"
        case .enclosureView: return "磁盘背板"
        case .powerSupplyView: return "电源"
        case .fanView: return "风扇"
        case .memoryView: return "内存"
        case .iDRACCardView: return "iDRAC 卡"
        case .biosString: return "BIOS 字符串属性"
        case .biosInteger: return "BIOS 整数属性"
        case .softwareIdentity: return "已安装软件"
        case .jobService: return "作业服务"
        case .nicView: return "网卡"
        case .timeService: return "时间服务"
        case .pciDeviceView: return "PCIe 设备"
        case .usbDeviceView: return "USB 设备"
        case .biosService: return "BIOS 服务"
        case .license: return "许可证"
        }
    }
}

actor WSManClient {
    private let http: HTTPClient
    private let username: String
    private let password: String
    private let endpoint: String
    private let maxAttempts: Int

    init(baseURL: URL, username: String, password: String, timeout: TimeInterval = 60, maxAttempts: Int = 3) {
        self.http = HTTPClient(baseURL: baseURL, timeout: timeout)
        self.username = username
        self.password = password
        self.endpoint = baseURL.absoluteString + "/wsman"
        self.maxAttempts = maxAttempts
    }

    // MARK: - Public API

    func enumerate(_ className: String, maxElements: Int = 256) async throws -> [WSManInstance] {
        let body = Self.envelope(
            to: endpoint,
            resourceURI: Self.dcimURI(className),
            action: "http://schemas.xmlsoap.org/ws/2004/09/enumeration/Enumerate",
            body: """
            <wsen:Enumerate><wsman:OptimizeEnumeration/><wsman:MaxElements>\(maxElements)</wsman:MaxElements></wsen:Enumerate>
            """,
            messageID: UUID().uuidString
        )
        let response = try await send(body)
        let parsed = try WSManResponseParser.parse(response.text, className: className)
        if let fault = parsed.fault { throw fault }
        return parsed.instances
    }

    func get(_ className: String, selectors: [String: String] = [:]) async throws -> WSManInstance? {
        let selectorXML = selectors.isEmpty ? "" : Self.selectorSet(selectors)
        let body = Self.envelope(
            to: endpoint,
            resourceURI: Self.dcimURI(className),
            action: "http://schemas.xmlsoap.org/ws/2004/09/transfer/Get",
            body: selectorXML,
            messageID: UUID().uuidString,
            extraHeader: selectorXML.isEmpty ? "" : selectorXML
        )
        let response = try await send(body)
        let parsed = try WSManResponseParser.parse(response.text, className: className)
        if let fault = parsed.fault { throw fault }
        return parsed.instances.first
    }

    /// Invokes a DCIM method, e.g. `DCIM_JobService.CreateTargetedConfigJob`.
    func invoke(
        _ className: String,
        method: String,
        parameters: [String: String] = [:],
        selectors: [String: String] = [:]
    ) async throws -> WSManInstance? {
        let params = parameters
            .sorted { $0.key < $1.key }
            .map { "<p:\($0.key)>\(Self.escape($0.value))</p:\($0.key)>" }
            .joined()
        let selectorXML = selectors.isEmpty ? "" : Self.selectorSet(selectors)
        let body = """
        <p:\(method) xmlns:p="\(Self.dcimURI(className))">\(params)</p:\(method)>
        """
        let envelope = Self.envelope(
            to: endpoint,
            resourceURI: Self.dcimURI(className),
            action: "http://schemas.dmtf.org/wbem/wsman/1/wsman/Invoke",
            body: body,
            messageID: UUID().uuidString,
            extraHeader: selectorXML
        )
        let response = try await send(envelope)
        let parsed = try WSManResponseParser.parse(response.text, className: className)
        if let fault = parsed.fault { throw fault }
        return parsed.instances.first
    }

    // MARK: - Transport

    private func send(_ body: String) async throws -> HTTPResponse {
        var lastError: Error?
        for attempt in 1 ... maxAttempts {
            do {
                let response = try await http.request(
                    path: "/wsman",
                    method: "POST",
                    headers: [
                        "Content-Type": "application/soap+xml;charset=UTF-8",
                        "Authorization": "Basic " + Data("\(username):\(password)".utf8).base64EncodedString(),
                    ],
                    body: Data(body.utf8)
                )
                if response.status == 401 { throw RackPilotError.unauthorized }
                if response.status == 403 { throw RackPilotError.forbidden }
                guard (200 ..< 300).contains(response.status) else {
                    throw RackPilotError.httpStatus(response.status, body: response.text)
                }
                // Retry only on the intermittent "class not found" fault.
                if response.text.contains("InvalidResourceURI"), attempt < maxAttempts {
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 400_000_000)
                    continue
                }
                return response
            } catch let error as RackPilotError {
                lastError = error
                if error.requiresReauthentication { throw error }
                if attempt < maxAttempts {
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 400_000_000)
                    continue
                }
            } catch {
                lastError = error
                if attempt < maxAttempts {
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 400_000_000)
                    continue
                }
            }
        }
        throw lastError ?? RackPilotError.protocolFailure("WS-Man 请求失败")
    }

    // MARK: - Envelope construction

    static func dcimURI(_ className: String) -> String {
        "http://schemas.dell.com/wbem/wscim/1/cim-schema/2/root/dcim/\(className)"
    }

    private static func selectorSet(_ selectors: [String: String]) -> String {
        let items = selectors
            .sorted { $0.key < $1.key }
            .map { "<wsman:Selector Name=\"\($0.key)\">\(escape($0.value))</wsman:Selector>" }
            .joined()
        return "<wsman:SelectorSet>\(items)</wsman:SelectorSet>"
    }

    private static func envelope(
        to: String,
        resourceURI: String,
        action: String,
        body: String,
        messageID: String,
        extraHeader: String = ""
    ) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope"
                    xmlns:wsa="http://schemas.xmlsoap.org/ws/2004/08/addressing"
                    xmlns:wsman="http://schemas.dmtf.org/wbem/wsman/1/wsman.xsd"
                    xmlns:wsen="http://schemas.xmlsoap.org/ws/2004/09/enumeration">
          <s:Header>
            <wsa:To>\(to)</wsa:To>
            <wsman:ResourceURI s:mustUnderstand="true">\(resourceURI)</wsman:ResourceURI>
            <wsa:ReplyTo><wsa:Address s:mustUnderstand="true">http://schemas.xmlsoap.org/ws/2004/08/addressing/role/anonymous</wsa:Address></wsa:ReplyTo>
            <wsa:Action s:mustUnderstand="true">\(action)</wsa:Action>
            <wsman:MaxEnvelopeSize s:mustUnderstand="true">512000</wsman:MaxEnvelopeSize>
            <wsa:MessageID>uuid:\(messageID)</wsa:MessageID>
            <wsman:OperationTimeout>PT120S</wsman:OperationTimeout>
            \(extraHeader)
          </s:Header>
          <s:Body>\(body)</s:Body>
        </s:Envelope>
        """
    }

    static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// Minimal namespace-agnostic SOAP parser: collects leaf properties of every
/// instance element matching the requested class, plus SOAP fault details.
final class WSManResponseParser: NSObject, XMLParserDelegate {
    struct Result {
        var instances: [WSManInstance]
        var fault: WSManFault?
    }

    private let targetClass: String
    private var instances: [WSManInstance] = []
    private var current: [String: String]?
    private var currentKey: String?
    private var buffer = ""
    private var inFault = false
    private var faultSubcode = ""
    private var faultReason = ""
    private var faultDetail = ""
    private var depth = 0
    private var instanceDepth = -1

    private init(className: String) {
        self.targetClass = className
    }

    static func parse(_ xml: String, className: String) throws -> Result {
        let parser = WSManResponseParser(className: className)
        guard let data = xml.data(using: .utf8) else {
            throw RackPilotError.decoding("WS-Man 响应不是 UTF-8")
        }
        let xmlParser = XMLParser(data: data)
        xmlParser.delegate = parser
        xmlParser.shouldProcessNamespaces = false
        guard xmlParser.parse() else {
            throw RackPilotError.decoding(xmlParser.parserError?.localizedDescription ?? "XML 解析失败")
        }
        var fault: WSManFault?
        if parser.inFault {
            fault = WSManFault(subcode: parser.faultSubcode, reason: parser.faultReason, detail: parser.faultDetail)
        }
        return Result(instances: parser.instances, fault: fault)
    }

    private func localName(_ name: String) -> String {
        guard let colon = name.lastIndex(of: ":") else { return name }
        return String(name[name.index(after: colon)...])
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        depth += 1
        let name = localName(elementName)
        buffer = ""
        if name == "Fault" { inFault = true }
        if name == targetClass, current == nil {
            current = [:]
            instanceDepth = depth
            return
        }
        if current != nil, depth == instanceDepth + 1 {
            currentKey = name
        }
        if inFault, name == "Value" || name == "Text" || name == "FaultDetail" {
            currentKey = "__fault_" + name
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = localName(elementName)
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if let key = currentKey, !text.isEmpty {
            if key.hasPrefix("__fault_") {
                switch key {
                case "__fault_Value":
                    if faultSubcode.isEmpty { faultSubcode = text }
                case "__fault_Text":
                    if faultReason.isEmpty { faultReason = text }
                case "__fault_FaultDetail":
                    faultDetail = text
                default: break
                }
            } else if current != nil {
                current?[key] = text
            }
        }
        currentKey = nil
        if name == targetClass, let instance = current {
            instances.append(WSManInstance(className: targetClass, properties: instance))
            current = nil
            instanceDepth = -1
        }
        if name == "Fault" { inFault = false }
        depth -= 1
        buffer = ""
    }
}
