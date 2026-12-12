import Darwin
import Foundation

public enum IncomingURLAction: Sendable, Equatable {
    case openFile(QuickSHARequest)
    case showColdLaunchInvalidRequest
    case ignoreMalformedRequest
}

public enum StartupWindowAction: Sendable, Equatable {
    case openFile(QuickSHARequest)
    case showEmptyState
    case showColdLaunchInvalidRequest
    case ignoreMalformedRequest
    case dismissPlaceholderWindow
}

public enum ReinvocationAction: Sendable, Equatable {
    case focusOnly
    case focusAndRecompute
}

public enum WindowLifecycleRouter {
    public static func routeIncomingURL(_ url: URL, openWindowCount: Int) -> IncomingURLAction {
        switch QuickSHAURLParser.parse(url) {
        case .success(let request):
            return .openFile(request)
        case .failure:
            return openWindowCount <= 0 ? .showColdLaunchInvalidRequest : .ignoreMalformedRequest
        }
    }

    public static func reinvocationAction(
        priorState: FileHashState,
        currentSnapshot: FileIdentitySnapshot?
    ) -> ReinvocationAction {
        switch priorState {
        case .ready(_, let priorSnapshot):
            if let currentSnapshot, currentSnapshot == priorSnapshot {
                return .focusOnly
            }
            return .focusAndRecompute

        case .calculating(let priorSnapshot, _):
            if let priorSnapshot {
                if let currentSnapshot, currentSnapshot == priorSnapshot {
                    return .focusOnly
                }
                return .focusAndRecompute
            }
            // Hashing has not captured an initial descriptor snapshot yet;
            // if the file still exists, allow the in-progress open to proceed,
            // otherwise recompute to surface the missing/changed error.
            return currentSnapshot != nil ? .focusOnly : .focusAndRecompute

        case .changedDuringHashing, .failed:
            return .focusAndRecompute
        }
    }
}

public struct AppStartupCoordinator: Sendable {
    public private(set) var hasFinishedLaunching: Bool = false
    public private(set) var openWindowCount: Int = 0
    public private(set) var hasOnlyPlaceholderWindow: Bool = false
    private var queuedURLs: [URL] = []

    public init() {}

    public mutating func windowCountChanged(openWindowCount: Int, hasOnlyPlaceholderWindow: Bool) {
        self.openWindowCount = max(0, openWindowCount)
        self.hasOnlyPlaceholderWindow = self.openWindowCount > 0 ? hasOnlyPlaceholderWindow : false
    }

    public mutating func receiveIncomingURLs(_ urls: [URL]) -> [StartupWindowAction] {
        guard !urls.isEmpty else {
            return []
        }
        if !hasFinishedLaunching {
            queuedURLs.append(contentsOf: urls)
            return []
        }
        return processURLs(urls)
    }

    public mutating func finishLaunching(cliFilePaths: [String]) -> [StartupWindowAction] {
        hasFinishedLaunching = true
        let pendingURLs = queuedURLs
        queuedURLs.removeAll()

        var actions: [StartupWindowAction] = []

        for path in cliFilePaths {
            if hasOnlyPlaceholderWindow {
                actions.append(.dismissPlaceholderWindow)
                hasOnlyPlaceholderWindow = false
                openWindowCount = max(0, openWindowCount - 1)
            }
            actions.append(.openFile(QuickSHARequest(rawPath: path, extraCount: 0)))
            openWindowCount += 1
        }

        if !pendingURLs.isEmpty {
            actions.append(contentsOf: processURLs(pendingURLs))
        }

        if actions.isEmpty && openWindowCount == 0 {
            actions.append(.showEmptyState)
            openWindowCount = 1
            hasOnlyPlaceholderWindow = true
        }

        return actions
    }

    private mutating func processURLs(_ urls: [URL]) -> [StartupWindowAction] {
        var actions: [StartupWindowAction] = []

        for url in urls {
            switch WindowLifecycleRouter.routeIncomingURL(url, openWindowCount: openWindowCount) {
            case .openFile(let request):
                if hasOnlyPlaceholderWindow {
                    actions.append(.dismissPlaceholderWindow)
                    hasOnlyPlaceholderWindow = false
                    openWindowCount = max(0, openWindowCount - 1)
                }
                actions.append(.openFile(request))
                openWindowCount += 1

            case .showColdLaunchInvalidRequest:
                actions.append(.showColdLaunchInvalidRequest)
                openWindowCount += 1
                hasOnlyPlaceholderWindow = true

            case .ignoreMalformedRequest:
                actions.append(.ignoreMalformedRequest)
            }
        }

        return actions
    }
}

