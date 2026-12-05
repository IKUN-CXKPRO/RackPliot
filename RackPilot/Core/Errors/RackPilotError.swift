// SPDX-License-Identifier: Apache-2.0
//
//  RackPilotError.swift
//  RackPilot
//
//  Single error type used across networking, services and view models.
//

import Foundation

enum RackPilotError: LocalizedError, Equatable {
    case notConnected
    case invalidURL(String)
    case invalidCredentials
    case unauthorized
    case forbidden
    case notFound(String)
    case httpStatus(Int, body: String)
    case redfishError(code: String, message: String, resolution: String?)
    case decoding(String)
    case transport(String)
    case timedOut
    case certificateRejected(CertificateFingerprint?)
    case unsupported(String)
    case protocolFailure(String)
    case operationFailed(String)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "尚未连接到 iDRAC。"
        case let .invalidURL(value):
            return "无效的地址：\(value)"
        case .invalidCredentials:
            return "用户名或密码错误。"
        case .unauthorized:
            return "会话已失效或凭据无效（401）。"
        case .forbidden:
            return "当前账户权限不足（403）。"
        case let .notFound(path):
            return "设备上不存在该资源：\(path)"
        case let .httpStatus(code, body):
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "HTTP \(code)" : "HTTP \(code)：\(trimmed.prefix(400))"
        case let .redfishError(code, message, resolution):
            if let resolution, !resolution.isEmpty {
                return "Redfish 错误 \(code)：\(message)（建议：\(resolution)）"
            }
            return "Redfish 错误 \(code)：\(message)"
        case let .decoding(detail):
            return "响应解析失败：\(detail)"
        case let .transport(detail):
            return "网络传输失败：\(detail)"
        case .timedOut:
            return "请求超时。"
        case let .certificateRejected(fingerprint):
            return "服务器证书指纹未受信任：\(fingerprint?.shortDescription ?? "未知")"
        case let .unsupported(what):
            return "当前固件不支持：\(what)"
        case let .protocolFailure(detail):
            return "协议层错误：\(detail)"
        case let .operationFailed(detail):
            return "操作失败：\(detail)"
        }
    }

    /// True when the failure is a credential/session problem and re-authentication may help.
    var requiresReauthentication: Bool {
        switch self {
        case .unauthorized, .invalidCredentials:
            return true
        case let .httpStatus(code, _):
            return code == 401
        default:
            return false
        }
    }
}

extension RackPilotError {
    static func from(urlError: URLError) -> RackPilotError {
        switch urlError.code {
        case .timedOut:
            return .timedOut
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .serverCertificateHasBadDate,
             .clientCertificateRejected, .clientCertificateRequired:
            return .certificateRejected(nil)
        default:
            return .transport(urlError.localizedDescription)
        }
    }
}
