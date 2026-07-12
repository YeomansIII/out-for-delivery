//
//  AppDelegate.swift
//  Out for Delivery
//
//  SwiftUI apps have no application delegate by default, but accepting a CloudKit
//  share invitation requires one: it points each new scene at our custom
//  SceneDelegate, which receives the accepted share. Wired up in the App via
//  @UIApplicationDelegateAdaptor.
//

import UIKit
import os

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Enable silent CloudKit pushes so a peer's feed (or a Stop) wakes the app in
        // the background to re-arm / cancel the feed reminder. NSPersistentCloudKit-
        // Container manages the subscription; we only need the app registered.
        application.registerForRemoteNotifications()
        Logger.reminder.info("Launch: requested remote-notification registration")
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        Logger.reminder.info("Registered for remote notifications (\(deviceToken.count, privacy: .public)-byte token)")
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        Logger.reminder.error("Failed to register for remote notifications: \(error.localizedDescription, privacy: .public)")
    }

    /// A silent CloudKit push arrived (foreground or a background wake). Let the feed
    /// reminder re-arm against the imported changes, then report the result. The
    /// completion handler is called exactly once.
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        Logger.reminder.info("Remote notification received (app state \(application.applicationState.rawValue, privacy: .public))")
        Task { @MainActor in
            let landed = await FeedReminderManager.shared.handleBackgroundPush()
            Logger.reminder.info("Background push handled, changesLanded=\(landed, privacy: .public)")
            completionHandler(landed ? .newData : .noData)
        }
    }
}
