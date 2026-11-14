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
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        application.registerForRemoteNotifications()
        Task { @MainActor in
            await HealthKitService.shared.enableStepDelivery {
                await StepRefresh.persistLatest()
            }
        }
        return true
    }

    func applicationWillResignActive(_ application: UIApplication) {
        MainActor.assumeIsolated {
            StepRefresh.publishWidget?()
        }
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        MainActor.assumeIsolated {
            StepRefresh.pushWidgetOnExit?()
        }
    }

    func applicationWillTerminate(_ application: UIApplication) {
        MainActor.assumeIsolated {
            StepRefresh.pushWidgetOnExit?()
        }
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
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
        return [.banner, .sound]
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        FriendStore.shared.noteRemoteNudge(userInfo, displayed: false)
        await FriendStore.shared.refresh()
        return .newData
    }
}
