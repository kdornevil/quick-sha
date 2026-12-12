import Foundation
import os

public enum HomebrewLookupPhase: Sendable, Equatable {
    case idle
    case searching(normalizedQuery: String)
    case emptyQueryValidation
    case noResult
    case multipleMatches([HomebrewCask])
    case confirmed(HomebrewConfirmedResult)
    case unconfirmed(caskDisplayName: String, token: String, reason: HomebrewUnconfirmedReason)
    case error(HomebrewLookupError)
}

@MainActor
public final class VerificationSessionCoordinator {
    public private(set) var target: ResolvedFileTarget?
    public let rawPath: String
    public private(set) var extraCount: Int
    public private(set) var hashState: FileHashState
    public private(set) var expectedInput: String = ""
    public private(set) var expectedSourceNote: String?
    public var isLookupExpanded: Bool = false {
        didSet {
            if isLookupExpanded != oldValue {
                onStateChange?()
            }
        }
    }
    public private(set) var lookupQuery: String
    public private(set) var lookupStatusText: String?
    public private(set) var lookupPhase: HomebrewLookupPhase = .idle
    public private(set) var hashGeneration: UInt64 = 0
    public private(set) var lookupGeneration: UInt64 = 0
    public private(set) var isClosed: Bool = false

    public var onStateChange: (() -> Void)?

    public var verdict: ComparisonVerdict? {
        ChecksumComparator.evaluate(hashState: hashState, expectedInput: expectedInput)
    }

    public var displayName: String {
        target?.displayName ?? URL(fileURLWithPath: rawPath).lastPathComponent
    }

    public var canonicalPath: String? {
        target?.canonicalPath
    }

    public var skippedItemsNote: String? {
        if extraCount <= 0 {
            return nil
        }
        if extraCount == 1 {
            return "Verifying the first selected file; 1 additional item was skipped."
        }
        return "Verifying the first selected file; \(extraCount) additional items were skipped."
    }

    private let hasher: any FileHashing
    private let homebrewClient: any HomebrewSearching
    private let snapshotProvider: @Sendable (String) -> FileIdentitySnapshot?
    private let resolver: @Sendable (String) -> Result<ResolvedFileTarget, FileTargetError>

    private var hashTask: Task<Void, Never>?
    private var lookupTask: Task<Void, Never>?
    private var trackedHashTasks: [UInt64: Task<Void, Never>] = [:]
    private var trackedLookupTasks: [UInt64: Task<Void, Never>] = [:]
    private let pendingMainActorCallbacks = OSAllocatedUnfairLock<[UUID: Task<Void, Never>]>(initialState: [:])

    public init(
        target: ResolvedFileTarget,
        extraCount: Int = 0,
        hasher: any FileHashing = FileHasher(),
        homebrewClient: any HomebrewSearching = HomebrewAPIClient(),
        snapshotProvider: @escaping @Sendable (String) -> FileIdentitySnapshot? = {
            FileIdentitySnapshot.current(atCanonicalPath: $0)
        },
        resolver: @escaping @Sendable (String) -> Result<ResolvedFileTarget, FileTargetError> = {
            FileTargetResolver.resolve(path: $0)
        }
    ) {
        self.target = target
        self.rawPath = target.originalPath
        self.extraCount = max(0, extraCount)
        self.hashState = .calculating(snapshot: nil, progress: nil)
        self.lookupQuery = FilenameAppNameGuesser.guess(fromFilename: target.displayName)
        self.hasher = hasher
        self.homebrewClient = homebrewClient
        self.snapshotProvider = snapshotProvider
        self.resolver = resolver
    }

