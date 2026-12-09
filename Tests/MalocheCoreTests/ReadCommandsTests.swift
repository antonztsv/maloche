import Foundation
import Testing

@testable import MalocheCore

/// Monday 2026-11-09 and Tuesday: Code Review (Relaunch, Acme), Break, Private, and an archived Old Task.
@Suite struct ReadCommandsTests {
    private let database: AppDatabase
    private let quarterHours = RoundingSettings(stepMinutes: 15, mode: .nearest, level: .dayAndActivity)

    init() throws {
        var database = try AppDatabase.inMemory()
        database.builtInNames = [.break: "Break", .private: "Private"]
        self.database = database
        let acme = try database.createCustomer(name: "Acme").id!
        let relaunch = try database.createProject(name: "Relaunch", customerId: acme).id!
        let review = try database.createActivity(name: "Code Review", projectId: relaunch).id!
        let old = try database.createActivity(name: "Old Task").id!
        try database.setArchived(true, activities: [old])
        for (id, start, end) in [
            (review, "09:00", "10:30"), (try database.builtIn(.break).id!, "10:30", "10:45"),
            (try database.builtIn(.private).id!, "12:00", "12:30"), (review, "2026-11-10 09:07", "2026-11-10 09:59"),
        ] {
            _ = try database.insert(
                block: Block(activityId: id, startedAt: Fixture.at(start), endedAt: Fixture.at(end), source: .checkIn))
        }
    }

    private func call(
        _ tool: String, _ arguments: [String: JSONValue] = [:], rounding: RoundingSettings = RoundingSettings(),
        allowed: Bool = true
    ) -> ToolResult {
        ReadCommands.answer(
            ToolRequest(tool: tool, arguments: arguments), database: database, rounding: rounding, allowed: allowed,
            calendar: Fixture.berlin)
    }

    private func json(_ result: ToolResult) throws -> [String: Any] {
        #expect(!result.isError, "\(result.text)")
        return try #require(try JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
    }

    private func range(_ from: String, _ to: String) -> [String: JSONValue] {
        ["from": .string(from), "to": .string(to)]
    }

    @Test func listsActivitiesWithProjectCustomerKindAndArchived() throws {
        let activities = try #require(try json(call("list_activities"))["activities"] as? [[String: Any]])
        #expect(activities.map { $0["name"] as? String } == ["Code Review", "Old Task", "Break", "Private"])
        #expect(activities[0]["project"] as? String == "Relaunch")
        #expect(activities[0]["customer"] as? String == "Acme")
        #expect(activities.map { $0["kind"] as? String } == ["work", "work", "break", "private"])
        #expect(activities.map { $0["archived"] as? Bool } == [false, true, false, false])
    }

    @Test func listsEntriesInLocalTimeWithOffsetAndMinutes() throws {
        let answer = try json(call("list_entries", range("2026-11-09", "2026-11-10")))
        #expect(answer["from"] as? String == "2026-11-09")
        #expect(answer["to"] as? String == "2026-11-10")
        let entries = try #require(answer["entries"] as? [[String: Any]])
        #expect(entries.count == 4)
        #expect(entries[0]["start"] as? String == "2026-11-09T09:00:00+01:00")
        #expect(entries[0]["end"] as? String == "2026-11-09T10:30:00+01:00")
        #expect(entries[0]["minutes"] as? Double == 90)
        #expect(entries[0]["activity"] as? String == "Code Review")
        #expect(entries[0]["project"] as? String == "Relaunch")
        #expect(entries[0]["customer"] as? String == "Acme")
        #expect(entries.map { $0["kind"] as? String } == ["work", "break", "private", "work"])
        #expect(entries[3]["minutes"] as? Double == 52)
    }

    @Test func summarizesByCustomerAndNamesTheRounding() throws {
        let answer = try json(
            call(
                "summarize", range("2026-11-09", "2026-11-10").merging(["group_by": "customer"]) { $1 },
                rounding: quarterHours))
        #expect(answer["group_by"] as? String == "customer")
        #expect(answer["rounding"] as? String == "15 minutes, to the nearest, per day and activity")
        #expect(answer["work_minutes"] as? Double == 135)
        #expect(answer["break_minutes"] as? Double == 15)
        let groups = try #require(answer["groups"] as? [[String: Any]])
        #expect(groups.count == 1)
        #expect(groups[0]["customer"] as? String == "Acme")
        #expect(groups[0]["work_minutes"] as? Double == 135)
        let exact = try json(call("summarize", range("2026-11-09", "2026-11-10").merging(["group_by": "day"]) { $1 }))
        #expect(exact["rounding"] as? String == "none")
        let days = try #require(exact["groups"] as? [[String: Any]])
        #expect(days.map { $0["date"] as? String } == ["2026-11-09", "2026-11-10"])
        #expect(days.map { $0["work_minutes"] as? Double } == [90, 52])
        #expect(days.map { $0["break_minutes"] as? Double } == [15, 0])
    }

    @Test func summarizesByProjectAndActivity() throws {
        for (groupBy, key) in [("project", "project"), ("activity", "activity")] {
            let answer = try json(
                call("summarize", range("2026-11-09", "2026-11-09").merging(["group_by": .string(groupBy)]) { $1 }))
            let groups = try #require(answer["groups"] as? [[String: Any]])
            #expect(groups.map { $0[key] as? String } == [key == "project" ? "Relaunch" : "Code Review"])
            #expect(groups.map { $0["customer"] as? String } == ["Acme"])
            #expect(groups.map { $0["work_minutes"] as? Double } == [90])
        }
    }

