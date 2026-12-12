import Foundation
import os

public enum HomebrewLookupError: Error, Sendable, Equatable {
    case emptyQuery
    case disallowedURL
    case disallowedRedirect
    case timedOut
    case offline
    case httpError(statusCode: Int)
    case invalidResponse
    case cancelled

    public var localizedMessage: String {
        switch self {
        case .emptyQuery:
            return "Enter an app name or cask."
        case .disallowedURL:
            return "Homebrew lookup is restricted to the configured HTTPS API endpoint."
        case .disallowedRedirect:
            return "Homebrew lookup blocked an unexpected redirect outside the allowed origin."
        case .timedOut:
            return "The Homebrew lookup timed out. Check your connection or paste a checksum manually."
        case .offline:
            return "Could not reach Homebrew. Check your internet connection or paste a checksum manually."
        case .httpError(let statusCode):
            return "Homebrew returned an unexpected error (HTTP \(statusCode)). Paste a checksum manually or try again later."
        case .invalidResponse:
            return "Homebrew returned an unreadable response. Paste a checksum manually or try again later."
        case .cancelled:
            return "Homebrew lookup was cancelled."
        }
    }
}

public struct HomebrewConfiguration: Sendable, Equatable {
    public let baseURL: URL
    public let allowInsecureLocalhost: Bool
    public let timeoutInterval: TimeInterval

    public static let production = HomebrewConfiguration(
        baseURL: URL(string: "https://formulae.brew.sh/api")!,
        allowInsecureLocalhost: false,
        timeoutInterval: 15
    )

    public init(
        baseURL: URL,
        allowInsecureLocalhost: Bool,
        timeoutInterval: TimeInterval = 15
    ) {
        self.baseURL = baseURL
        self.allowInsecureLocalhost = allowInsecureLocalhost
        self.timeoutInterval = timeoutInterval
    }

    public static func validated(
        baseURL: URL,
        allowInsecureLocalhost: Bool,
        timeoutInterval: TimeInterval = 15
    ) throws -> HomebrewConfiguration {
        guard let components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              components.user == nil,
              components.password == nil,
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            throw HomebrewLookupError.disallowedURL
        }

        let isAllowedScheme: Bool
        if scheme == "https" {
            isAllowedScheme = true
        } else if allowInsecureLocalhost && scheme == "http" && Self.isLoopbackHost(host) {
            isAllowedScheme = true
        } else {
            isAllowedScheme = false
        }

        guard isAllowedScheme else {
            throw HomebrewLookupError.disallowedURL
        }

        return HomebrewConfiguration(
            baseURL: baseURL,
            allowInsecureLocalhost: allowInsecureLocalhost,
            timeoutInterval: timeoutInterval
        )
    }

    public func isAllowedURL(_ url: URL) -> Bool {
        guard let candidate = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let expected = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              candidate.user == nil,
              candidate.password == nil,
              let candidateScheme = candidate.scheme?.lowercased(),
              let expectedScheme = expected.scheme?.lowercased(),
              let candidateHost = candidate.host?.lowercased(),
              let expectedHost = expected.host?.lowercased(),
              !candidateHost.isEmpty else {
            return false
        }

        if candidateScheme == "https" {
            // Allowed only if same origin as baseURL
        } else if allowInsecureLocalhost && candidateScheme == "http" && Self.isLoopbackHost(candidateHost) {
            // Allowed only for debug loopback origin
        } else {
            return false
        }

        guard candidateScheme == expectedScheme,
              candidateHost == expectedHost,
              Self.effectivePort(scheme: candidateScheme, port: candidate.port)
                == Self.effectivePort(scheme: expectedScheme, port: expected.port) else {
            return false
        }

        return true
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }

    private static func effectivePort(scheme: String, port: Int?) -> Int {
        if let port {
            return port
        }
        return scheme == "https" ? 443 : 80
    }
}

public struct HomebrewHTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let headers: [String: String]
    public let data: Data

    public init(statusCode: Int, headers: [String: String] = [:], data: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.data = data
    }

    public func headerValue(for name: String) -> String? {
        for (key, value) in headers {
            if key.caseInsensitiveCompare(name) == .orderedSame {
                return value
            }
        }
        return nil
    }
}

