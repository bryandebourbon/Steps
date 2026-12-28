import BackgroundTasks
import CloudKit
import SwiftUI
import UIKit
import UserNotifications

@main
struct StepsApp: App {
    @UIApplicationDelegateAdaptor(StepsAppDelegate.self) private var delegate
    @State private var store = WalkStore()
    @State private var friends = FriendStore.shared
    @State private var account = AccountStore()

    var body: some Scene {
        WindowGroup {
            TodayScreen()
                .environment(store)
                .environment(friends)
                .environment(account)
                .preferredColorScheme(.dark)
        }
    }
}

final class StepsAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        FriendMilestoneNotifications.registerCategory()
        return true
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        await FriendMilestoneNotifications.sendCongrats(for: response, using: FriendStore.shared)
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let scheduler = BGTaskScheduler.shared
        scheduler.register(forTaskWithIdentifier: Self.weatherTaskID, using: .main) { task in
            Self.scheduleWeather()
            let refresh = Task { @MainActor in
                let success = await WalkForecast.backgroundRefresh()
                task.setTaskCompleted(success: success && !Task.isCancelled)
            }
            task.expirationHandler = { refresh.cancel() }
        }
        scheduler.getPendingTaskRequests { requests in
            if !requests.contains(where: { $0.identifier == Self.weatherTaskID }) {
                Self.scheduleWeather()
            }
        }
        UNUserNotificationCenter.current().delegate = self
        application.registerForRemoteNotifications()
        Task { @MainActor in
            Telemetry.shared.launch()
            await HealthKitService.shared.enableStepDelivery {
                await StepRefresh.persistLatest()
            }
        }
        return true
    }

    private static let weatherTaskID = "com.bryandebourbon.steps.weather-refresh"

    private static func scheduleWeather() {
        let request = BGAppRefreshTaskRequest(identifier: weatherTaskID)
        request.earliestBeginDate = Date().addingTimeInterval(30 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            NSLog("Weather refresh scheduling failed: %@", error.localizedDescription)
        }
    }

    func applicationWillResignActive(_ application: UIApplication) {
        MainActor.assumeIsolated {
            StepRefresh.publishWidget?()
        }
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        MainActor.assumeIsolated {
            StepRefresh.pushWidgetOnExit?()
            Telemetry.shared.checkpoint("background")
            Telemetry.shared.wentToBackground()
        }
    }

    func applicationWillTerminate(_ application: UIApplication) {
        MainActor.assumeIsolated {
            StepRefresh.pushWidgetOnExit?()
        }
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        Task { @MainActor in
            Telemetry.shared.becameActive()
        }
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                application.registerForRemoteNotifications()
            }
            await FriendStore.shared.refreshNudgeDelivery()
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        FriendStore.shared.noteRemoteNudge(notification.request.content.userInfo, displayed: true)
        Telemetry.shared.checkpoint("push_banner", Self.subscription(in: notification.request.content.userInfo))
        return [.banner, .sound]
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        FriendStore.shared.noteRemoteNudge(userInfo, displayed: false)
        Telemetry.shared.checkpoint("push_silent", Self.subscription(in: userInfo))
        await FriendStore.shared.refresh()
        return .newData
    }

    /// Which CloudKit subscription woke this phone, so a missing nudge or refresh can be traced.
    private static func subscription(in userInfo: [AnyHashable: Any]) -> String {
        guard let dictionary = userInfo as? [String: NSObject],
              let note = CKNotification(fromRemoteNotificationDictionary: dictionary) else { return "sub=unknown" }
        return "sub=\(note.subscriptionID ?? "none")"
    }
}
