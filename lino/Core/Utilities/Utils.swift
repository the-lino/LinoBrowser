import Foundation
import os

/// Lightweight `OSSignposter` intervals for Instruments / `xctrace` profiling (near-zero overhead when detached).
enum PerformanceSignposts {
    static let signposter = OSSignposter(subsystem: "com.linobrowser.app", category: "Performance")
}

func extractDomainOrIP(from text: String) -> String? {
    guard let url = URL(string: text.hasPrefix("http") ? text : "https://\(text)") else {
        return nil
    }

    guard let host = url.host else {
        return nil
    }

    return host
}

private let ipv4HostRegex = try! NSRegularExpression(pattern: #"^(\d{1,3}\.){3}\d{1,3}$"#)
private let domainHostRegex = try! NSRegularExpression(
    pattern: #"^[a-zA-Z0-9]([a-zA-Z0-9\-]{0,61}[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9\-]{0,61}[a-zA-Z0-9])?)+$"#
)

func isValidURL(_ text: String) -> Bool {
    guard let host = extractDomainOrIP(from: text) else { return false }

    if host == "localhost" {
        return true
    }

    let range = NSRange(host.startIndex ..< host.endIndex, in: host)
    if ipv4HostRegex.firstMatch(in: host, options: [], range: range) != nil {
        return true
    }

    return domainHostRegex.firstMatch(in: host, options: [], range: range) != nil
}

func constructURL(from text: String) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
        return URL(string: trimmed)
    }
    guard isValidURL(trimmed) else { return nil }
    let host = extractDomainOrIP(from: trimmed)
    let scheme = (host == "localhost") ? "http" : "https"
    return URL(string: "\(scheme)://\(trimmed)")
}