@MainActor
public final class VerificationWindowRegistry<WindowID: Hashable> {
    public enum RouteResult {
        case focusedExisting(
            windowID: WindowID,
            coordinator: VerificationSessionCoordinator,
            action: ReinvocationAction
        )
        case createdNew(
            windowID: WindowID,
            coordinator: VerificationSessionCoordinator,
            shouldStartHashing: Bool
        )
    }

    private struct Entry {
        let windowID: WindowID
        let coordinator: VerificationSessionCoordinator
        var canonicalPath: String?
        var knownPaths: Set<String>
    }

    private let resolver: @Sendable (String) -> Result<ResolvedFileTarget, FileTargetError>
    private var entriesByID: [WindowID: Entry] = [:]
    private var insertionOrder: [WindowID] = []

    public init(
        resolver: @escaping @Sendable (String) -> Result<ResolvedFileTarget, FileTargetError> = {
            FileTargetResolver.resolve(path: $0)
        }
    ) {
        self.resolver = resolver
    }

    public var count: Int {
        entriesByID.count
    }

    public var isEmpty: Bool {
        entriesByID.isEmpty
    }

    public func coordinator(for windowID: WindowID) -> VerificationSessionCoordinator? {
        entriesByID[windowID]?.coordinator
    }

    public func remove(windowID: WindowID) {
        entriesByID.removeValue(forKey: windowID)
        insertionOrder.removeAll { $0 == windowID }
    }

    public static func normalizedLookupPaths(for rawPath: String) -> Set<String> {
        var paths: Set<String> = []
        guard !rawPath.isEmpty else {
            return paths
        }
        paths.insert(rawPath)

        guard rawPath.hasPrefix("/"), !rawPath.utf8.contains(0) else {
            return paths
        }

        let maxSymlinkHops = 32
        var visited: Set<String> = []
        var currentPath = rawPath

        for hop in 0...maxSymlinkHops {
            guard currentPath.hasPrefix("/"), !currentPath.utf8.contains(0) else {
                break
            }

            paths.insert(currentPath)
            let standardized = URL(fileURLWithPath: currentPath).standardizedFileURL.path
            paths.insert(standardized)

            if let resolvedPtr = Darwin.realpath(currentPath, nil) {
                defer { Darwin.free(resolvedPtr) }
                let resolved = String(cString: resolvedPtr)
                paths.insert(resolved)
                paths.insert(URL(fileURLWithPath: resolved).standardizedFileURL.path)
            }

            if let ancestorCanonical = longestExistingAncestorCanonicalPath(for: standardized) {
                paths.insert(ancestorCanonical)
            }

            let leafPreservingCanonical = canonicalParentPreservingLeaf(for: standardized)
            if let leafPreservingCanonical {
                paths.insert(leafPreservingCanonical)
            }

            guard hop < maxSymlinkHops else {
                break
            }

            let probePath = leafPreservingCanonical ?? standardized
            guard visited.insert(probePath).inserted else {
                break
            }

            var lstatBuffer = stat()
            guard Darwin.lstat(probePath, &lstatBuffer) == 0,
                  (lstatBuffer.st_mode & S_IFMT) == S_IFLNK else {
                break
            }

            guard let linkTarget = readSymlinkTarget(at: probePath), !linkTarget.isEmpty else {
                break
            }

            if linkTarget.hasPrefix("/") {
                currentPath = linkTarget
            } else {
                let lexicalTarget = URL(fileURLWithPath: standardized)
                    .deletingLastPathComponent()
                    .appendingPathComponent(linkTarget)
                    .standardizedFileURL.path
                paths.insert(lexicalTarget)

                currentPath = URL(fileURLWithPath: probePath)
                    .deletingLastPathComponent()
                    .appendingPathComponent(linkTarget)
                    .standardizedFileURL.path
            }
        }

        return paths
    }

    private static func longestExistingAncestorCanonicalPath(for standardizedPath: String) -> String? {
        guard standardizedPath.hasPrefix("/"), !standardizedPath.utf8.contains(0) else {
            return nil
        }

        var cursorURL = URL(fileURLWithPath: standardizedPath).standardizedFileURL
        var missingComponents: [String] = []

        while true {
            let cursorPath = cursorURL.path
            if let resolvedPtr = Darwin.realpath(cursorPath, nil) {
                defer { Darwin.free(resolvedPtr) }
                var resolvedURL = URL(fileURLWithPath: String(cString: resolvedPtr))
                for component in missingComponents.reversed() {
                    resolvedURL.appendPathComponent(component)
                }
                return resolvedURL.standardizedFileURL.path
            }

            if cursorPath == "/" || cursorPath.isEmpty {
                return nil
            }

            let component = cursorURL.lastPathComponent
            let parentURL = cursorURL.deletingLastPathComponent()
            if parentURL.path == cursorPath {
                return nil
            }

            missingComponents.append(component)
            cursorURL = parentURL
        }
    }

