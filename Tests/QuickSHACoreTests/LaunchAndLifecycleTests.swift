import Foundation
import QuickSHACore
import Testing

@Suite("LaunchArguments and WindowLifecycleRouter")
struct LaunchAndLifecycleTests {
    private let validURL = URL(string: "quicksha://verify?path=%2FUsers%2Fked%2FDownloads%2FqBittorrent-5.2.3.dmg&extraCount=2")!
    private let malformedURL = URL(string: "quicksha://verify?expected=abc")!

    @Test("Release build ignores debug overrides while Debug build accepts validated local fixture overrides")
    func launchArgumentParsing() {
        let args = [
            "/Applications/Quick SHA.app/Contents/MacOS/QuickSHA",
            "--file", "/tmp/first.dmg",
            "--homebrew-base-url", "http://127.0.0.1:8765/api",
            "--minimum-window",
            "--appearance", "dark",
            "--file=/tmp/second.pkg"
        ]

        let releaseParsed = LaunchArgumentsParser.parse(args, allowDebugOverrides: false)
        #expect(releaseParsed.filePaths == ["/tmp/first.dmg", "/tmp/second.pkg"])
        #expect(releaseParsed.homebrewBaseURL == nil)
        #expect(releaseParsed.minimumWindow == false)
        #expect(releaseParsed.appearance == nil)

        let debugParsed = LaunchArgumentsParser.parse(args, allowDebugOverrides: true)
        #expect(debugParsed.filePaths == ["/tmp/first.dmg", "/tmp/second.pkg"])
        #expect(debugParsed.homebrewBaseURL == URL(string: "http://127.0.0.1:8765/api")!)
        #expect(debugParsed.minimumWindow == true)
        #expect(debugParsed.appearance == .dark)

        // Even in debug mode, non-loopback HTTP is rejected
        let insecureRemote = LaunchArgumentsParser.parse(
            ["--homebrew-base-url", "http://evil.example/api"],
            allowDebugOverrides: true
        )
        #expect(insecureRemote.homebrewBaseURL == nil)
    }

