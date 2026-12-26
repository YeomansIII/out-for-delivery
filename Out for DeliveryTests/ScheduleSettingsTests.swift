//
//  ScheduleSettingsTests.swift
//  Out for DeliveryTests
//
//  Covers what a baby stores for the schedule, and the checks on the times a caregiver
//  enters when correcting a nap.
//

import Testing
import Foundation
import CoreData
@testable import Out_for_Delivery

@MainActor
@Suite("Schedule settings")
struct ScheduleSettingsTests {

    private func makeBaby(ageDays: Int) -> (Baby, PersistenceController) {
        let controller = PersistenceController(inMemory: true)
        let baby = Baby(context: controller.viewContext)
        baby.id = UUID()
        baby.birthDate = Date().addingTimeInterval(TimeInterval(-ageDays * 86_400))
        return (baby, controller)
    }

    @Test("Every evening limit moves with bedtime")
    func bedtimeMovesTheEvening() {
        var settings = ScheduleSettings()
        #expect(settings.config == .sixMonthsThreeNaps)
        settings.bedtime = ScheduleConfig.clock(19)
        #expect(settings.config.bedtimeLatest == ScheduleConfig.clock(19))
        #expect(settings.config.bedtimeEarliest == ScheduleConfig.clock(18, 15))
        #expect(settings.config.skippedNapBedtimeEarliest == ScheduleConfig.clock(17, 45))
        settings.napCount = 2
        #expect(settings.config.naps.count == 2)
    }

    @Test("Settings saved by another version still load")
    func toleratesMissingValues() throws {
        let saved = Data(#"{"napCount":2,"somethingNew":true}"#.utf8)
        let settings = try JSONDecoder().decode(ScheduleSettings.self, from: saved)
        #expect(settings.napCount == 2)
        #expect(settings.daySleepCapMinutes == 180)
    }

    @Test("The schedule shows by age until a caregiver chooses")
    func showsByAge() {
        let (newborn, first) = makeBaby(ageDays: 20)
        let (older, second) = makeBaby(ageDays: 184)
        withExtendedLifetime((first, second)) {
            #expect(!newborn.showsSchedule)
            #expect(older.showsSchedule)
            newborn.scheduleSettings.isOn = true
            older.scheduleSettings.isOn = false
            #expect(newborn.showsSchedule)
            #expect(!older.showsSchedule)
        }
    }

    @Test("A skipped nap and a wake time last only for their own day")
    func dayStateExpires() {
        let (baby, controller) = makeBaby(ageDays: 184)
        withExtendedLifetime(controller) {
            let today = Calendar.current.startOfDay(for: Date())
            let wake = today.addingTimeInterval(7 * 3600)
            baby.updateScheduleDay(today) { $0.skipsLastNap = true }
            baby.updateScheduleDay(today) { $0.wake = wake }
            #expect(baby.scheduleDayState(for: today).skipsLastNap)
            #expect(baby.scheduleDayState(for: today).wake == wake)
            let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today)!
            #expect(baby.scheduleDayState(for: tomorrow).wake == nil)
            #expect(!baby.scheduleDayState(for: tomorrow).skipsLastNap)
        }
    }

    @Test("Times saved before awake spans existed still load")
    func dayStateFromAnOlderBuild() throws {
        let saved = Data(#"{"day":"2026-12-22","wake":0,"skipsLastNap":true}"#.utf8)
        let state = try JSONDecoder().decode(ScheduleDayState.self, from: saved)
        #expect(state.wake != nil && state.skipsLastNap && state.awake.isEmpty)
    }

    @Test("A corrected nap refuses times that cannot be right")
    func correctionChecks() {
        let midnight = Date(timeIntervalSince1970: 1_768_435_200)
        func at(_ hour: Double) -> Date { midnight.addingTimeInterval(hour * 3600) }
        func problem(_ start: Double, _ end: Double?, logged: [SleepSpan] = []) -> ScheduleEditView.Problem? {
            ScheduleEditView.problem(start: at(start), end: end.map(at), wake: at(7), logged: logged, now: at(12))
        }
        #expect(problem(9, 10) == nil)
        #expect(problem(11.5, nil) == nil)
        #expect(problem(10, 10) == .endsBeforeStart)
        #expect(problem(11, 13) == .inTheFuture)
        #expect(problem(6, 8) == .beforeWake)
        #expect(problem(9, 10, logged: [SleepSpan(start: at(9.5), end: at(11))]) == .overlaps)
    }
}