    private static func canonicalParentPreservingLeaf(for standardizedPath: String) -> String? {
        guard standardizedPath.hasPrefix("/"), !standardizedPath.utf8.contains(0) else {
            return nil
        }
        if standardizedPath == "/" {
            return "/"
        }

        let url = URL(fileURLWithPath: standardizedPath).standardizedFileURL
        let parentPath = url.deletingLastPathComponent().path
        let leaf = url.lastPathComponent
        guard !parentPath.isEmpty, !leaf.isEmpty, leaf != "/" else {
            return nil
        }
        guard let canonicalParent = longestExistingAncestorCanonicalPath(for: parentPath) else {
            return nil
        }
        return URL(fileURLWithPath: canonicalParent)
            .appendingPathComponent(leaf)
            .standardizedFileURL.path
    }

    private static func readSymlinkTarget(at path: String) -> String? {
        guard !path.isEmpty, !path.utf8.contains(0) else {
            return nil
        }

        var bufferSize = max(Int(PATH_MAX), 1024)
        let maxBufferSize = 65_536
        while bufferSize <= maxBufferSize {
            var buffer = [CChar](repeating: 0, count: bufferSize)
            let length = Darwin.readlink(path, &buffer, bufferSize)
            if length < 0 {
                return nil
            }
            if length < bufferSize {
                let bytes = buffer.prefix(length).map { UInt8(bitPattern: $0) }
                guard !bytes.contains(0) else {
                    return nil
                }
                return String(decoding: bytes, as: UTF8.self)
            }
            bufferSize *= 2
        }
        return nil
    }

    public func route(
        request: QuickSHARequest,
        makeSession: (Result<ResolvedFileTarget, FileTargetError>, QuickSHARequest) -> VerificationSessionCoordinator,
        registerNewWindow: (VerificationSessionCoordinator) -> WindowID
    ) -> RouteResult {
        let resolution = resolver(request.rawPath)
        let incomingPaths = Self.normalizedLookupPaths(for: request.rawPath)

        if let matchedID = findMatchingWindowID(resolution: resolution, incomingPaths: incomingPaths),
           var entry = entriesByID[matchedID] {
            entry.knownPaths.formUnion(incomingPaths)
            if case .success(let resolved) = resolution {
                entry.canonicalPath = resolved.canonicalPath
                entry.knownPaths.insert(resolved.canonicalPath)
                entry.knownPaths.insert(resolved.originalPath)
                entry.knownPaths.formUnion(Self.normalizedLookupPaths(for: resolved.canonicalPath))
            }
            entriesByID[matchedID] = entry

            let action = entry.coordinator.reinvoke(
                extraCount: request.extraCount,
                resolution: resolution
            )
            return .focusedExisting(
                windowID: matchedID,
                coordinator: entry.coordinator,
                action: action
            )
        }

        let session = makeSession(resolution, request)
        let windowID = registerNewWindow(session)

        var knownPaths = incomingPaths
        let canonicalPath: String?
        let shouldStartHashing: Bool
        switch resolution {
        case .success(let resolved):
            canonicalPath = resolved.canonicalPath
            knownPaths.insert(resolved.canonicalPath)
            knownPaths.insert(resolved.originalPath)
            knownPaths.formUnion(Self.normalizedLookupPaths(for: resolved.canonicalPath))
            shouldStartHashing = true
        case .failure:
            canonicalPath = nil
            shouldStartHashing = false
        }

        entriesByID[windowID] = Entry(
            windowID: windowID,
            coordinator: session,
            canonicalPath: canonicalPath,
            knownPaths: knownPaths
        )
        insertionOrder.append(windowID)

        return .createdNew(
            windowID: windowID,
            coordinator: session,
            shouldStartHashing: shouldStartHashing
        )
    }

    private func findMatchingWindowID(
        resolution: Result<ResolvedFileTarget, FileTargetError>,
        incomingPaths: Set<String>
    ) -> WindowID? {
        switch resolution {
        case .success(let resolved):
            // 1. Prefer exact canonical path match.
            for id in insertionOrder {
                guard let entry = entriesByID[id] else { continue }
                if entry.canonicalPath == resolved.canonicalPath {
                    return id
                }
            }
            // 2. Fall back to known paths (e.g., an earlier error window whose file later appeared).
            for id in insertionOrder {
                guard let entry = entriesByID[id] else { continue }
                if entry.knownPaths.contains(resolved.canonicalPath)
                    || !entry.knownPaths.isDisjoint(with: incomingPaths) {
                    return id
                }
            }
            return nil

        case .failure:
            for id in insertionOrder {
                guard let entry = entriesByID[id] else { continue }
                if let canonical = entry.canonicalPath, incomingPaths.contains(canonical) {
                    return id
                }
                if !entry.knownPaths.isDisjoint(with: incomingPaths) {
                    return id
                }
            }
            return nil
        }
    }
}
