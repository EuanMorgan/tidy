import Testing
@testable import TidyCore

@Suite struct SMCDecodingTests {
    @Test func decodesLittleEndianFloats() {
        #expect(SMC.DataType.flt.decode([0x00, 0xD0, 0x10, 0x45]) == 2317)
    }

    @Test func decodesBigEndianFixedPointAndIntegers() {
        #expect(SMC.DataType.fpe2.decode([0x1A, 0x0C]) == 1667)
        #expect(SMC.DataType.sp78.decode([0x2D, 0x80]) == 45.5)
        #expect(SMC.DataType.sp78.decode([0xFF, 0x80]) == -0.5)
        #expect(SMC.DataType.ui8.decode([0x09]) == 9)
        #expect(SMC.DataType.ui16.decode([0x01, 0x2C]) == 300)
        #expect(SMC.DataType.ui32.decode([0x00, 0x00, 0x0A, 0xF8]) == 2808)
    }

    @Test func rejectsBytesOfTheWrongLength() {
        #expect(SMC.DataType.ui16.decode([0x01]) == nil)
        #expect(SMC.DataType.flt.decode([0x00, 0xD0]) == nil)
    }

    @Test func keyDataMatchesTheKernelsEightyByteStruct() {
        #expect(MemoryLayout<SMC.KeyData>.size == 80)
    }
}

@Suite struct CounterTests {
    @Test func reportsGrowthAndTreatsABackwardsCounterAsReset() {
        var deltas = CounterDeltas<String>()
        #expect(deltas.next(["en0": 100, "disk": 1000]) == [:])
        #expect(deltas.next(["en0": 350, "disk": 40, "en1": 5000]) == ["en0": 250, "disk": 40])
    }

    @Test func coreLoadSurvivesATickCounterWrapping() {
        let previous = [CoreTicks(busy: UInt32.max - 49, idle: 1000), CoreTicks(busy: 7, idle: 300)]
        let current = [CoreTicks(busy: 50, idle: 1100), CoreTicks(busy: 7, idle: 500)]
        let load = CoreTicks.load(from: previous, to: current)
        #expect(load.perCore == [0.5, 0])
        #expect(load.overall == 0.25)
    }
}
