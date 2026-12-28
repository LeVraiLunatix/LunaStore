import Foundation
import UserNotifications
import BackgroundTasks

enum Reminders {
    static func authorize() async throws {
        let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        try check(granted, String(localized: "Allow notifications in iOS Settings."))
    }

    static func notify(_ title: String, _ body: String) async {
        guard UserDefaults.standard.bool(forKey: "alerts") else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        try? await UNUserNotificationCenter.current()
            .add(UNNotificationRequest(identifier: "news." + title, content: content, trigger: nil))
    }

    static func set(id: String, name: String, expiry: Date) async throws {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        guard UserDefaults.standard.bool(forKey: "alerts"), expiry > .now else { return }
        let content = UNMutableNotificationContent()
        content.title = name
        content.body = String(localized: "Signature expires") + " · " + expiry.formatted()
        content.sound = .default
        let interval = max(1, expiry.timeIntervalSinceNow - 86400)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}

enum Scheduler {
    static let id = (Bundle.main.bundleIdentifier ?? "LunaStore") + ".refresh"
    static func update(_ dates: [Date], retry: Bool) throws {
        let scheduler = BGTaskScheduler.shared
        scheduler.cancel(taskRequestWithIdentifier: id)
        let renewing = UserDefaults.standard.bool(forKey: "autoRefresh")
        // With automatic updates, iOS is also asked to wake LunaStore when nothing expires.
        guard UserDefaults.standard.bool(forKey: "autoUpdate") || (renewing && (!dates.isEmpty || retry)) else { return }
        let request = BGAppRefreshTaskRequest(identifier: id)
        request.earliestBeginDate = RefreshPolicy.next(dates, retry: retry)
        try scheduler.submit(request)
    }
}