public protocol HomebrewHTTPTransport: Sendable {
    func send(
        _ request: URLRequest,
        configuration: HomebrewConfiguration
    ) async throws -> HomebrewHTTPResponse
}

public final class StrictOriginRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    public let configuration: HomebrewConfiguration
    private let rejectedTaskIDs = OSAllocatedUnfairLock<Set<Int>>(initialState: [])

    public init(configuration: HomebrewConfiguration) {
        self.configuration = configuration
        super.init()
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url, configuration.isAllowedURL(targetURL) else {
            let taskID = task.taskIdentifier
            rejectedTaskIDs.withLock { _ = $0.insert(taskID) }
            task.cancel()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    public func consumeDisallowedRedirect(forTaskIdentifier taskID: Int) -> Bool {
        rejectedTaskIDs.withLock { $0.remove(taskID) != nil }
    }
}

public final class URLSessionHomebrewTransport: HomebrewHTTPTransport, Sendable {
    public init() {}

    public func send(
        _ request: URLRequest,
        configuration: HomebrewConfiguration
    ) async throws -> HomebrewHTTPResponse {
        guard let url = request.url, configuration.isAllowedURL(url) else {
            throw HomebrewLookupError.disallowedURL
        }

        if Task.isCancelled {
            throw HomebrewLookupError.cancelled
        }

        let delegate = StrictOriginRedirectDelegate(configuration: configuration)
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        sessionConfig.urlCache = nil
        sessionConfig.httpCookieStorage = nil
        sessionConfig.httpShouldSetCookies = false
        sessionConfig.timeoutIntervalForRequest = configuration.timeoutInterval
        sessionConfig.timeoutIntervalForResource = configuration.timeoutInterval

        let session = URLSession(configuration: sessionConfig, delegate: delegate, delegateQueue: nil)
        let activeTaskBox = OSAllocatedUnfairLock<URLSessionDataTask?>(initialState: nil)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    defer {
                        activeTaskBox.withLock { $0 = nil }
                        session.finishTasksAndInvalidate()
                    }

                    // Always check disallowedRedirect FIRST so cancelled redirect tasks
                    // deterministically return .disallowedRedirect rather than .cancelled or 3xx.
                    let taskID = activeTaskBox.withLock { $0?.taskIdentifier } ?? -1
                    if taskID >= 0 && delegate.consumeDisallowedRedirect(forTaskIdentifier: taskID) {
                        continuation.resume(throwing: HomebrewLookupError.disallowedRedirect)
                        return
                    }

                    if let error {
                        continuation.resume(throwing: Self.mapTransportError(error))
                        return
                    }

                    guard let httpResponse = response as? HTTPURLResponse else {
                        continuation.resume(throwing: HomebrewLookupError.invalidResponse)
                        return
                    }

                    var normalizedHeaders: [String: String] = [:]
                    for (key, value) in httpResponse.allHeaderFields {
                        if let keyString = key as? String {
                            normalizedHeaders[keyString] = String(describing: value)
                        }
                    }

                    continuation.resume(
                        returning: HomebrewHTTPResponse(
                            statusCode: httpResponse.statusCode,
                            headers: normalizedHeaders,
                            data: data ?? Data()
                        )
                    )
                }

                activeTaskBox.withLock { $0 = task }

                if Task.isCancelled {
                    task.cancel()
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            let task = activeTaskBox.withLock { $0 }
            task?.cancel()
        }
    }

    private static func mapTransportError(_ error: Error) -> HomebrewLookupError {
        if let lookupError = error as? HomebrewLookupError {
            return lookupError
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorCancelled:
                return .cancelled
            case NSURLErrorTimedOut:
                return .timedOut
            case NSURLErrorNotConnectedToInternet,
                 NSURLErrorNetworkConnectionLost,
                 NSURLErrorCannotFindHost,
                 NSURLErrorCannotConnectToHost,
                 NSURLErrorDNSLookupFailed,
                 NSURLErrorInternationalRoamingOff,
                 NSURLErrorDataNotAllowed:
                return .offline
            default:
                return .offline
            }
        }
        return .invalidResponse
    }
}

