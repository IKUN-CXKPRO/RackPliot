// SPDX-License-Identifier: Apache-2.0

import Foundation

struct ConfigurationAttribute: Identifiable, Sendable, Equatable {
    var id: String { key }
    var key: String
    var value: String
    var isReadOnly: Bool
    var isSecret: Bool { key.lowercased().contains("password") || key.lowercased().contains("encryptionkey") }
    var choices: [String] {
        if ["Enabled", "Disabled"].contains(value) { return ["Enabled", "Disabled"] }
        if ["Yes", "No"].contains(value) { return ["Yes", "No"] }
        if ["SNMPv1", "SNMPv2", "SNMPv3"].contains(value) { return ["SNMPv1", "SNMPv2", "SNMPv3"] }
        return []
    }
}

extension iDRACService {
    /// Discover groups from this firmware instead of assuming later iDRAC schemas.
    func configurationGroups() async throws -> [String] {
        let result = try await racadmExecute("get iDRAC")
        return result.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { RACADMArgument.isIdentifier($0) }.map { "iDRAC." + $0 }
    }

    func configurationAttributes(group: String) async throws -> [ConfigurationAttribute] {
        guard group.hasPrefix("iDRAC."), RACADMArgument.isIdentifier(group) else { throw RackPilotError.invalidURL(group) }
        let text = try await racadmExecute("get \(group)")
        // Indexed groups return a list of instances, not attributes.
        return RACADMClient.parseKeyValues(text).filter { !$0.key.contains("[") && !$0.key.hasPrefix("[Key") }.map {
            let readOnly = $0.key.hasPrefix("#")
            let key = readOnly ? String($0.key.dropFirst()) : $0.key
            let attribute = ConfigurationAttribute(key: key, value: $0.value, isReadOnly: readOnly)
            return ConfigurationAttribute(key: key, value: attribute.isSecret ? "" : $0.value, isReadOnly: readOnly)
        }
    }

    func configurationInstances(group: String) async throws -> [String] {
        guard group.hasPrefix("iDRAC."), RACADMArgument.isIdentifier(group) else { throw RackPilotError.invalidURL(group) }
        let text = try await racadmExecute("get \(group)")
        return text.components(separatedBy: .newlines).compactMap { line in
            guard let first = line.split(separator: " ").first else { return nil }
            let value = String(first)
            return value.hasPrefix(group + ".") && RACADMArgument.isIdentifier(value) ? value : nil
        }
    }

    /// Re-read every changed property. Passwords are write-only and reported separately.
    func saveConfiguration(group: String, changes: [String: String]) async throws -> Bool {
        let current = try await configurationAttributes(group: group)
        var hasWriteOnly = false
        for key in changes.keys.sorted() {
            guard let attribute = current.first(where: { $0.key == key }), !attribute.isReadOnly,
                  RACADMArgument.isIdentifier(key), let value = changes[key],
                  !value.contains("\0"), !value.contains("\n"), !value.contains("\r") else {
                throw RackPilotError.unsupported("属性不存在、只读或包含无效字符：\(key)")
            }
            guard attribute.choices.isEmpty || attribute.choices.contains(value) else {
                throw RackPilotError.unsupported("属性值无效：\(key)")
            }
            // Do not include a secret value in a surfaced RACADM command error.
            do { _ = try await racadmExecute("set \(group).\(key) \(RACADMArgument.quote(value))") }
            catch { throw RackPilotError.operationFailed("保存 \(key) 失败；之前的字段可能已保存，请刷新核对。") }
            if attribute.isSecret { hasWriteOnly = true; continue }
            let actual = try await configurationAttributes(group: group)
            guard actual.first(where: { $0.key == key })?.value == value else {
                throw RackPilotError.operationFailed("\(key) 已提交，但设备回读不一致；若连接中断，请使用新地址重新连接。")
            }
        }
        return hasWriteOnly
    }
}
