//
//  VolumeInputTests.swift
//  Out for DeliveryTests
//
//  Covers `VolumeUnit.milliliters(fromInput:)` — the parse behind the tap-to-type
//  amount on the Log Feed screen.
//
//  Worth testing rather than eyeballing: it turns free text into the millilitres that
//  get *stored*. A wrong unit conversion or a silently accepted junk value writes a
//  false medical number into the record, and the same value then feeds the totals and
//  the feed insights.
//

import Testing
import Foundation
@testable import Out_for_Delivery

@Suite("Typed volume entry")
struct VolumeInputTests {

    @Test("Millilitres parse as entered")
    func millilitresParseDirectly() {
        #expect(VolumeUnit.milliliters.milliliters(fromInput: "65") == 65)
        #expect(VolumeUnit.milliliters.milliliters(fromInput: "0") == 0)
    }

    @Test("Ounces convert to canonical millilitres")
    func ouncesConvert() throws {
        let ml = try #require(VolumeUnit.ounces.milliliters(fromInput: "3.5"))
        #expect(abs(ml - 3.5 * 29.5735) < 0.0001)
    }

    /// Some locales' keypads type a comma, so both separators must land on the same
    /// amount rather than one of them failing to parse.
    @Test("Either decimal separator works")
    func acceptsCommaAndPoint() throws {
        let point = try #require(VolumeUnit.ounces.milliliters(fromInput: "2.5"))
        let comma = try #require(VolumeUnit.ounces.milliliters(fromInput: "2,5"))
        #expect(point == comma)
    }

    @Test("Surrounding spaces are ignored")
    func trimsWhitespace() {
        #expect(VolumeUnit.milliliters.milliliters(fromInput: "  90 ") == 90)
    }

    /// Nil means "no amount recorded", which the editor stores as nil rather than 0.
    @Test("Unusable text parses to nothing")
    func rejectsJunk() {
        #expect(VolumeUnit.milliliters.milliliters(fromInput: "") == nil)
        #expect(VolumeUnit.milliliters.milliliters(fromInput: "abc") == nil)
        #expect(VolumeUnit.milliliters.milliliters(fromInput: "-5") == nil)
        #expect(VolumeUnit.ounces.milliliters(fromInput: "3.5 oz") == nil)
    }

    /// The editor re-displays a stored amount in the field and parses it back on the
    /// next edit, so that round trip must not drift the recorded millilitres.
    @Test("Display text parses back to the same amount", arguments: [60.0, 90.0, 120.0])
    func roundTripsThroughDisplay(_ storedML: Double) throws {
        let text = VolumeUnit.milliliters.inputString(fromMilliliters: storedML)
        let parsed = try #require(VolumeUnit.milliliters.milliliters(fromInput: text))
        #expect(parsed == storedML)
    }
}