    @Test("Startup sequence 1: direct cold launch opens empty state; later valid URL replaces placeholder")
    func directColdLaunchAndPlaceholderReplacement() {
        var coordinator = AppStartupCoordinator()
        let launchActions = coordinator.finishLaunching(cliFilePaths: [])
        #expect(launchActions == [.showEmptyState])
        #expect(coordinator.openWindowCount == 1)
        #expect(coordinator.hasOnlyPlaceholderWindow == true)

        let openActions = coordinator.receiveIncomingURLs([validURL])
        #expect(
            openActions == [
                .dismissPlaceholderWindow,
                .openFile(QuickSHARequest(rawPath: "/Users/ked/Downloads/qBittorrent-5.2.3.dmg", extraCount: 2))
            ]
        )
        #expect(coordinator.openWindowCount == 1)
        #expect(coordinator.hasOnlyPlaceholderWindow == false)
    }

    @Test("Startup sequence 2: valid URL arriving before finishLaunching queues without opening empty state")
    func validURLBeforeFinishLaunching() {
        var coordinator = AppStartupCoordinator()
        #expect(coordinator.receiveIncomingURLs([validURL]) == [])

        let launchActions = coordinator.finishLaunching(cliFilePaths: [])
        #expect(
            launchActions == [
                .openFile(QuickSHARequest(rawPath: "/Users/ked/Downloads/qBittorrent-5.2.3.dmg", extraCount: 2))
            ]
        )
        #expect(!launchActions.contains(.showEmptyState))
        #expect(coordinator.openWindowCount == 1)
    }

    @Test("Startup sequence 3: malformed URL before finishLaunching shows single cold-launch error window; subsequent malformed URL is ignored")
    func malformedURLBeforeFinishLaunching() {
        var coordinator = AppStartupCoordinator()
        #expect(coordinator.receiveIncomingURLs([malformedURL]) == [])

        let launchActions = coordinator.finishLaunching(cliFilePaths: [])
        #expect(launchActions == [.showColdLaunchInvalidRequest])
        #expect(coordinator.openWindowCount == 1)
        #expect(coordinator.hasOnlyPlaceholderWindow == true)

        // While invalid-request window is open, another malformed URL is silently ignored
        #expect(coordinator.receiveIncomingURLs([malformedURL]) == [.ignoreMalformedRequest])

        // A valid URL cleanly replaces the invalid-request placeholder
        let validActions = coordinator.receiveIncomingURLs([validURL])
        #expect(
            validActions == [
                .dismissPlaceholderWindow,
                .openFile(QuickSHARequest(rawPath: "/Users/ked/Downloads/qBittorrent-5.2.3.dmg", extraCount: 2))
            ]
        )
    }

    @Test("Startup sequence 4: malformed URL arriving while empty-state window is open is silently ignored")
    func malformedURLWhileEmptyStateOpen() {
        var coordinator = AppStartupCoordinator()
        #expect(coordinator.finishLaunching(cliFilePaths: []) == [.showEmptyState])
        #expect(coordinator.receiveIncomingURLs([malformedURL]) == [.ignoreMalformedRequest])
        #expect(coordinator.openWindowCount == 1)
    }

    @Test("Startup sequence 5: malformed URL arriving while verification window is open is silently ignored")
    func malformedURLWhileVerificationWindowOpen() {
        var coordinator = AppStartupCoordinator()
        let launchActions = coordinator.finishLaunching(cliFilePaths: ["/tmp/example.dmg"])
        #expect(launchActions == [.openFile(QuickSHARequest(rawPath: "/tmp/example.dmg", extraCount: 0))])

        #expect(coordinator.receiveIncomingURLs([malformedURL]) == [.ignoreMalformedRequest])
        #expect(coordinator.openWindowCount == 1)
    }

    @Test("Reinvocation router compares metadata during both ready and calculating states")
    func reinvocationRouting() {
        let snap1 = FileIdentitySnapshot(device: 1, inode: 100, fileSize: 500, modificationSeconds: 10, modificationNanoseconds: 1)
        let snap2 = FileIdentitySnapshot(device: 1, inode: 100, fileSize: 500, modificationSeconds: 10, modificationNanoseconds: 2)
        let digest = String(repeating: "a", count: 64)

        // Ready + unchanged -> focusOnly
        #expect(WindowLifecycleRouter.reinvocationAction(priorState: .ready(digest: digest, snapshot: snap1), currentSnapshot: snap1) == .focusOnly)
        // Ready + changed -> focusAndRecompute
        #expect(WindowLifecycleRouter.reinvocationAction(priorState: .ready(digest: digest, snapshot: snap1), currentSnapshot: snap2) == .focusAndRecompute)
        // Ready + vanished -> focusAndRecompute
        #expect(WindowLifecycleRouter.reinvocationAction(priorState: .ready(digest: digest, snapshot: snap1), currentSnapshot: nil) == .focusAndRecompute)

        // Calculating with captured snapshot + unchanged -> focusOnly
        #expect(WindowLifecycleRouter.reinvocationAction(priorState: .calculating(snapshot: snap1, progress: nil), currentSnapshot: snap1) == .focusOnly)
        // Calculating with captured snapshot + changed -> focusAndRecompute
        #expect(WindowLifecycleRouter.reinvocationAction(priorState: .calculating(snapshot: snap1, progress: nil), currentSnapshot: snap2) == .focusAndRecompute)

        // Failed / changedDuringHashing -> always focusAndRecompute
        #expect(WindowLifecycleRouter.reinvocationAction(priorState: .changedDuringHashing, currentSnapshot: snap1) == .focusAndRecompute)
        #expect(WindowLifecycleRouter.reinvocationAction(priorState: .failed(.ioFailure(code: 5)), currentSnapshot: snap1) == .focusAndRecompute)
    }
}