    public init(
        rawPath: String,
        resolutionError: FileTargetError,
        extraCount: Int = 0,
        hasher: any FileHashing = FileHasher(),
        homebrewClient: any HomebrewSearching = HomebrewAPIClient(),
        snapshotProvider: @escaping @Sendable (String) -> FileIdentitySnapshot? = {
            FileIdentitySnapshot.current(atCanonicalPath: $0)
        },
        resolver: @escaping @Sendable (String) -> Result<ResolvedFileTarget, FileTargetError> = {
            FileTargetResolver.resolve(path: $0)
        }
    ) {
        self.target = nil
        self.rawPath = rawPath
        self.extraCount = max(0, extraCount)
        self.hashState = .failed(resolutionError)
        self.lookupQuery = FilenameAppNameGuesser.guess(fromFilename: URL(fileURLWithPath: rawPath).lastPathComponent)
        self.hasher = hasher
        self.homebrewClient = homebrewClient
        self.snapshotProvider = snapshotProvider
        self.resolver = resolver
    }

    public convenience init(
        request: QuickSHARequest,
        hasher: any FileHashing = FileHasher(),
        homebrewClient: any HomebrewSearching = HomebrewAPIClient(),
        snapshotProvider: @escaping @Sendable (String) -> FileIdentitySnapshot? = {
            FileIdentitySnapshot.current(atCanonicalPath: $0)
        },
        resolver: @escaping @Sendable (String) -> Result<ResolvedFileTarget, FileTargetError> = {
            FileTargetResolver.resolve(path: $0)
        }
    ) {
        switch resolver(request.rawPath) {
        case .success(let resolved):
            self.init(
                target: resolved,
                extraCount: request.extraCount,
                hasher: hasher,
                homebrewClient: homebrewClient,
                snapshotProvider: snapshotProvider,
                resolver: resolver
            )
        case .failure(let error):
            self.init(
                rawPath: request.rawPath,
                resolutionError: error,
                extraCount: request.extraCount,
                hasher: hasher,
                homebrewClient: homebrewClient,
                snapshotProvider: snapshotProvider,
                resolver: resolver
            )
        }
    }

    // MARK: - Hashing lifecycle

    public func startHashing() {
        guard !isClosed, let canonicalPath = target?.canonicalPath else {
            return
        }

        hashGeneration &+= 1
        let generation = hashGeneration

        hashTask?.cancel()
        hashTask = nil

        // Synchronously clear any stale digest & verdict before starting the fresh hash.
        hashState = .calculating(snapshot: nil, progress: nil)
        onStateChange?()

        let activeHasher = hasher
        let onStartedHandler: @Sendable (FileIdentitySnapshot) -> Void = { [weak self] snapshot in
            guard let self else { return }
            let callbackID = UUID()
            self.pendingMainActorCallbacks.withLock { state in
                state[callbackID] = Task { @MainActor [weak self] in
                    self?.handleHashStarted(snapshot, generation: generation)
                    self?.pendingMainActorCallbacks.withLock { _ = $0.removeValue(forKey: callbackID) }
                }
            }
        }
        let onProgressHandler: @Sendable (HashProgress) -> Void = { [weak self] progress in
            guard let self else { return }
            let callbackID = UUID()
            self.pendingMainActorCallbacks.withLock { state in
                state[callbackID] = Task { @MainActor [weak self] in
                    self?.handleHashProgress(progress, generation: generation)
                    self?.pendingMainActorCallbacks.withLock { _ = $0.removeValue(forKey: callbackID) }
                }
            }
        }
        let task = Task { [weak self] in
            let outcome = await activeHasher.hashFile(
                atCanonicalPath: canonicalPath,
                onStarted: onStartedHandler,
                onChunkRead: nil,
                onProgress: onProgressHandler
            )
            self?.handleHashCompleted(outcome, generation: generation)
            self?.trackedHashTasks.removeValue(forKey: generation)
        }
        hashTask = task
        trackedHashTasks[generation] = task
    }

    private func invalidateWithResolutionError(_ error: FileTargetError) {
        target = nil
        hashGeneration &+= 1
        hashTask?.cancel()
        hashTask = nil
        hashState = .failed(error)
        onStateChange?()
    }

    public func recalculate() {
        guard !isClosed else {
            return
        }

        if target != nil {
            startHashing()
            return
        }

        // Re-attempt resolution if the initial target failed (e.g., file appeared later).
        switch resolver(rawPath) {
        case .success(let resolved):
            target = resolved
            startHashing()
        case .failure(let error):
            invalidateWithResolutionError(error)
        }
    }