public enum HomebrewQueryNormalizer {
    public static func candidateToken(from query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        // Explicitly block path-traversal or path-separator sequences from Stage 1 direct requests.
        if trimmed.contains("/") || trimmed.contains("\\") || trimmed.contains("..") {
            return nil
        }

        let lower = trimmed.lowercased()
        var result = ""
        var previousWasDash = false

        for scalar in lower.unicodeScalars {
            if scalar.isASCII && (CharacterSet.lowercaseLetters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) || scalar == "@") {
                result.unicodeScalars.append(scalar)
                previousWasDash = false
            } else if scalar == " " || scalar == "_" || scalar == "-" || scalar == "\t" {
                if !result.isEmpty && !previousWasDash {
                    result.append("-")
                    previousWasDash = true
                }
            }
        }

        let cleaned = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard !cleaned.isEmpty, !cleaned.contains("/"), !cleaned.contains("..") else {
            return nil
        }
        return cleaned
    }
}

public enum HomebrewIndexSearcher {
    public static func search(
        query: String,
        in casks: [HomebrewCask],
        limit: Int = 5
    ) -> [HomebrewCask] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else {
            return []
        }

        let lowerQuery = trimmed.lowercased()
        let normalizedToken = HomebrewQueryNormalizer.candidateToken(from: trimmed)

        var scored: [(tier: Int, cask: HomebrewCask)] = []

        for cask in casks {
            if let tier = matchTier(cask: cask, lowerQuery: lowerQuery, normalizedToken: normalizedToken) {
                scored.append((tier: tier, cask: cask))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.tier != rhs.tier {
                return lhs.tier < rhs.tier
            }
            if lhs.cask.token.count != rhs.cask.token.count {
                return lhs.cask.token.count < rhs.cask.token.count
            }
            return lhs.cask.token.localizedCaseInsensitiveCompare(rhs.cask.token) == .orderedAscending
        }

        return Array(scored.prefix(limit).map(\.cask))
    }

    private static func matchTier(
        cask: HomebrewCask,
        lowerQuery: String,
        normalizedToken: String?
    ) -> Int? {
        let tokenLower = cask.token.lowercased()
        let namesLower = cask.name.map { $0.lowercased() }
        let oldTokensLower = cask.oldTokens.map { $0.lowercased() }

        // Tier 0: Exact match across token, name[], or old_tokens[]
        if tokenLower == lowerQuery
            || (normalizedToken != nil && tokenLower == normalizedToken)
            || namesLower.contains(lowerQuery)
            || oldTokensLower.contains(lowerQuery)
            || (normalizedToken != nil && oldTokensLower.contains(normalizedToken!)) {
            return 0
        }

        // Tier 1: Prefix match
        if tokenLower.hasPrefix(lowerQuery)
            || (normalizedToken != nil && tokenLower.hasPrefix(normalizedToken!))
            || namesLower.contains(where: { $0.hasPrefix(lowerQuery) })
            || oldTokensLower.contains(where: { $0.hasPrefix(lowerQuery) })
            || (normalizedToken != nil && oldTokensLower.contains(where: { $0.hasPrefix(normalizedToken!) })) {
            return 1
        }

        // Tier 2: Substring match
        if tokenLower.contains(lowerQuery)
            || (normalizedToken != nil && tokenLower.contains(normalizedToken!))
            || namesLower.contains(where: { $0.contains(lowerQuery) })
            || oldTokensLower.contains(where: { $0.contains(lowerQuery) })
            || (normalizedToken != nil && oldTokensLower.contains(where: { $0.contains(normalizedToken!) })) {
            return 2
        }

        return nil
    }
}

public enum HomebrewSearchResult: Sendable, Equatable {
    case noResult
    case singleCask(HomebrewCask)
    case multipleMatches([HomebrewCask])
}

public protocol HomebrewSearching: Sendable {
    func search(query: String) async -> Result<HomebrewSearchResult, HomebrewLookupError>
}

