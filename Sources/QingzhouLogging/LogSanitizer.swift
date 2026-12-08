import Foundation

/// 导出或复制日志前的脱敏器：剥离订阅 URL 里的凭据/Token 与原始代理分享链接。
public enum LogSanitizer {
    private static let proxyShareSchemes = #"(?:trojan|vmess|vless|ssr?|hy2|hysteria2|socks5|wireguard|wg|qingzhou-remote)://[^\s"'<>)]+"#
    private static let wireGuardConfSecretLine = #"(?mi)^([ \t]*(?:PrivateKey|PresharedKey)[ \t]*=[ \t]*)([^\s#;]+)"#
    private static let urlUserinfo = #"(https?://)([^/\s:@]+):([^/\s@]+)@"#
    private static let sensitiveQueryParam = #"([?&](?:token|key|secret|password|pass|auth|uuid|code|sub)=)([^&\s"'<>]+)"#

    public static func redact(_ text: String) -> String {
        var out = text
        if let regex = try? NSRegularExpression(pattern: proxyShareSchemes, options: [.caseInsensitive]) {
            let matches = regex.matches(in: out, range: NSRange(location: 0, length: (out as NSString).length))
            for m in matches.reversed() {
                let ns = out as NSString
                let full = ns.substring(with: m.range)
                if let sep = full.range(of: "://") {
                    let scheme = String(full[..<sep.lowerBound])
                    out = ns.replacingCharacters(in: m.range, with: "\(scheme)://<redacted>")
                }
            }
        }
        if let regex = try? NSRegularExpression(pattern: urlUserinfo, options: [.caseInsensitive]) {
            out = regex.stringByReplacingMatches(
                in: out,
                range: NSRange(location: 0, length: (out as NSString).length),
                withTemplate: "$1<redacted>@")
        }
        if let regex = try? NSRegularExpression(pattern: sensitiveQueryParam, options: [.caseInsensitive]) {
            out = regex.stringByReplacingMatches(
                in: out,
                range: NSRange(location: 0, length: (out as NSString).length),
                withTemplate: "$1<redacted>")
        }
        if let regex = try? NSRegularExpression(pattern: wireGuardConfSecretLine, options: []) {
            out = regex.stringByReplacingMatches(
                in: out,
                range: NSRange(location: 0, length: (out as NSString).length),
                withTemplate: "$1<redacted>")
        }
        return out
    }
}
