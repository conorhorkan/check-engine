import SwiftUI
import UserNotifications

/// Five kinds, each with its own switch. Reports and new bests come from the backend (push);
/// the reminder, weekly summary and goal progress are scheduled on the phone.
enum Notifications {
    @AppStorage("notifyReport") static var report = true
    @AppStorage("notifyBest") static var best = true
    @AppStorage("notifyGoal") static var goal = true
    @AppStorage("notifyReminder") static var reminder = true
    @AppStorage("notifyWeekly") static var weekly = true
    @AppStorage("apnsToken") static var apnsToken = ""

    static func requestPermission() async -> Bool {
        let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        if ok { await MainActor.run { UIApplication.shared.registerForRemoteNotifications() } }
        return ok
    }

    /// Register / update this phone with the backend, and refresh local schedules.
    @MainActor static func syncWithBackend() {
        let store = AppStore.shared
        guard !store.username.isEmpty else { return }
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            if settings.authorizationStatus == .authorized { UIApplication.shared.registerForRemoteNotifications() }
            let speeds = Array(Set((store.puzzleSpeeds + "," + store.goalSpeed).split(separator: ",").map(String.init)))
            await Backend.sync(username: store.username, apnsToken: apnsToken.isEmpty ? nil : apnsToken,
                               prefs: ["report": report, "best": best, "reportSpeeds": speeds, "bestSpeed": store.goalSpeed])
        }
        rescheduleReminder()
        scheduleWeekly()
    }

    @MainActor static func rescheduleReminder() {
        let c = UNUserNotificationCenter.current()
        let ids = (0..<7).map { "reminder-\($0)" }
        c.removePendingNotificationRequests(withIdentifiers: ids)
        guard reminder else { return }
        let cal = Calendar.current
        let trained = AppStore.shared.trainedToday
        for d in 0..<7 {
            if d == 0 && trained { continue }
            guard let day = cal.date(byAdding: .day, value: d, to: Date()),
                  let at = cal.date(bySettingHour: 19, minute: 30, second: 0, of: day), at > Date() else { continue }
            let content = UNMutableNotificationContent()
            content.title = "15 minutes of training?"
            let due = AppStore.shared.duePuzzles.count
            content.body = due > 0 ? "\(due) puzzle\(due == 1 ? "" : "s") from your own games are due. Keep the streak going." : "Your daily session is ready."
            content.userInfo = ["route": "/session"]
            content.threadIdentifier = "reminder"
            let trigger = UNCalendarNotificationTrigger(dateMatching: cal.dateComponents([.year, .month, .day, .hour, .minute], from: at), repeats: false)
            c.add(UNNotificationRequest(identifier: "reminder-\(d)", content: content, trigger: trigger))
        }
    }

    @MainActor static func scheduleWeekly() {
        let c = UNUserNotificationCenter.current()
        c.removePendingNotificationRequests(withIdentifiers: ["weekly"])
        guard weekly else { return }
        let store = AppStore.shared
        let speed = store.goalSpeed
        let week = store.games.filter { $0.time_class == speed && $0.ended > Date().addingTimeInterval(-7 * 86400) }
        let me = week.map { $0.side(of: store.username).me }
        let w = me.filter { $0.result == "win" }.count, d = me.filter { Analyzer.draws.contains($0.result) }.count, l = me.count - w - d
        let content = UNMutableNotificationContent()
        content.title = "Your week: \(w)–\(l)–\(d) in \(speed)"
        if let first = week.first?.side(of: store.username).me.rating, let last = me.last?.rating {
            let diff = last - first
            content.body = "Rating \(last) (\(diff >= 0 ? "+" : "")\(diff)). Tap for your goals."
        } else { content.body = "No \(speed) games this week. Your puzzles are waiting." }
        content.userInfo = ["route": "/stats"]
        var when = DateComponents(); when.weekday = 1; when.hour = 18
        c.add(UNNotificationRequest(identifier: "weekly", content: content, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
    }

    /// Goal progress: a just-reviewed recent game that met the blunder goal.
    @MainActor static func goalCheck(_ r: GameReport) {
        guard goal, r.ended > Date().addingTimeInterval(-86400), let g = Goals.current(AppStore.shared), r.timeClass == g.speed,
              Double(r.blunders) <= g.blunders.goal, r.blunders == 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "Zero blunders"
        content.body = "Your game vs \(r.oppRating) had no blunders: \(Int(r.accuracy.rounded()))% accuracy."
        content.userInfo = ["route": "/report?game=\(r.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")"]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "goal-\(r.id)", content: content, trigger: nil))
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ app: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ app: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in
            if Notifications.apnsToken != hex { Notifications.apnsToken = hex; Notifications.syncWithBackend() }
        }
    }

    func application(_ app: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        if let route = r.notification.request.content.userInfo["route"] as? String {
            await MainActor.run {
                Router.shared.open(route)
                Task { await AppStore.shared.refresh() }
            }
        }
    }
}
