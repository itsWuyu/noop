import XCTest
import StrandAnalytics
import WhoopProtocol
import WhoopStore
import ZeppProtocol
@testable import Strand

/// Pins how Helio Strap records become NOOP rows, from the strap's own wire bytes.
final class HelioMapperTests: XCTestCase {

    private let midnight: UInt32 = 1_790_632_800
    /// The strap counts sleep minutes from the midnight BEFORE its reference.
    private var base: Int { Int(midnight) - 86_400 }
    private var start: Int { base + 1380 * 60 }
    private var now: Date { Date(timeIntervalSince1970: TimeInterval(base + 1800 * 60)) }

    private func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
    private func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16) }

    private func parse(_ type: ZeppFetchType, _ bytes: [UInt8]) throws -> ZeppParsedRecords {
        try ZeppRecordParser.parse(type, data: bytes, start: Date(timeIntervalSince1970: TimeInterval(start)))
    }

    /// 20 min awake, 100 light, 100 deep (its record overlaps the light one by 10), 100 REM.
    private func sleepRecord() -> [UInt8] {
        var r = [UInt8](repeating: 0, count: ZeppSleepSession.recordLength)
        r.replaceSubrange(0..<4, with: le32(base + 1700 * 60))
        r.replaceSubrange(4..<8, with: le32(Int(midnight)))
        let stages: [(Int, Int, UInt8)] = [(1380, 1399, 0x07), (1400, 1499, 0x04), (1490, 1599, 0x05), (1600, 1699, 0x08)]
        r[0x054] = UInt8(stages.count)
        for (i, stage) in stages.enumerated() {
            let at = 0x056 + 5 * i
            r.replaceSubrange(at..<(at + 2), with: le16(stage.0))
            r.replaceSubrange((at + 2)..<(at + 4), with: le16(stage.1))
            r[at + 4] = stage.2
        }
        return r
    }

    private func rounds() throws -> [ZeppParsedRecords] {
        let activity: [UInt8] = [0x78, 0, 5, 50, 0, 0, 0, 0,
                                 0x73, 0, 0xFF, 0xFF, 0, 0, 0, 0,    // off the wrist: no reading
                                 0x78, 0, 7, 52, 0, 0, 0, 0]
        // One typed value per statement: a long `+` chain of byte arrays exceeds the type-checker's budget.
        let temperature: [UInt8] = [0, 3350, 0, 0].flatMap { (raw: Int) -> [UInt8] in le16(raw) }
        let threeMinutes: [UInt8] = Array([temperature, temperature, temperature].joined())
        var hrv: [UInt8] = []
        // The last two do not count: no reading, and before the night.
        let readings: [(Int, UInt8)] = [(600, 40), (1200, 60), (1800, 0), (-3600, 200)]
        for (offset, milliseconds) in readings {
            hrv += le32(start + offset)
            hrv += [0, milliseconds]
        }
        var respiration: [UInt8] = le32(start + 600)
        respiration += [4, 14, 0, 0]
        var out: [ZeppParsedRecords] = []
        out.append(try parse(.sleepSession, sleepRecord()))
        out.append(try parse(.activity, activity))
        out.append(try parse(.temperature, threeMinutes))
        out.append(try parse(.hrv, hrv))
        out.append(try parse(.sleepRespiratoryRate, respiration))
        return out
    }

    func testNightKeepsTheStrapsOwnStagesAndHRV() throws {
        let out = HelioMapper.map(try rounds(), since: .distantPast, now: now, lastStep: nil)
        let night = try XCTUnwrap(out.nights.first)
        XCTAssertEqual(out.nights.count, 1)
        XCTAssertEqual([night.startTs, night.endTs], [start, base + 1700 * 60])
        let stages = AnalyticsEngine.decodeStages(night.stagesJSON)
        XCTAssertEqual(stages.map(\.stage), ["wake", "light", "deep", "rem"])
        XCTAssertEqual(stages.map { ($0.end - $0.start) / 60 }, [20, 100, 100, 100])
        XCTAssertEqual(try XCTUnwrap(night.efficiency), 300.0 / 320.0, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(night.avgHrv), 50, accuracy: 0.0001)
        XCTAssertNil(night.restingHr)
    }

    func testStreamsSkipMissingReadingsAndOffWristTemperature() throws {
        let streams = HelioMapper.map(try rounds(), since: .distantPast, now: now, lastStep: nil).streams
        XCTAssertEqual(streams.hr, [HRSample(ts: start, bpm: 50), HRSample(ts: start + 120, bpm: 52)])
        XCTAssertEqual(streams.skinTemp.map(\.ts), [start, start + 120])
        XCTAssertEqual(streams.skinTemp.map(\.raw), [3350, 3350])
        XCTAssertEqual(streams.resp.map(\.raw), [14_000])
        XCTAssertTrue(OuraRespScale.isRingRateStream(deviceId: "huami-1234"))
    }

    func testStepsContinueTheStoredCounterWithoutCountingTwice() throws {
        let first = HelioMapper.map(try rounds(), since: .distantPast, now: now, lastStep: nil).streams.steps
        XCTAssertEqual(first.map(\.counter), [0, 5, 12])
        let again = HelioMapper.map(try rounds(), since: .distantPast, now: now, lastStep: first.last).streams.steps
        XCTAssertEqual(again, [])
        let continued = HelioMapper.map(try rounds(), since: .distantPast, now: now,
                                        lastStep: StepSample(ts: start, counter: 65_530)).streams.steps
        XCTAssertEqual(continued.map(\.counter), [1])    // wraps like the u16 it is
    }

    func testANightOnlyPartlyInsideTheWindowIsNotEmitted() throws {
        let since = Date(timeIntervalSince1970: TimeInterval(start + 60))
        XCTAssertEqual(HelioMapper.map(try rounds(), since: since, now: now, lastStep: nil).nights, [])
    }

    func testKeyText() {
        let key = "0123456789abcdef0123456789abcdef"
        XCTAssertEqual(HelioKeyStore.normalized(" 0x01:23:45:67 89ABCDEF 0123456789abcdef\n"), key)
        XCTAssertNil(HelioKeyStore.normalized(String(key.dropLast())))
        XCTAssertNil(HelioKeyStore.normalized("g" + key.dropFirst()))
    }
}