    @discardableResult
    public func reinvoke(
        extraCount: Int,
        resolution: Result<ResolvedFileTarget, FileTargetError>? = nil
    ) -> ReinvocationAction {
        guard !isClosed else {
            return .focusOnly
        }

        self.extraCount = max(0, extraCount)

        if let resolution {
            switch resolution {
            case .failure(let error):
                invalidateWithResolutionError(error)
                return .focusAndRecompute

            case .success(let resolved):
                if target?.canonicalPath != resolved.canonicalPath {
                    target = resolved
                    startHashing()
                    return .focusAndRecompute
                }

                let currentSnapshot = snapshotProvider(resolved.canonicalPath)
                let action = WindowLifecycleRouter.reinvocationAction(
                    priorState: hashState,
                    currentSnapshot: currentSnapshot
                )
                switch action {
                case .focusOnly:
                    onStateChange?()
                    return .focusOnly
                case .focusAndRecompute:
                    startHashing()
                    return .focusAndRecompute
                }
            }
        }

        guard let existingTarget = target else {
            recalculate()
            return .focusAndRecompute
        }

        let currentSnapshot = snapshotProvider(existingTarget.canonicalPath)
        let action = WindowLifecycleRouter.reinvocationAction(
            priorState: hashState,
            currentSnapshot: currentSnapshot
        )

        switch action {
        case .focusOnly:
            onStateChange?()
            return .focusOnly
        case .focusAndRecompute:
            if currentSnapshot == nil {
                switch resolver(rawPath) {
                case .success(let resolved):
                    target = resolved
                    startHashing()
                case .failure(let error):
                    invalidateWithResolutionError(error)
                }
            } else {
                recalculate()
            }
            return .focusAndRecompute
        }
    }

    private func handleHashStarted(_ snapshot: FileIdentitySnapshot, generation: UInt64) {
        guard !isClosed, generation == hashGeneration else {
            return
        }
        guard case .calculating(_, let existingProgress) = hashState else {
            return
        }
        hashState = .calculating(snapshot: snapshot, progress: existingProgress)
        onStateChange?()
    }

    private func handleHashProgress(_ progress: HashProgress, generation: UInt64) {
        guard !isClosed, generation == hashGeneration else {
            return
        }
        guard case .calculating(let existingSnapshot, _) = hashState else {
            return
        }
        hashState = .calculating(snapshot: existingSnapshot, progress: progress)
        onStateChange?()
    }

    private func handleHashCompleted(_ outcome: HashOutcome, generation: UInt64) {
        guard !isClosed, generation == hashGeneration else {
            return
        }
        hashTask = nil

        switch outcome {
        case .completed(let digest, let snapshot):
            hashState = .ready(digest: digest, snapshot: snapshot)
        case .fileChangedDuringHashing:
            hashState = .changedDuringHashing
        case .cancelled:
            return
        case .failed(let error):
            hashState = .failed(error)
        }
        onStateChange?()
    }

    // MARK: - Expected checksum input

    public func updateExpectedInput(_ newValue: String) {
        guard !isClosed else {
            return
        }
        if newValue != expectedInput {
            expectedInput = newValue
            expectedSourceNote = nil
            onStateChange?()
        }
    }

    // MARK: - Homebrew lookup lifecycle

    public func updateLookupQuery(_ newValue: String) {
        guard !isClosed else {
            return
        }
        guard newValue != lookupQuery else {
            return
        }

        lookupQuery = newValue
        lookupGeneration &+= 1
        lookupTask?.cancel()
        lookupTask = nil
        lookupPhase = .idle
        lookupStatusText = nil
        onStateChange?()
    }

    public func submitLookup() {
        guard !isClosed else {
            return
        }

        let trimmed = lookupQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            lookupGeneration &+= 1
            lookupTask?.cancel()
            lookupTask = nil
            lookupPhase = .emptyQueryValidation
            lookupStatusText = "Enter an app name or cask."
            onStateChange?()
            return
        }

