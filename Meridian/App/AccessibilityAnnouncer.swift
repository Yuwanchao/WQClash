import AppKit
import SwiftUI

/// Centralized macOS VoiceOver status announcer.
/// Returns immediately with zero overhead when VoiceOver is not active.
@MainActor
final class AccessibilityAnnouncer {
    enum Priority: Equatable, Sendable {
        case status
        case alert

        var appKitPriority: NSAccessibilityPriorityLevel {
            switch self {
            case .status: .medium
            case .alert: .high
            }
        }
    }

    static let shared = AccessibilityAnnouncer()
    static let statusCoalesceWindow: Duration = .milliseconds(350)
    static let duplicateWindow: Duration = .seconds(1)

    private var pendingStatusTask: Task<Void, Never>?
    private var pendingStatusText: String?
    private var lastPosted: (text: String, priority: Priority, at: ContinuousClock.Instant)?

    private init() {}

    static func announce(_ text: String, priority: Priority = .status) {
        shared.announce(text, priority: priority)
    }

    func announce(_ text: String, priority: Priority = .status) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let now = ContinuousClock.now
        if isDuplicate(trimmed, at: now) {
            return
        }

        switch priority {
        case .alert:
            pendingStatusTask?.cancel()
            pendingStatusTask = nil
            pendingStatusText = nil
            post(trimmed, priority: .alert, at: now)
        case .status:
            pendingStatusTask?.cancel()
            pendingStatusText = trimmed
            pendingStatusTask = Task { [weak self] in
                try? await Task.sleep(for: Self.statusCoalesceWindow)
                guard !Task.isCancelled, let self else { return }
                self.flushPendingStatus()
            }
        }
    }

    private func flushPendingStatus() {
        pendingStatusTask = nil
        guard let text = pendingStatusText else { return }
        pendingStatusText = nil

        let now = ContinuousClock.now
        guard !isDuplicate(text, at: now) else { return }
        post(text, priority: .status, at: now)
    }

    private func isDuplicate(_ text: String, at now: ContinuousClock.Instant) -> Bool {
        guard let lastPosted, lastPosted.text == text else { return false }
        return now - lastPosted.at < Self.duplicateWindow
    }

    private func post(_ text: String, priority: Priority, at now: ContinuousClock.Instant) {
        lastPosted = (text: text, priority: priority, at: now)
        let target: Any = NSApplication.shared.keyWindow
            ?? NSApplication.shared.mainWindow
            ?? NSApplication.shared
        let userInfo: [NSAccessibility.NotificationUserInfoKey: Any] = [
            .announcement: text,
            .priority: priority.appKitPriority.rawValue
        ]
        NSAccessibility.post(
            element: target,
            notification: .announcementRequested,
            userInfo: userInfo
        )
    }
}

@MainActor
struct StatusAnnouncementModifier: ViewModifier {
    let text: String?
    let priority: AccessibilityAnnouncer.Priority

    func body(content: Content) -> some View {
        content.onChange(of: text, initial: true) { _, newValue in
            guard let newValue else { return }
            AccessibilityAnnouncer.announce(newValue, priority: priority)
        }
    }
}

extension View {
    @MainActor
    func announceStatus(
        _ text: String?,
        priority: AccessibilityAnnouncer.Priority = .status
    ) -> some View {
        modifier(StatusAnnouncementModifier(text: text, priority: priority))
    }
}
