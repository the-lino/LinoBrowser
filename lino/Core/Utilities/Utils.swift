import Foundation
import os

/// Lightweight `OSSignposter` intervals for Instruments / `xctrace` profiling (near-zero overhead when detached).
enum PerformanceSignposts {
    static let signposter = OSSignposter(subsystem: "com.linobrowser.app", category: "Performance")
}

func extractDomainOrIP(from text: String) -> String? {
    guard !text.isEmpty else { return nil }
    guard let url = URL(string: text.hasPrefix("http") ? text : "https://\(text)") else {
        return nil
    }

    guard let host = url.host else {
        return nil
    }

    return host
}

@inline(__always)
private func isValidIPv4Host(_ utf8: String.UTF8View) -> Bool {
    var octets = 0
    var digits = 0
    for byte in utf8 {
        if byte == 46 { // '.'
            guard digits >= 1 && digits <= 3 else { return false }
            octets += 1
            digits = 0
            if octets > 3 { return false }
        } else if byte >= 48 && byte <= 57 {
            digits += 1
            if digits > 3 { return false }
        } else {
            return false
        }
    }
    return octets == 3 && digits >= 1 && digits <= 3
}

@inline(__always)
private func isValidDomainHost(_ utf8: String.UTF8View) -> Bool {
    var labelCount = 0
    var labelLen = 0
    var lastByte: UInt8 = 0
    for byte in utf8 {
        if byte == 46 { // '.'
            guard labelLen >= 1 && labelLen <= 63, lastByte != 45 else { return false }
            labelCount += 1
            labelLen = 0
            lastByte = 0
        } else {
            let isAlnum = (byte >= 48 && byte <= 57)
                || (byte >= 65 && byte <= 90)
                || (byte >= 97 && byte <= 122)
            if isAlnum {
                labelLen += 1
                if labelLen > 63 { return false }
                lastByte = byte
            } else if byte == 45 { // '-'
                guard labelLen > 0 else { return false }
                labelLen += 1
                if labelLen > 63 { return false }
                lastByte = byte
            } else {
                return false
            }
        }
    }
    return labelCount >= 1 && labelLen >= 1 && labelLen <= 63 && lastByte != 45
}

func isValidURL(_ text: String) -> Bool {
    let utf8 = text.utf8
    guard !utf8.isEmpty else { return false }

    // Fast path reject: whitespace or strings lacking both '.' and "localhost" cannot be valid URL hosts.
    var hasDot = false
    for byte in utf8 {
        if byte <= 32 { return false }
        if byte == 46 { hasDot = true }
    }
    if !hasDot && !text.contains("localhost") {
        return false
    }

    guard let host = extractDomainOrIP(from: text) else { return false }

    if host == "localhost" {
        return true
    }

    let hostUTF8 = host.utf8
    return isValidIPv4Host(hostUTF8) || isValidDomainHost(hostUTF8)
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
