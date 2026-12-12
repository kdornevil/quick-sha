import AppKit

@MainActor
enum AccessibilityAnnouncer {
    static func announce(
        _ message: String,
        priority: NSAccessibilityPriorityLevel = .high,
        window: NSWindow? = nil
    ) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        guard let application = NSApp else {
            return
        }

        let target: Any = window ?? application.keyWindow ?? application.mainWindow ?? application
        NSAccessibility.post(
            element: target,
            notification: .announcementRequested,
            userInfo: [
                .announcement: trimmed,
                .priority: priority.rawValue
            ]
        )
    }
}
