import Foundation
import Testing
@testable import HermesHQNative

struct HourlyHealthTests {
    private let heart = "HKQuantityTypeIdentifierHeartRate"
    private let hrv = "HKQuantityTypeIdentifierHeartRateVariabilitySDNN"

    private func request(_ args: [String: JSONValue]) -> DeviceAccess.Request {
        DeviceAccess.Request(id: String(repeating: "a", count: 32), op: "health.summary", args: args)
    }

    private func calendar() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "EST5EDT"))
        return calendar
    }

    @Test func hourlyOnlyReadsNamedEnabledTypes() throws {
        let other = "HKQuantityTypeIdentifierRestingHeartRate"
        let shared: Set<String> = [heart, other]
        let args: [String: JSONValue] = ["format": "types", "interval": "hourly", "metrics": [.string(heart), .string(hrv)]]
        let plan = try #require(DeviceAccess.hourlyHealthPlan(request(args), shared: shared))
        #expect(plan.types == [heart])
        #expect(plan.off == [hrv])
        let range = Date(timeIntervalSince1970: 0)..<Date(timeIntervalSince1970: 3600)
        let answer = DeviceAccess.hourlyHealthAnswer(plan, range: range, zone: .gmt, rows: [:])
        #expect(answer.result["interval"] == "hourly")
        #expect(answer.result["off"] == [.string(hrv)])
        #expect(answer.result["no_data"] == [.string(heart)])
        #expect(answer.result["types"] == .object([:]))
        #expect(answer.result["trimmed"] == nil)
        for extra: [String: JSONValue] in [["metrics": [.string(other)]], ["metrics": []], ["categories": ["heart"]]] {
            let invalid = request(args.merging(extra) { _, new in new })
            #expect(DeviceAccess.hourlyHealthPlan(invalid, shared: shared) == nil)
        }
    }

    @Test func olderAddOnsKeepBothSummaryFormatsAndTheDailyRange() throws {
        let shared: Set<String> = [heart, hrv]
        #expect(DeviceAccess.healthPlan(request([:]), shared: shared).legacy == ["heart"])
        let daily = request(["format": "types", "start": "2026-01-01", "end": "2026-02-28"])
        #expect(Set(DeviceAccess.healthPlan(daily, shared: shared).types) == shared)
        let range = DeviceAccess.healthRange(daily, calendar: try calendar())
        #expect(range.end.timeIntervalSince(range.start) == 31 * 86400)
        let item = try #require(HealthCatalog.byKey[heart])
        let day = DeviceAccess.HealthDay(day: "2026-01-01", average: 75, minimum: 70, maximum: 80)
        let entry = try #require(DeviceAccess.healthQuantity(item, days: [day], overall: day, multiDay: true))
        #expect(entry["by_day"]?["2026-01-01"]?["average"] == 75)
        #expect(entry["by_hour"] == nil)
    }

    @Test func hourlyRangeRejectsInvalidDatesAndAnythingBeyondSevenLocalDays() throws {
        let calendar = try calendar()
        let week = request(["start": "2026-10-29", "end": "2026-11-05"])
        let range = try #require(DeviceAccess.hourlyHealthRange(week, calendar: calendar))
        #expect(range.upperBound.timeIntervalSince(range.lowerBound) == 169 * 3600)
        for end in ["2026-11-05T00:00:01", "2026-10-29", "2026-10-28", "bad"] {
            let invalid = request(["start": "2026-10-29", "end": .string(end)])
            #expect(DeviceAccess.hourlyHealthRange(invalid, calendar: calendar) == nil)
        }
    }

    @Test func repeatedHourHasTwoOffsetsAndEmptyHoursAreAbsent() throws {
        let calendar = try calendar()
        let query = request(["start": "2026-11-01T01:15:00-04:00", "end": "2026-11-01T03:30:00-05:00"])
        let range = try #require(DeviceAccess.hourlyHealthRange(query, calendar: calendar))
        var hours = DeviceAccess.HealthHours(range: range, calendar: calendar)
        hours.add(100, at: range.lowerBound.addingTimeInterval(-1))
        hours.add(100, at: range.upperBound)
        hours.add(80, at: range.lowerBound.addingTimeInterval(3600))
        hours.add(70, at: range.lowerBound)
        hours.add(75.5, at: range.lowerBound.addingTimeInterval(10))
        hours.add(90, at: range.upperBound.addingTimeInterval(-1))
        let rows = hours.rows(unit: "count/min")
        #expect(rows.map { $0["start"]?.string } == ["2026-11-01T01:00:00-04:00", "2026-11-01T01:00:00-05:00",
                                                    "2026-11-01T03:00:00-05:00"])
        let first = try #require(rows.first)
        #expect(first == ["start": "2026-11-01T01:00:00-04:00", "average": 72.75, "min": 70,
                          "max": 75.5, "count": 2, "unit": "count/min"])
        #expect(rows.last?["count"] == 1)
    }

    @Test func heartRateTakesHealthsTimeWeightedAverage() throws {
        let calendar = try calendar()
        let start = Date(timeIntervalSince1970: 0)
        var hours = DeviceAccess.HealthHours(range: start..<start.addingTimeInterval(3 * 3600), calendar: calendar)
        // Two slow readings, then a short burst at 150: the plain mean is 130.
        for (minute, value) in [(0.0, 60.0), (30, 60)] { hours.add(value, at: start.addingTimeInterval(minute * 60)) }
        for second in 0..<7 { hours.add(150, at: start.addingTimeInterval(3300 + Double(second * 5))) }
        hours.add(70, at: start.addingTimeInterval(3600))
        hours.weigh(67.5, hour: start)
        // From beyond a partial hour's edge, and for an hour with no readings.
        hours.weigh(120, hour: start.addingTimeInterval(3600))
        hours.weigh(80, hour: start.addingTimeInterval(7200))
        let rows = hours.rows(unit: "count/min")
        #expect(rows.count == 2)
        #expect(rows[0]["average"] == 67.5 && rows[0]["min"] == 60 && rows[0]["max"] == 150 && rows[0]["count"] == 9)
        #expect(rows[1]["average"] == 70)
    }

    @Test func theHealthPageSaysBotsCanReadByTheHour() {
        #expect(DeviceAccess.Kind.health.footer.contains("hour by hour"))
    }

    @Test func recentRequestsSaysWhenAReadWasHourly() {
        let args: [String: JSONValue] = ["format": "types", "metrics": [.string(heart)]]
        #expect(DeviceAccess.describe(request(args)) == "Health: Heart Rate")
        #expect(DeviceAccess.describe(request(args.merging(["interval": "hourly"]) { _, new in new })) == "Health, hourly: Heart Rate")
    }

    @Test func springClockChangeKeepsOnlyTheTwoObservedHours() throws {
        let calendar = try calendar()
        let query = request(["start": "2026-03-08T01:00:00-05:00", "end": "2026-03-08T04:00:00-04:00"])
        let range = try #require(DeviceAccess.hourlyHealthRange(query, calendar: calendar))
        var hours = DeviceAccess.HealthHours(range: range, calendar: calendar)
        hours.add(42, at: range.lowerBound)
        hours.add(51, at: range.lowerBound.addingTimeInterval(3600))
        let plan = DeviceAccess.HealthPlan(types: [hrv])
        let answer = DeviceAccess.hourlyHealthAnswer(plan, range: range, zone: calendar.timeZone,
                                                     rows: [hrv: hours.rows(unit: "ms")])
        let entry = try #require(answer.result["types"]?[hrv])
        let rows = try #require(entry["by_hour"]?.array)
        #expect(rows.map { $0["start"]?.string } == ["2026-03-08T01:00:00-05:00", "2026-03-08T03:00:00-04:00"])
        #expect(rows.last?["unit"] == "ms")
        #expect(entry["by_day"] == nil && entry["latest"] == nil)
        #expect(answer.result["trimmed"] == nil)
    }

    @Test func oversizedAnswerIdentifiesEveryOmittedHourWithinTheByteLimit() throws {
        let calendar = try calendar()
        let week = request(["start": "2026-10-29", "end": "2026-11-05"])
        let range = try #require(DeviceAccess.hourlyHealthRange(week, calendar: calendar))
        var hours = DeviceAccess.HealthHours(range: range, calendar: calendar)
        // Deliberately long synthetic numbers force even compact JSON over 48,000 bytes.
        for index in 0..<169 {
            hours.add(1.2345678901234567e50, at: range.lowerBound.addingTimeInterval(Double(index * 3600)))
        }
        let rows = [heart: hours.rows(unit: "count/min"), hrv: hours.rows(unit: "ms")]
        let plan = DeviceAccess.HealthPlan(types: [heart, hrv])
        let answer = DeviceAccess.hourlyHealthAnswer(plan, range: range, zone: calendar.timeZone, rows: rows)
        let result = JSONValue.object(answer.result)
        #expect(answer.status == .done)
        #expect(try result.encoded().count <= DeviceAccess.healthResultLimit)
        #expect(result["trimmed"] == true)
        #expect(result["note"] != nil)
        for (key, original) in rows {
            let kept = try #require(result["types"]?[key]?["by_hour"]?.array)
            let missing = try #require(result["left_out_hours"]?[key]?.array)
            #expect(!kept.isEmpty && !missing.isEmpty)
            #expect(kept.compactMap { $0["start"] } + missing == original.compactMap { $0["start"] })
        }
    }
}