public actor HomebrewCatalogRefreshCoordinator {
    private enum CacheMutation: Sendable {
        case none
        case save(data: Data, etag: String?)
    }

    private let configuration: HomebrewConfiguration
    private let transport: any HomebrewHTTPTransport
    private let cache: HomebrewCaskCache

    private var nextGeneration: UInt64 = 0
    private var activeGeneration: UInt64?
    private var inFlightTask: Task<Void, Never>?
    private var trackedRefreshTasks: [UInt64: Task<Void, Never>] = [:]
    private var waiters: [UUID: CheckedContinuation<Result<[HomebrewCask], HomebrewLookupError>, Never>] = [:]

    public init(
        configuration: HomebrewConfiguration,
        transport: any HomebrewHTTPTransport,
        cache: HomebrewCaskCache
    ) {
        self.configuration = configuration
        self.transport = transport
        self.cache = cache
    }

    public func fetchCatalog() async -> Result<[HomebrewCask], HomebrewLookupError> {
        if Task.isCancelled {
            return .failure(.cancelled)
        }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .failure(.cancelled))
                    return
                }
                waiters[waiterID] = continuation
                if inFlightTask == nil {
                    nextGeneration &+= 1
                    let generation = nextGeneration
                    activeGeneration = generation
                    let task = Task {
                        let (result, mutation) = await self.performCatalogFetch(generation: generation)
                        self.finishRefresh(generation: generation, result: result, mutation: mutation)
                        self.clearTrackedTask(generation: generation)
                    }
                    inFlightTask = task
                    trackedRefreshTasks[generation] = task
                }
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(waiterID)
            }
        }
    }

    public func waitForAllRefreshes() async {
        while true {
            let tasks = Array(trackedRefreshTasks.values)
            if tasks.isEmpty {
                break
            }
            for task in tasks {
                await task.value
            }
        }
    }

    private func clearTrackedTask(generation: UInt64) {
        trackedRefreshTasks.removeValue(forKey: generation)
    }

    private func isCurrentGeneration(_ generation: UInt64) -> Bool {
        activeGeneration == generation && !Task.isCancelled
    }

    private func clearETagIfCurrent(generation: UInt64) -> Bool {
        guard activeGeneration == generation, !Task.isCancelled else {
            return false
        }
        cache.clearETag()
        return true
    }

    private func cancelWaiter(_ waiterID: UUID) {
        if let continuation = waiters.removeValue(forKey: waiterID) {
            continuation.resume(returning: .failure(.cancelled))
        }
        if waiters.isEmpty {
            activeGeneration = nil
            inFlightTask?.cancel()
            inFlightTask = nil
        }
    }

    private func finishRefresh(
        generation: UInt64,
        result: Result<[HomebrewCask], HomebrewLookupError>,
        mutation: CacheMutation
    ) {
        guard activeGeneration == generation, !Task.isCancelled else {
            return
        }

        switch mutation {
        case .none:
            break
        case .save(let data, let etag):
            cache.save(data: data, etag: etag)
        }

        activeGeneration = nil
        inFlightTask = nil
        let pending = waiters
        waiters.removeAll()
        for continuation in pending.values {
            continuation.resume(returning: result)
        }
    }

    private func performCatalogFetch(
        generation: UInt64
    ) async -> (Result<[HomebrewCask], HomebrewLookupError>, CacheMutation) {
        guard isCurrentGeneration(generation) else {
            return (.failure(.cancelled), .none)
        }

        let catalogURL = configuration.baseURL.appendingPathComponent("cask.json")
        guard configuration.isAllowedURL(catalogURL) else {
            return (.failure(.disallowedURL), .none)
        }

        let cacheState = cache.readConditionalState()

        var request = URLRequest(url: catalogURL)
        request.httpMethod = "GET"
        request.timeoutInterval = configuration.timeoutInterval
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let etag = cacheState.etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        let response: HomebrewHTTPResponse
        do {
            response = try await transport.send(request, configuration: configuration)
        } catch let error as HomebrewLookupError {
            return (.failure(error), .none)
        } catch is CancellationError {
            return (.failure(.cancelled), .none)
        } catch {
            return (.failure(.invalidResponse), .none)
        }

        guard isCurrentGeneration(generation) else {
            return (.failure(.cancelled), .none)
        }

        switch response.statusCode {
        case 200:
            guard let catalog = try? JSONDecoder().decode(LossyHomebrewCatalog.self, from: response.data) else {
                return (.failure(.invalidResponse), .none)
            }
            return (
                .success(catalog.casks),
                .save(data: response.data, etag: response.headerValue(for: "ETag"))
            )

        case 304:
            if let snapshot = cacheState.validatedSnapshot {
                return (.success(snapshot.casks), .none)
            }
            // Cache body was missing or corrupt despite an ETag: clear ETag only if still current,
            // then retry once unconditionally.
            guard clearETagIfCurrent(generation: generation) else {
                return (.failure(.cancelled), .none)
            }

            var retryRequest = URLRequest(url: catalogURL)
            retryRequest.httpMethod = "GET"
            retryRequest.timeoutInterval = configuration.timeoutInterval
            retryRequest.setValue("application/json", forHTTPHeaderField: "Accept")

            let retryResponse: HomebrewHTTPResponse
            do {
                retryResponse = try await transport.send(retryRequest, configuration: configuration)
            } catch let error as HomebrewLookupError {
                return (.failure(error), .none)
            } catch is CancellationError {
                return (.failure(.cancelled), .none)
            } catch {
                return (.failure(.invalidResponse), .none)
            }

            guard isCurrentGeneration(generation) else {
                return (.failure(.cancelled), .none)
            }

            guard retryResponse.statusCode == 200 else {
                return (.failure(.httpError(statusCode: retryResponse.statusCode)), .none)
            }
            guard let catalog = try? JSONDecoder().decode(LossyHomebrewCatalog.self, from: retryResponse.data) else {
                return (.failure(.invalidResponse), .none)
            }
            return (
                .success(catalog.casks),
                .save(data: retryResponse.data, etag: retryResponse.headerValue(for: "ETag"))
            )

        default:
            return (.failure(.httpError(statusCode: response.statusCode)), .none)
        }
    }
}

