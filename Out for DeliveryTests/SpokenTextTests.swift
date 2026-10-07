//
//  SpokenTextTests.swift
//  Out for DeliveryTests
//
//  Covers `Spoken`, the text Siri reads aloud for the voice intents.
//
//  Worth testing because Siri is the one surface where the caregiver hears a number
//  instead of seeing it. The spoken value must match what the app shows: the same
//  truncated "time since", the same volume precision, and units spelled out so Siri
//  does not read "ml" letter by letter.
//

import Testing
import Foundation
@testable import Out_for_Delivery

@Suite("Spoken text for Siri")
struct SpokenTextTests {

    @Test("Time since truncates to whole minutes, like the Home tiles")
    func elapsedTruncates() {
        #expect(Spoken.elapsed(30) == "less than a minute")
        #expect(Spoken.elapsed(-5) == "less than a minute")
        #expect(Spoken.elapsed(59 * 60 + 59) == "59 minutes")
        #expect(Spoken.elapsed(2 * 3600 + 15 * 60 + 50) == "2 hours, 15 minutes")
        #expect(Spoken.elapsed(3600) == "1 hour")
    }

    @Test("Contraction length reads in minutes and seconds")
    func contractionDuration() {
        #expect(Spoken.duration(52) == "52 seconds")
        #expect(Spoken.duration(65) == "1 minute, 5 seconds")
    }

    @Test("Volumes spell out the unit at the app's display precision")
    func volumes() {
        #expect(Spoken.volume(90, unit: .milliliters) == "90 milliliters")
        #expect(Spoken.volume(1, unit: .milliliters) == "1 milliliter")
        #expect(Spoken.volume(VolumeUnit.ounces.toMilliliters(3), unit: .ounces) == "3 ounces")
        #expect(Spoken.volume(VolumeUnit.ounces.toMilliliters(2.5), unit: .ounces) == "2.5 ounces")
        #expect(Spoken.volume(VolumeUnit.ounces.toMilliliters(1), unit: .ounces) == "1 ounce")
    }

    @Test("Nursing minutes round like a saved feed")
    func nursingMinutes() {
        #expect(Spoken.minutes(29) == "0 minutes")
        #expect(Spoken.minutes(90) == "2 minutes")
        #expect(Spoken.minutesSoFar(60) == "1 minute so far")
    }
}
