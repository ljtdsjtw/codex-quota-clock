import Foundation

// Compile with Shared.swift and APICreditLedger.swift.
@main
enum CreditBalanceTests {
    static func main() throws {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let now = start.addingTimeInterval(600)
        var grant = CreditGrant(start: start, expiry: now.addingTimeInterval(3600), amount: 80)
        precondition(grant.remaining == nil)
        grant.costs = CreditReading(amount: 4, date: now)
        precondition(grant.remaining == 76 && grant.balanceDate == now)
        precondition(grant.summary(at: now).contains("估计剩余"))

        let checkedAt = now.addingTimeInterval(-120)
        grant.checked = CreditReading(amount: 65, date: checkedAt)
        grant.costs = CreditReading(amount: 0, date: now)
        precondition(grant.remaining == 65 && grant.separateEstimate == nil && grant.balanceDate == checkedAt)
        grant.costs = CreditReading(amount: 2, date: now)
        let loaded = try JSONDecoder().decode(CreditGrant.self, from: JSONEncoder().encode(grant))
        precondition(loaded.remaining == 65 && loaded.estimatedRemaining == 63)
        precondition(loaded.summary(at: now).contains(usd(65)) && loaded.summary(at: now).contains(usd(63)))
        precondition(loaded.balanceDate == checkedAt)
        precondition(loaded.summary(at: loaded.expiry) == "上期已到期")
    }
}