    @Test(
        arguments: [
            ("list_entries", ["from": "2026-13-01", "to": "2026-11-10"], "from must be a date like 2026-11-30"),
            ("list_entries", ["from": "2026-11-09"], "to is required"),
            ("list_entries", ["from": "+026-01-05", "to": "2026-01-06"], "from must be a date like 2026-11-30"),
            ("list_entries", ["from": "2026-11-10", "to": "2026-11-09"], "to is before from"),
            ("list_entries", ["from": "2025-11-09", "to": "2026-11-10"], "at most 366"),
            (
                "summarize", ["from": "2026-11-09", "to": "2026-11-10", "group_by": "week"],
                "group_by must be day, activity"
            ),
            ("summarize", ["from": "2026-11-09", "to": "2026-11-10"], "group_by must be day, activity"),
        ] as [(String, [String: JSONValue], String)])
    func wrongArgumentsSayHowToAsk(tool: String, arguments: [String: JSONValue], hint: String) {
        let result = call(tool, arguments)
        #expect(result.isError)
        #expect(result.text.contains(hint), "\(result.text)")
    }

    @Test func aFullYearOfDaysIsAllowed() {
        #expect(!call("list_entries", range("2025-11-10", "2026-11-10")).isError)
    }

    @Test func switchedOffAnswersOnlyWithTheHint() {
        let result = call("list_entries", range("2026-11-09", "2026-11-10"), allowed: false)
        #expect(result.isError)
        #expect(result.text.contains("Allow AI clients to read your time"))
        #expect(!result.text.contains("Code Review"))
        #expect(call("list_activities", allowed: false).isError)
    }

    @Test func anUnknownToolNamesTheTools() {
        let result = call("delete_everything")
        #expect(result.isError)
        #expect(result.text.contains("list_activities, list_entries or summarize"))
    }

    @Test func requestsAndResultsTravelAsOneJSONLine() throws {
        let request = try JSONEncoder().encode(ToolRequest(tool: "list_activities", arguments: [:]))
        let line = ReadCommands.answer(
            line: request, database: database, rounding: RoundingSettings(), allowed: true, calendar: Fixture.berlin)
        #expect(!line.contains(UInt8(ascii: "\n")))
        let result = try JSONDecoder().decode(ToolResult.self, from: line)
        #expect(result.text.contains("Code Review"))
        let broken = try JSONDecoder().decode(
            ToolResult.self,
            from: ReadCommands.answer(
                line: Data("not json".utf8), database: database, rounding: RoundingSettings(), allowed: true,
                calendar: Fixture.berlin))
        #expect(broken.isError)
    }

    @Test func groupsAndEntriesWithoutCustomerOrProjectSaySoWithNull() throws {
        let weekly = try database.createActivity(name: "Weekly").id!
        _ = try database.insert(
            block: Block(
                activityId: weekly, startedAt: Fixture.at("13:00"), endedAt: Fixture.at("13:30"), source: .checkIn))
        let byCustomer = try json(
            call("summarize", range("2026-11-09", "2026-11-09").merging(["group_by": "customer"]) { $1 }))
        let groups = try #require(byCustomer["groups"] as? [[String: Any]])
        #expect(groups.count == 2)
        #expect(groups[1]["customer"] is NSNull)
        let byProject = try json(
            call("summarize", range("2026-11-09", "2026-11-09").merging(["group_by": "project"]) { $1 }))
        let projects = try #require(byProject["groups"] as? [[String: Any]])
        #expect(projects[1]["project"] is NSNull)
        #expect(projects[1]["customer"] is NSNull)
        let entries = try #require(
            try json(call("list_entries", range("2026-11-09", "2026-11-09")))["entries"] as? [[String: Any]])
        #expect(entries.last?["project"] is NSNull)
        #expect(entries.last?["customer"] is NSNull)
    }

    @Test func datesAreGregorianWhateverCalendarTheMacUses() throws {
        var japanese = Calendar(identifier: .japanese)
        japanese.timeZone = Fixture.berlin.timeZone
        let result = ReadCommands.answer(
            ToolRequest(tool: "list_entries", arguments: range("2026-11-09", "2026-11-10")), database: database,
            rounding: RoundingSettings(), allowed: true, calendar: japanese)
        let entries = try #require(try json(result)["entries"] as? [[String: Any]])
        #expect(entries.count == 4)
        let days = ReadCommands.answer(
            ToolRequest(
                tool: "summarize", arguments: range("2026-11-09", "2026-11-10").merging(["group_by": "day"]) { $1 }),
            database: database, rounding: RoundingSettings(), allowed: true, calendar: japanese)
        let groups = try #require(try json(days)["groups"] as? [[String: Any]])
        #expect(groups.map { $0["date"] as? String } == ["2026-11-09", "2026-11-10"])
    }

    @Test func offsetsFollowTheChangeToWinterTime() throws {
        let weekly = try database.createActivity(name: "Weekly").id!
        _ = try database.insert(
            block: Block(
                activityId: weekly, startedAt: Fixture.at("2026-10-25 01:30"), endedAt: Fixture.at("2026-10-25 03:30"),
                source: .checkIn))
        let entries = try #require(
            try json(call("list_entries", range("2026-10-25", "2026-10-25")))["entries"] as? [[String: Any]])
        #expect(entries.first?["start"] as? String == "2026-10-25T01:30:00+02:00")
        #expect(entries.first?["end"] as? String == "2026-10-25T03:30:00+01:00")
        #expect(entries.first?["minutes"] as? Double == 180)
    }

    @Test func roundingOverTheRangeSaysHowDaysAreRounded() throws {
        let rounding = RoundingSettings(stepMinutes: 15, mode: .up, level: .period)
        let answer = try json(
            call("summarize", range("2026-11-09", "2026-11-10").merging(["group_by": "day"]) { $1 }, rounding: rounding)
        )
        #expect(
            answer["rounding"] as? String == "15 minutes, up, per activity over the range, days per day and activity")
    }
}
