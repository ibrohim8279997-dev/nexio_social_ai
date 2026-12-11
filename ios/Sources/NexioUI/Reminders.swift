import Foundation
import UserNotifications
import BackgroundTasks
import NexioDomain

/// Which local reminders should exist. iOS keeps at most 64 pending notifications per app, so the nearest ones win.
/// A reminder is not a post scheduled on Instagram: it only tells the owner, on this phone, that a post is due.
struct ReminderPlan: Equatable {
    struct Entry: Equatable { let id: String; let title: String; let date: Date }
    static let limit = 60
    static let prefix = "post-"

    static func desired(_ items: [ContentItem], now: Date) -> [Entry] {
        items.compactMap { item -> Entry? in
            guard item.status == .scheduled, let at = item.scheduledAt else { return nil }
            let date = Date(timeIntervalSince1970: Double(at) / 1000)
            return date > now ? Entry(id: prefix + String(item.id), title: item.title, date: date) : nil
        }
        .sorted { $0.date < $1.date }
        .prefix(limit).map { $0 }
    }
}

extension AppContainer {
    /// Keeps the local reminders in step with the calendar, for as long as the app runs.
    func startReminders() {
        reminderTask?.cancel()
        reminderTask = Task { [weak self] in
            guard let feed = self?.content.observeAll() else { return }
            for await items in feed { await self?.syncReminders(items) }
        }
    }

    /// Re-reads the calendar and syncs; used when the notification switch in Settings changes.
    func refreshReminders() async {
        var items: [ContentItem] = []
        for await all in content.observeAll() { items = all; break }
        await syncReminders(items)
    }

    private func notificationsAllowed() async -> Bool {
        guard ((try? await settings.get(SettingKeys.notifications)) ?? "0") == "1" else { return false }
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }

    func syncReminders(_ items: [ContentItem]) async {
        let center = UNUserNotificationCenter.current()
        let wanted = await notificationsAllowed() ? ReminderPlan.desired(items, now: Date()) : []
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(ReminderPlan.prefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending.filter { id in !wanted.contains { $0.id == id } })
        for entry in wanted {
            let content = UNMutableNotificationContent()
            content.title = t("Post reminder", "Напоминание о посте", "Post eslatmasi")
            content.body = t("“\(entry.title)” is due. Open the app to publish it.", "«\(entry.title)» пора публиковать. Откройте приложение.", "«\(entry.title)» vaqti keldi. E'lon qilish uchun ilovani oching.")
            content.sound = .default
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: entry.date)
            // Replaces a reminder with the same id, so moving a post moves its reminder.
            try? await center.add(UNNotificationRequest(identifier: entry.id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
        }
    }

    /// Runs when iOS grants background time: tells the owner if posts are due. It does not publish by itself.
    func checkDuePosts() async {
        guard await notificationsAllowed(), let due = try? await content.dueForPublishing(now: NexioClock.system.now()), !due.isEmpty else { return }
        let content = UNMutableNotificationContent()
        content.title = t("Posts are due", "Пора публиковать", "E'lon vaqti keldi")
        content.body = t("\(due.count) post(s) are waiting. Open the app to publish.", "Постов к публикации: \(due.count). Откройте приложение.", "E'lon kutayotgan postlar: \(due.count). Ilovani oching.")
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "due-batch", content: content, trigger: nil))
    }
}

/// Background refresh. iOS decides when (if ever) this runs: it is never an exact-time job, so a post is not published at
/// its minute unless the app is open. The local reminder is what fires on time.
public enum BackgroundWork {
    public static let refreshIdentifier = "com.nexiolab.socialai.refresh"

    /// Must run before the app finishes launching.
    public static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshIdentifier, using: nil) { task in
            nonisolated(unsafe) let task = task
            let work = Task { @MainActor in
                await AppContainer.current?.checkDuePosts()
                // iOS gives only a short moment here: a video in progress keeps its provider job, so the next run carries on from it.
                await AppContainer.current?.autopilot.runDue()
                schedule()
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    /// Asks iOS for a refresh no earlier than 15 minutes from now.
    public static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}