public struct HomebrewAPIClient: HomebrewSearching, Sendable {
    public let configuration: HomebrewConfiguration
    public let transport: any HomebrewHTTPTransport
    public let cache: HomebrewCaskCache
    public let refreshCoordinator: HomebrewCatalogRefreshCoordinator

    public init(
        configuration: HomebrewConfiguration = .production,
        transport: any HomebrewHTTPTransport = URLSessionHomebrewTransport(),
        cache: HomebrewCaskCache = HomebrewCaskCache(),
        refreshCoordinator: HomebrewCatalogRefreshCoordinator? = nil
    ) {
        self.configuration = configuration
        self.transport = transport
        self.cache = cache
        self.refreshCoordinator = refreshCoordinator ?? HomebrewCatalogRefreshCoordinator(
            configuration: configuration,
            transport: transport,
            cache: cache
        )
    }

    public func search(query: String) async -> Result<HomebrewSearchResult, HomebrewLookupError> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.emptyQuery)
        }

        if Task.isCancelled {
            return .failure(.cancelled)
        }

        // Stage 1: Direct cask lookup by normalized token
        if let candidateToken = HomebrewQueryNormalizer.candidateToken(from: trimmed) {
            let directURL = configuration.baseURL
                .appendingPathComponent("cask")
                .appendingPathComponent("\(candidateToken).json")

            guard configuration.isAllowedURL(directURL) else {
                return .failure(.disallowedURL)
            }

            var request = URLRequest(url: directURL)
            request.httpMethod = "GET"
            request.timeoutInterval = configuration.timeoutInterval
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let response: HomebrewHTTPResponse
            do {
                response = try await transport.send(request, configuration: configuration)
            } catch let error as HomebrewLookupError {
                return .failure(error)
            } catch is CancellationError {
                return .failure(.cancelled)
            } catch {
                return .failure(.invalidResponse)
            }

            switch response.statusCode {
            case 200:
                guard let cask = try? JSONDecoder().decode(HomebrewCask.self, from: response.data) else {
                    return .failure(.invalidResponse)
                }
                return .success(.singleCask(cask))
            case 404:
                break // Fall through to Stage 2 index search
            default:
                return .failure(.httpError(statusCode: response.statusCode))
            }
        }

        if Task.isCancelled {
            return .failure(.cancelled)
        }

        // Stage 2: Cached cask.json index search fallback
        let catalogResult = await refreshCoordinator.fetchCatalog()
        switch catalogResult {
        case .failure(let error):
            return .failure(error)
        case .success(let casks):
            let matches = HomebrewIndexSearcher.search(query: trimmed, in: casks, limit: 5)
            switch matches.count {
            case 0:
                return .success(.noResult)
            case 1:
                return .success(.singleCask(matches[0]))
            default:
                return .success(.multipleMatches(matches))
            }
        }
    }
}
