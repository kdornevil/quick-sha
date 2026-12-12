import AppKit
import QuickSHACore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let defaultWindowSize = NSSize(width: 500, height: 440)
    private static let minimumWindowSize = NSSize(width: 420, height: 360)

    private struct VerificationWindowEntry {
        let window: NSWindow
        let model: VerificationWindowModel
    }

    private let launchArguments: LaunchArguments
    private let homebrewClient: HomebrewAPIClient
    private var startupCoordinator = AppStartupCoordinator()

    private var placeholderWindow: NSWindow?
    private var verificationWindows: [ObjectIdentifier: VerificationWindowEntry] = [:]
    private let windowRegistry = VerificationWindowRegistry<ObjectIdentifier>()
    private var isReplacingPlaceholderWindow = false
    private var lastWindowCascadePoint: NSPoint = .zero

    override init() {
        #if DEBUG
        let allowDebugOverrides = true
        #else
        let allowDebugOverrides = false
        #endif

        let parsed = LaunchArgumentsParser.parse(
            ProcessInfo.processInfo.arguments,
            allowDebugOverrides: allowDebugOverrides
        )
        self.launchArguments = parsed

        if let debugBaseURL = parsed.homebrewBaseURL,
           let config = try? HomebrewConfiguration.validated(
               baseURL: debugBaseURL,
               allowInsecureLocalhost: true
           ) {
            self.homebrewClient = HomebrewAPIClient(configuration: config)
        } else {
            self.homebrewClient = HomebrewAPIClient(configuration: .production)
        }

        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        applyDebugAppearanceOverrideIfNeeded()
        NSApp.mainMenu = buildMainMenu()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let actions = startupCoordinator.receiveIncomingURLs(urls)
        execute(actions)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let actions = startupCoordinator.finishLaunching(cliFilePaths: launchArguments.filePaths)
        execute(actions)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !isReplacingPlaceholderWindow
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag && currentOpenWindowCount == 0 {
            openPlaceholderWindow(EmptyStateView())
            syncCoordinatorWindowCount()
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow else {
            return
        }
        let identifier = ObjectIdentifier(closingWindow)

        windowRegistry.remove(windowID: identifier)
        if let entry = verificationWindows.removeValue(forKey: identifier) {
            entry.model.cancelAllTasks()
        }

        if let placeholder = placeholderWindow, ObjectIdentifier(placeholder) == identifier {
            placeholderWindow = nil
        }

        syncCoordinatorWindowCount()
    }

    // MARK: - Action execution

    private func execute(_ actions: [StartupWindowAction]) {
        guard !actions.isEmpty else {
            return
        }

        var pendingPlaceholderToDismiss: NSWindow?

        for action in actions {
            switch action {
            case .dismissPlaceholderWindow:
                pendingPlaceholderToDismiss = placeholderWindow

            case .openFile(let request):
                openOrFocusVerificationWindow(for: request)

            case .showEmptyState:
                openPlaceholderWindow(EmptyStateView())

            case .showColdLaunchInvalidRequest:
                openPlaceholderWindow(InvalidRequestView())

            case .ignoreMalformedRequest:
                break
            }
        }

        if let placeholder = pendingPlaceholderToDismiss {
            isReplacingPlaceholderWindow = true
            placeholder.close()
            if let current = placeholderWindow, ObjectIdentifier(current) == ObjectIdentifier(placeholder) {
                placeholderWindow = nil
            }
            isReplacingPlaceholderWindow = false
        }

        syncCoordinatorWindowCount()
    }

    private func openOrFocusVerificationWindow(for request: QuickSHARequest) {
        let routeResult = windowRegistry.route(
            request: request,
            makeSession: { resolution, request in
                switch resolution {
                case .success(let resolved):
                    return VerificationSessionCoordinator(
                        target: resolved,
                        extraCount: request.extraCount,
                        homebrewClient: homebrewClient
                    )
                case .failure(let error):
                    return VerificationSessionCoordinator(
                        rawPath: request.rawPath,
                        resolutionError: error,
                        extraCount: request.extraCount,
                        homebrewClient: homebrewClient
                    )
                }
            },
            registerNewWindow: { session in
                let model = VerificationWindowModel(coordinator: session)
                let window = makeWindow(rootView: VerificationWindowView(model: model))
                model.window = window

                let identifier = ObjectIdentifier(window)
                verificationWindows[identifier] = VerificationWindowEntry(window: window, model: model)
                return identifier
            }
        )

        switch routeResult {
        case .focusedExisting(let windowID, _, _):
            if let existing = verificationWindows[windowID] {
                existing.window.makeKeyAndOrderFront(nil)
                NSApp.activate()
            }

        case .createdNew(let windowID, _, let shouldStartHashing):
            if let created = verificationWindows[windowID] {
                presentWindow(created.window)
                if shouldStartHashing {
                    created.model.startHashing()
                }
            }
        }
    }

    private func openPlaceholderWindow<Content: View>(_ content: Content) {
        if let existing = placeholderWindow {
            isReplacingPlaceholderWindow = true
            existing.close()
            placeholderWindow = nil
            isReplacingPlaceholderWindow = false
        }
        let window = makeWindow(rootView: content)
        placeholderWindow = window
        presentWindow(window)
    }

    // MARK: - Window construction

    private var initialContentSize: NSSize {
        launchArguments.minimumWindow ? Self.minimumWindowSize : Self.defaultWindowSize
    }

    private func makeWindow<Content: View>(rootView: Content) -> NSWindow {
        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = []

        let size = initialContentSize
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Quick SHA"
        window.contentViewController = hostingController
        window.setContentSize(size)
        window.contentMinSize = Self.minimumWindowSize
        window.isReleasedWhenClosed = false
        window.delegate = self
        return window
    }

    private func presentWindow(_ window: NSWindow) {
        if lastWindowCascadePoint == .zero || currentOpenWindowCount <= 1 {
            window.center()
            lastWindowCascadePoint = window.cascadeTopLeft(from: .zero)
        } else {
            lastWindowCascadePoint = window.cascadeTopLeft(from: lastWindowCascadePoint)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private var currentOpenWindowCount: Int {
        verificationWindows.count + (placeholderWindow == nil ? 0 : 1)
    }

    private func syncCoordinatorWindowCount() {
        let openCount = currentOpenWindowCount
        let onlyPlaceholder = verificationWindows.isEmpty && placeholderWindow != nil
        startupCoordinator.windowCountChanged(
            openWindowCount: openCount,
            hasOnlyPlaceholderWindow: onlyPlaceholder
        )
    }

    private func applyDebugAppearanceOverrideIfNeeded() {
        guard let appearance = launchArguments.appearance else {
            return
        }
        switch appearance {
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    // MARK: - Programmatic main menu

    private func buildMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        // Application menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Quick SHA")
        appMenu.addItem(
            withTitle: "Quit Quick SHA",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(
            withTitle: "Close Window",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit menu
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        return mainMenu
    }
}
