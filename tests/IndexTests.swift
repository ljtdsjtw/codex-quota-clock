import Foundation

enum IndexTests {
    static func run() throws {
        var count = 0
        func check(_ value: Bool, line: Int = #line) {
            precondition(value, "IndexTests.swift line \(line)")
            count += 1
        }
        typealias Record = [String: Any]
        let base = 1_800_000_000
        let reset = base + 3600
        func chat(_ id: String, amount: Int64 = 17, _ extra: Record = [:]) -> Record {
            let first = [String(base): amount]
            let value: Record = ["id": id, "account": "A", "total": amount, "latest": amount,
                                 "latestAt": base, "turnAt": base, "turnTokens": amount,
                                 "size": 100, "mtime": 0, "hours": first, "minutes": first, "weeks": [:]]
            return value.merging(extra) { _, new in new }
        }
        func index(_ files: [String: Record], choices: [String: String]? = nil) throws -> LocalTokenHistory {
            let selected = choices ?? Dictionary(uniqueKeysWithValues: files.keys.map { ($0, $0) })
            let test: Record = ["files": files, "chosen": selected, "home": "/fixture",
                               "names": [:], "issues": [], "directories": [:]]
            return try LocalTokenHistory(data: JSONSerialization.data(withJSONObject: test))
        }
        let a = chat("a"), b = chat("b", amount: 23)
        let combined = try index(["a": a, "b": b])
        check(combined.minutes[base] == 40 && combined.hours[base] == 40 && combined.issues.isEmpty)
        check(combined.chats.map(\.id) == ["a", "b"])
        for extra: Record in [
            ["latest": -1], ["turnTokens": 18], ["total": -1], ["latestAt": Int.max], ["turnAt": -1],
            ["hours": [String(base): Int64.max]], ["minutes": [String(base): Int64.max]],
            ["minutes": [String(base): 10, String(base+60): -1]], ["minutes": [String(base+1): 17]],
            ["hours": [String(base): 17, String(base+3600): 1]], ["hours": [:]], ["minutes": [:]],
            ["id": "a"], ["id": ""]
        ] {
            let partial = try index(["a": a, "b": chat("b", extra)])
            check(partial.chats.map(\.id) == ["a"] && !partial.issues.isEmpty)
            check(partial.minutes[base] == 17 && partial.hours[base] == 17)
        }
        let missing = try index(["a": a], choices: ["a": "a", "x": "a", "b": "missing"])
        check(missing.minutes[base] == 17 && missing.issues.count == 1)
        let full = try index(["a": chat("a", amount: .max)])
        check(full.hours[base] == Int64.max && full.issues.isEmpty)
        do {
            _ = try index(["a": chat("a", amount: .max), "b": b])
            check(false)
        } catch { check(error is QuotaError) }

        for invalid: [Double] in [[], [0], [1e300, 30], [-1, 30], [Double(base)+0.5, 30],
                              [Double(reset), 1], [Double(base), -1], [Double(base), 101],
                              [Double(reset-605101), 3], [Double(base), 5, 2]] {
            let record = chat("b", ["weeks": [String(reset): invalid]])
            let test = try index(["b": record])
            check(test.weeks.isEmpty && test.issues.count == 1 && test.chats[0].total == 17)
        }
        func recorded(_ id: String, _ percent: Int, _ account: String = "A", _ stamp: Int = 0) -> Record {
            chat(id, ["weeks": [String(reset): [base + stamp, percent]], "account": account])
        }
        let overlap = ["a": recorded("a", 48), "b": recorded("b", 47), "c": recorded("c", 62, "B")]
        for _ in 0..<12 {
            let test = try index(overlap)
            check(test.weeks.map(\.account) == ["A", "B"] && test.weeks.map(\.used) == [48, 62])
        }
        let recent = try index(["a": recorded("a", 50), "b": recorded("b", 49, "A", 1)])
        check(recent.weeks.map(\.used) == [49])
        let shifted = [String(reset): [base, 20], String(reset+299): [base+1, 22],
                       String(reset+300): [base+2, 23], String(reset+590): [base+3, 24]]
        let nonChaining = try index(["a": chat("a", ["weeks": shifted])])
        check(nonChaining.weeks.map(\.used) == [24, 22])
        print("\(count) local index consistency checks passed")
    }
}
