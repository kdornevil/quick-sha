import AppKit
import Foundation
import Observation
import QuickSHACore

@MainActor
@Observable
final class VerificationWindowModel {
    private let coordinator: VerificationSessionCoordinator

    @ObservationIgnored
    weak var window: NSWindow?

    private(set) var displayName: String
    private(set) var iconPath: String
    private(set) var skippedItemsNote: String?
    private(set) var hashState: FileHashState
    private(set) var expectedInput: String
    private(set) var expectedSourceNote: String?
    private(set) var verdict: ComparisonVerdict?
    private(set) var isLookupExpanded: Bool
    private(set) var lookupQuery: String
    private(set) var lookupStatusText: String?
    private(set) var lookupPhase: HomebrewLookupPhase
    private(set) var expectedFocusTrigger: UInt64 = 0

    @ObservationIgnored
    private var didAnnounceInitialError = false

    var canonicalPath: String? {
        coordinator.canonicalPath
    }

    var rawPath: String {
        coordinator.rawPath
    }

    init(coordinator: VerificationSessionCoordinator) {
        self.coordinator = coordinator
        self.displayName = coordinator.displayName
        self.iconPath = coordinator.canonicalPath ?? coordinator.rawPath
        self.skippedItemsNote = coordinator.skippedItemsNote
        self.hashState = coordinator.hashState
        self.expectedInput = coordinator.expectedInput
        self.expectedSourceNote = coordinator.expectedSourceNote
        self.verdict = coordinator.verdict
        self.isLookupExpanded = coordinator.isLookupExpanded
        self.lookupQuery = coordinator.lookupQuery
        self.lookupStatusText = coordinator.lookupStatusText
        self.lookupPhase = coordinator.lookupPhase

        self.coordinator.onStateChange = { [weak self] in
            self?.syncFromCoordinator(announce: true)
        }
    }

    func announceInitialErrorIfNeeded() {
        guard !didAnnounceInitialError else {
            return
        }
        didAnnounceInitialError = true
        if case .failed(let error) = hashState {
            AccessibilityAnnouncer.announce(error.localizedMessage, priority: .high, window: window)
        }
    }

    func startHashing() {
        coordinator.startHashing()
    }

    func recalculate() {
        coordinator.recalculate()
    }

    @discardableResult
    func reinvoke(
        extraCount: Int,
        resolution: Result<ResolvedFileTarget, FileTargetError>? = nil
    ) -> ReinvocationAction {
        coordinator.reinvoke(extraCount: extraCount, resolution: resolution)
    }

    func updateExpectedInput(_ newValue: String) {
        coordinator.updateExpectedInput(newValue)
    }

    func setLookupExpanded(_ expanded: Bool) {
        coordinator.isLookupExpanded = expanded
    }

    func updateLookupQuery(_ newValue: String) {
        coordinator.updateLookupQuery(newValue)
    }

    func submitLookup() {
        coordinator.submitLookup()
    }

    func selectCask(_ cask: HomebrewCask) {
        coordinator.selectCask(cask)
    }

    func adoptConfirmedChecksum(_ result: HomebrewConfirmedResult) {
        coordinator.adoptConfirmedChecksum(result)
        expectedFocusTrigger &+= 1
    }

    func cancelAllTasks() {
        coordinator.cancelAllTasks()
    }

    private func syncFromCoordinator(announce: Bool) {
        let previousHashState = hashState
        let previousVerdict = verdict
        let previousLookupStatus = lookupStatusText

        displayName = coordinator.displayName
        iconPath = coordinator.canonicalPath ?? coordinator.rawPath
        skippedItemsNote = coordinator.skippedItemsNote
        hashState = coordinator.hashState
        expectedInput = coordinator.expectedInput
        expectedSourceNote = coordinator.expectedSourceNote
        verdict = coordinator.verdict
        isLookupExpanded = coordinator.isLookupExpanded
        lookupQuery = coordinator.lookupQuery
        lookupStatusText = coordinator.lookupStatusText
        lookupPhase = coordinator.lookupPhase

        guard announce, !coordinator.isClosed else {
            return
        }

        var announcements: [String] = []
        var verdictCovered = false

        if hashState != previousHashState {
            switch hashState {
            case .ready:
                if case .ready = previousHashState {
                    // Unchanged readiness state
                } else if let currentVerdict = verdict, currentVerdict != previousVerdict {
                    announcements.append("Calculated SHA-256 ready. \(currentVerdict.label). \(currentVerdict.detail)")
                    verdictCovered = true
                } else {
                    announcements.append("Calculated SHA-256 ready.")
                }

            case .changedDuringHashing:
                if previousHashState != .changedDuringHashing {
                    announcements.append("File changed while calculating SHA-256.")
                }

            case .failed(let error):
                if previousHashState != .failed(error) {
                    announcements.append(error.localizedMessage)
                }

            case .calculating:
                break
            }
        }

        if !verdictCovered, verdict != previousVerdict, let currentVerdict = verdict {
            announcements.append("\(currentVerdict.label). \(currentVerdict.detail)")
        }

        if lookupStatusText != previousLookupStatus,
           let status = lookupStatusText,
           !status.isEmpty {
            announcements.append(status)
        }

        if !announcements.isEmpty {
            AccessibilityAnnouncer.announce(
                announcements.joined(separator: " "),
                priority: .high,
                window: window
            )
        }
    }
}
