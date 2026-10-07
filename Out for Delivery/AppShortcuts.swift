//
//  AppShortcuts.swift
//  Out for Delivery
//
//  The phrases that run the Siri intents in SiriIntents.swift with no setup. iOS
//  allows at most ten App Shortcuts per app.
//
//  Every phrase must contain the app name, and can contain at most one parameter.
//  Siri also accepts the short names in Info.plist's `INAlternativeAppNames` ("Baby
//  Log") wherever a phrase says `.applicationName`. Phrases that name a baby depend
//  on `updateAppShortcutParameters()`, which RootView calls whenever the babies change.
//

import AppIntents

struct OutForDeliveryShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartFeedIntent(),
            phrases: [
                "Start a feed in \(.applicationName)",
                "Log a feed in \(.applicationName)",
                "Start a \(\.$kind) feed in \(.applicationName)",
                "Log a \(\.$kind) feed in \(.applicationName)",
                "Log a \(\.$kind) in \(.applicationName)",
                "Start \(\.$kind) in \(.applicationName)",
                "Start a feed for \(\.$baby) in \(.applicationName)",
                "Start nursing on the \(\.$side) side in \(.applicationName)",
            ],
            shortTitle: "Start Feed",
            systemImageName: "waterbottle"
        )
        AppShortcut(
            intent: SwitchNursingSideIntent(),
            phrases: [
                "Switch sides in \(.applicationName)",
                "Switch the feed side in \(.applicationName)",
            ],
            shortTitle: "Switch Side",
            systemImageName: "arrow.left.arrow.right"
        )
        AppShortcut(
            intent: StopFeedIntent(),
            phrases: [
                "Stop the feed in \(.applicationName)",
                "End the feed in \(.applicationName)",
                "Stop nursing in \(.applicationName)",
                "Finish the feed in \(.applicationName)",
            ],
            shortTitle: "Stop Nursing",
            systemImageName: "stop.circle"
        )
        AppShortcut(
            intent: LastFeedIntent(),
            phrases: [
                "When was the last feed in \(.applicationName)",
                "When did the baby last eat in \(.applicationName)",
                "Time since last feed in \(.applicationName)",
                "When did \(\.$baby) last eat in \(.applicationName)",
                "When was \(\.$baby)'s last feed in \(.applicationName)",
            ],
            shortTitle: "Last Feed",
            systemImageName: "clock"
        )
        AppShortcut(
            intent: LogDiaperIntent(),
            phrases: [
                "Log a diaper in \(.applicationName)",
                "Log a diaper change in \(.applicationName)",
                "Log a \(\.$kind) diaper in \(.applicationName)",
                "Log a diaper for \(\.$baby) in \(.applicationName)",
            ],
            shortTitle: "Log Diaper",
            systemImageName: "drop.fill"
        )
        AppShortcut(
            intent: LastDiaperIntent(),
            phrases: [
                "When was the last diaper change in \(.applicationName)",
                "When was the last diaper in \(.applicationName)",
                "When was \(\.$baby)'s last diaper in \(.applicationName)",
            ],
            shortTitle: "Last Diaper",
            systemImageName: "clock.arrow.circlepath"
        )
        AppShortcut(
            intent: StartSleepIntent(),
            phrases: [
                "The baby is asleep in \(.applicationName)",
                "Start sleep in \(.applicationName)",
                "Log sleep in \(.applicationName)",
                "\(\.$baby) is asleep in \(.applicationName)",
            ],
            shortTitle: "Baby Asleep",
            systemImageName: "moon.zzz.fill"
        )
        AppShortcut(
            intent: EndSleepIntent(),
            phrases: [
                "The baby is awake in \(.applicationName)",
                "End sleep in \(.applicationName)",
                "The baby woke up in \(.applicationName)",
                "\(\.$baby) is awake in \(.applicationName)",
            ],
            shortTitle: "Baby Awake",
            systemImageName: "sun.max.fill"
        )
        AppShortcut(
            intent: LogPumpIntent(),
            phrases: [
                "Log a pump in \(.applicationName)",
                "Log a pump session in \(.applicationName)",
                "Log pumping in \(.applicationName)",
            ],
            shortTitle: "Log Pump",
            systemImageName: "waveform.path.ecg"
        )
        AppShortcut(
            intent: ContractionSiriIntent(),
            phrases: [
                "Start a contraction in \(.applicationName)",
                "Stop the contraction in \(.applicationName)",
                "Time a contraction in \(.applicationName)",
                "Contraction in \(.applicationName)",
            ],
            shortTitle: "Contraction",
            systemImageName: "stopwatch"
        )
    }
}
