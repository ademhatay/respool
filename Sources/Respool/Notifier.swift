import AppKit
import UserNotifications

/// Posts a system notification when a session needs you, and reports which one was clicked.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private let onOpen: (String) -> Void
    /// Answers a permission question, or with nil shows it in the panel.
    private let onPermission: (UUID, PermissionAnswer?) -> Void

    init(onOpen: @escaping (String) -> Void, onPermission: @escaping (UUID, PermissionAnswer?) -> Void) {
        self.onOpen = onOpen
        self.onPermission = onPermission
        super.init()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        // An Open button on the banner, which opens the chat where it belongs.
        let open = UNNotificationAction(identifier: Self.openAction, title: L10n.open, options: [.foreground])
        // Allowing asks for the Mac to be unlocked.
        let allow = UNNotificationAction(identifier: PermissionAnswer.allow.rawValue, title: L10n.allow, options: [.authenticationRequired])
        let deny = UNNotificationAction(identifier: PermissionAnswer.deny.rawValue, title: L10n.deny, options: [.destructive])
        let review = UNNotificationAction(identifier: Self.reviewAction, title: L10n.review, options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.sessionCategory, actions: [open], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.permissionCategory, actions: [allow, deny], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.longPermissionCategory, actions: [review, deny], intentIdentifiers: []),
        ])
    }

    private static let permissionCategory = "permission"
    private static let longPermissionCategory = "permission-long"
    private static let reviewAction = "review"

    /// Asks a permission question. A long one offers to show it whole instead of Allow.
    func post(_ request: PermissionRequest, title: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = L10n.wantsToUse(request.tool)
        content.body = request.fitsNotification ? request.detail : String(request.detail.prefix(100)) + "…"
        content.sound = .default
        content.userInfo = ["permissionID": request.id.uuidString]
        content.categoryIdentifier = request.fitsNotification ? Self.permissionCategory : Self.longPermissionCategory
        center.add(UNNotificationRequest(identifier: request.id.uuidString, content: content, trigger: nil))
    }

    func clear(permission id: UUID) {
        center.removeDeliveredNotifications(withIdentifiers: [id.uuidString])
    }

    private static let sessionCategory = "session"
    private static let openAction = "open"

    func post(sessionID: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["sessionID": sessionID]
        content.categoryIdentifier = Self.sessionCategory
        // One notification per session: a newer state replaces the older one.
        let request = UNNotificationRequest(identifier: sessionID, content: content, trigger: nil)
        center.add(request)
    }

    func clear(sessionID: String) {
        center.removeDeliveredNotifications(withIdentifiers: [sessionID])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        if let id = (response.notification.request.content.userInfo["permissionID"] as? String).flatMap(UUID.init) {
            guard response.actionIdentifier != UNNotificationDismissActionIdentifier else { return }
            await MainActor.run { onPermission(id, PermissionAnswer(rawValue: response.actionIdentifier)) }
            return
        }
        // A click on the banner and its Open button both open the chat; dismissing it does not.
        guard response.actionIdentifier != UNNotificationDismissActionIdentifier,
              let sessionID = response.notification.request.content.userInfo["sessionID"] as? String else { return }
        await MainActor.run { onOpen(sessionID) }
    }
}