        let normalizedQuery = trimmed.lowercased()

        // Suppress duplicate concurrent submission BEFORE incrementing lookupGeneration
        // or cancelling the existing in-flight task so the original request completes cleanly.
        if case .searching(let activeNormalizedQuery) = lookupPhase,
           activeNormalizedQuery == normalizedQuery {
            return
        }

        lookupGeneration &+= 1
        let generation = lookupGeneration

        lookupTask?.cancel()
        lookupTask = nil

        lookupPhase = .searching(normalizedQuery: normalizedQuery)
        lookupStatusText = "Searching Homebrew…"
        onStateChange?()

        let client = homebrewClient
        let task = Task { [weak self] in
            let result = await client.search(query: trimmed)
            self?.handleLookupCompleted(result, generation: generation)
            self?.trackedLookupTasks.removeValue(forKey: generation)
        }
        lookupTask = task
        trackedLookupTasks[generation] = task
    }

    public func selectCask(_ cask: HomebrewCask) {
        guard !isClosed else {
            return
        }
        evaluateAndApplyCask(cask)
        onStateChange?()
    }

    public func adoptConfirmedChecksum(_ result: HomebrewConfirmedResult) {
        guard !isClosed else {
            return
        }
        expectedInput = result.sha256
        expectedSourceNote = result.sourceNote
        onStateChange?()
    }

    private func handleLookupCompleted(
        _ result: Result<HomebrewSearchResult, HomebrewLookupError>,
        generation: UInt64
    ) {
        guard !isClosed, generation == lookupGeneration else {
            return
        }
        lookupTask = nil

        switch result {
        case .success(.noResult):
            lookupPhase = .noResult
            lookupStatusText = "No Homebrew result."

        case .success(.singleCask(let cask)):
            evaluateAndApplyCask(cask)

        case .success(.multipleMatches(let casks)):
            lookupPhase = .multipleMatches(casks)
            lookupStatusText = "Found \(casks.count) matching Homebrew casks."

        case .failure(.cancelled):
            return

        case .failure(.emptyQuery):
            lookupPhase = .emptyQueryValidation
            lookupStatusText = "Enter an app name or cask."

        case .failure(let error):
            lookupPhase = .error(error)
            lookupStatusText = error.localizedMessage
        }

        onStateChange?()
    }

    private func evaluateAndApplyCask(_ cask: HomebrewCask) {
        switch HomebrewArtifactMatcher.match(cask: cask, localFilename: displayName) {
        case .confirmed(let confirmed):
            lookupPhase = .confirmed(confirmed)
            lookupStatusText = "Confirmed Homebrew checksum for \(confirmed.artifactFilename)."
        case .unconfirmed(let caskDisplayName, let token, let reason):
            lookupPhase = .unconfirmed(caskDisplayName: caskDisplayName, token: token, reason: reason)
            lookupStatusText = "Can't confirm this artifact."
        }
    }

    // MARK: - Window close cancellation & test synchronization helpers

    public func cancelAllTasks() {
        isClosed = true
        hashGeneration &+= 1
        lookupGeneration &+= 1
        hashTask?.cancel()
        hashTask = nil
        lookupTask?.cancel()
        lookupTask = nil
        onStateChange?()
    }

    public func waitForActiveHash() async {
        await hashTask?.value
        await waitForPendingCallbacks()
    }

    public func waitForActiveLookup() async {
        await lookupTask?.value
    }

    public func waitForHashGeneration(_ generation: UInt64) async {
        if let task = trackedHashTasks[generation] {
            await task.value
        }
        await waitForPendingCallbacks()
    }

    public func waitForLookupGeneration(_ generation: UInt64) async {
        if let task = trackedLookupTasks[generation] {
            await task.value
        }
    }

    public func waitForPendingCallbacks() async {
        while true {
            let tasks = pendingMainActorCallbacks.withLock { Array($0.values) }
            if tasks.isEmpty {
                break
            }
            for task in tasks {
                await task.value
            }
        }
    }
}
