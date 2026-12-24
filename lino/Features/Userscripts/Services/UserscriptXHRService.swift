import Foundation
import Network

struct UserscriptXHRRequest: Sendable {
    let requestID: String
    let method: String
    let urlString: String
    let headers: [String: String]
    let bodyData: Data?
    let responseType: String
    let timeoutMs: Double
    let anonymous: Bool
}

enum UserscriptXHRError: LocalizedError, Equatable {
    case invalidURL
    case disallowedScheme(String)
    case proxyUnavailable(String)
    case networkFailure(String, timedOut: Bool)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid URL"
        case .disallowedScheme(let scheme):
            return "Disallowed URL scheme: \(scheme)"
        case .proxyUnavailable(let detail):
            return "Space proxy unavailable: \(detail)"
        case .networkFailure(let detail, _):
            return detail
        }
    }
}

final class UserscriptXHRService {
    static let shared = UserscriptXHRService()

    private static let maxResponseBytes = 25 * 1024 * 1024
    private static let forbiddenHeaders: Set<String> = ["host", "content-length", "connection"]

    private let lock = NSLock()
    private var activeTasks: [String: (pageID: ObjectIdentifier, task: Task<Void, Never>)] = [:]

    /// Pure validation helper (tested directly in shift-left unit tests).
    static func validateTargetURL(_ urlString: String) -> Swift.Result<URL, UserscriptXHRError> {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), url.host != nil else {
            if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
               scheme != "http" && scheme != "https"
            {
                return .failure(.disallowedScheme(scheme))
            }
            return .failure(.invalidURL)
        }
        guard scheme == "http" || scheme == "https" else {
            return .failure(.disallowedScheme(scheme))
        }
        return .success(url)
    }

    /// Pure URLSessionConfiguration builder mirroring Space proxy routing.
    static func makeSessionConfiguration(
        proxyBinding: SpaceProxyBinding,
        localProxyPort: Int?,
        timeoutSeconds: TimeInterval,
        anonymous: Bool
    ) -> Swift.Result<URLSessionConfiguration, UserscriptXHRError> {
        let config = URLSessionConfiguration.ephemeral
        let clampedTimeout = timeoutSeconds > 0 ? min(max(timeoutSeconds, 1), 120) : 30
        config.timeoutIntervalForRequest = clampedTimeout
        config.timeoutIntervalForResource = max(clampedTimeout, 60)
        config.httpShouldSetCookies = !anonymous
        config.httpCookieAcceptPolicy = anonymous ? .never : .onlyFromMainDocumentDomain

        switch proxyBinding {
        case .system:
            break
        case .direct(let bypassSystemProxy):
            if bypassSystemProxy {
                if let port = localProxyPort,
                   let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port))
                {
                    let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
                    config.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: endpoint)]
                } else {
                    config.connectionProxyDictionary = [:]
                }
            } else {
                config.connectionProxyDictionary = [:]
            }
        case .node, .customNode, .savedProxy:
            guard let port = localProxyPort,
                  let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port))
            else {
                return .failure(.proxyUnavailable("SingBox proxy is not running for this Space"))
            }
            let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
            config.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: endpoint)]
        }

        return .success(config)
    }

    func send(
        _ request: UserscriptXHRRequest,
        spaceID: UUID,
        pageID: ObjectIdentifier,
        completion: @escaping @MainActor ([String: Any]) -> Void
    ) {
        let validatedURL: URL
        switch Self.validateTargetURL(request.urlString) {
        case .success(let url):
            validatedURL = url
        case .failure(let error):
            Task { @MainActor in
                completion(["error": error.localizedDescription, "status": 0])
            }
            return
        }

        let task = Task { [weak self] in
            defer { self?.removeActiveTask(requestID: request.requestID) }
            let result = await self?.execute(request: request, url: validatedURL, spaceID: spaceID)
                ?? ["error": "Cancelled", "status": 0]
            if Task.isCancelled { return }
            await MainActor.run {
                completion(result)
            }
        }

        lock.lock()
        activeTasks[request.requestID] = (pageID: pageID, task: task)
        lock.unlock()
    }

    func abort(requestID: String) {
        lock.lock()
        let entry = activeTasks.removeValue(forKey: requestID)
        lock.unlock()
        entry?.task.cancel()
    }

    func cancelAll(forPageID pageID: ObjectIdentifier) {
        lock.lock()
        let matchingKeys = activeTasks.filter { $0.value.pageID == pageID }.map(\.key)
        let tasks = matchingKeys.compactMap { activeTasks.removeValue(forKey: $0)?.task }
        lock.unlock()
        for t in tasks { t.cancel() }
    }

    private func removeActiveTask(requestID: String) {
        lock.lock()
        activeTasks.removeValue(forKey: requestID)
        lock.unlock()
    }

    private func execute(
        request: UserscriptXHRRequest,
        url: URL,
        spaceID: UUID
    ) async -> [String: Any] {
        let settings = SettingsStore.shared
        let env = settings.environmentSettings(for: spaceID)
        let binding = env.proxyBinding
        let customNodes = settings.customProxyNodes
        let savedProxies = settings.savedProxies
        let bypassLocal = settings.proxyBypassLocalNetworks
        let bypassRules = settings.proxyBypassRules

        var localProxyPort: Int? = nil
        if binding.requiresSingBox {
            localProxyPort = await withCheckedContinuation { continuation in
                SingBoxManager.shared.ensureProxyPortAsync(
                    for: spaceID,
                    binding: binding,
                    customNodes: customNodes,
                    savedProxies: savedProxies,
                    bypassLocalNetworks: bypassLocal,
                    bypassRules: bypassRules
                ) { port in
                    continuation.resume(returning: port)
                }
            }
        }

        let timeoutSeconds = request.timeoutMs > 0 ? request.timeoutMs / 1000.0 : 30.0
        let config: URLSessionConfiguration
        switch Self.makeSessionConfiguration(
            proxyBinding: binding,
            localProxyPort: localProxyPort,
            timeoutSeconds: timeoutSeconds,
            anonymous: request.anonymous
        ) {
        case .success(let built):
            config = built
        case .failure(let err):
            return ["error": err.localizedDescription, "status": 0]
        }

        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = request.method.isEmpty ? "GET" : request.method
        if let body = request.bodyData, urlRequest.httpMethod != "GET", urlRequest.httpMethod != "HEAD" {
            urlRequest.httpBody = body
        }
        for (name, value) in request.headers {
            guard !Self.forbiddenHeaders.contains(name.lowercased()) else { continue }
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }

        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard data.count <= Self.maxResponseBytes else {
                return ["error": "Response exceeds 25 MB limit", "status": 0]
            }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            let statusText = HTTPURLResponse.localizedString(forStatusCode: status)
            let finalURL = response.url?.absoluteString ?? url.absoluteString
            let contentType = http?.value(forHTTPHeaderField: "Content-Type") ?? ""

            var headerLines: [String] = []
            if let fields = http?.allHeaderFields {
                for (k, v) in fields {
                    headerLines.append("\(k): \(v)")
                }
                headerLines.sort()
            }
            let responseHeaders = headerLines.joined(separator: "\r\n")

            var payload: [String: Any] = [
                "status": status,
                "statusText": statusText,
                "responseHeaders": responseHeaders,
                "finalUrl": finalURL,
                "contentType": contentType
            ]

            let isBinary = request.responseType == "arraybuffer" || request.responseType == "blob"
            if isBinary {
                payload["responseBase64"] = data.base64EncodedString()
                payload["responseText"] = ""
            } else {
                payload["responseText"] = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1)
                    ?? ""
            }
            return payload
        } catch let err as URLError {
            return [
                "error": err.localizedDescription,
                "status": 0,
                "timedOut": err.code == .timedOut
            ]
        } catch {
            return [
                "error": error.localizedDescription,
                "status": 0
            ]
        }
    }
}
