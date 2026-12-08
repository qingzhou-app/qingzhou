import Foundation

/// 落盘前脱敏 xray 配置：替换节点密码 / 密钥 / 中继凭据 / UUID 等敏感字段为 `<redacted>`，
/// 同时完整保留 `tag`、`protocol`、`address`、`port`、`streamSettings.sockopt.dialerProxy`、
/// `routing` 与 `dns`，保证 `enable.sh` 结构校验与故障诊断仍可用。
public enum XrayConfigRedactor {
    private static let redactedPlaceholder = "<redacted>"
    private static let sensitiveKeys: Set<String> = [
        "password", "pass", "auth", "id", "privatekey", "secretkey",
        "presharedkey", "shortid", "publickey", "serverpassword",
        "token", "secret", "key", "username", "user", "obfspassword", "email",
    ]

    public static func redact(_ jsonString: String) -> String {
        guard let data = jsonString.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) else {
            return "{}"
        }
        let clean = redactValue(raw)
        guard JSONSerialization.isValidJSONObject(clean),
              let outData = try? JSONSerialization.data(withJSONObject: clean, options: [.sortedKeys]),
              let text = String(data: outData, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    private static func redactValue(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                if sensitiveKeys.contains(k.lowercased()), !(v is [Any]), !(v is [String: Any]) {
                    out[k] = redactedPlaceholder
                } else {
                    out[k] = redactValue(v)
                }
            }
            return out
        }
        if let arr = value as? [Any] {
            return arr.map { redactValue($0) }
        }
        return value
    }
}
