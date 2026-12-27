import Foundation

let apiCreditWidgetKind = "OpenAIMonthlyAPICredits"

struct CreditReading: Codable, Equatable {
    var amount: Decimal
    var date: Date
    // Missing on readings saved before the cost interval was persisted.
    var from: Date? = nil
    // Random local connection, never derived from credentials or account data.
    var connection: UUID? = nil
}

struct CreditGrant: Codable, Equatable, Identifiable {
    var id = UUID()
    var start: Date
    var expiry: Date
    var amount: Decimal
    // The grant's balance as read in Credit grants, and organization-wide
    // costs reported after that reading (or after issuance if there is none).
    var checked: CreditReading?
    var costs: CreditReading?

    var anchor: Date { checked?.date ?? start }
    var estimatedRemaining: Decimal? {
        guard let costs, costs.date > anchor, costs.date <= expiry, !costs.amount.isNaN,
              costs.from == nil || costs.from == costStart else { return nil }
        let balance = checked?.amount ?? amount
        if costs.amount >= balance { return 0 }
        if costs.amount <= balance - amount { return amount }
        return balance - costs.amount
    }
    // The API accepts integer seconds. Exclude the second straddling a manual check.
    var costStart: Date { Date(timeIntervalSince1970: anchor.timeIntervalSince1970.rounded(.up)) }
    var remaining: Decimal? { checked?.amount ?? estimatedRemaining }
    var balanceSource: String { checked == nil ? "估算余额" : "上次核对余额" }
    var balanceDate: Date? { checked?.date ?? (estimatedRemaining != nil ? costs?.date : nil) }
    var separateEstimate: String? {
        guard let checked, let estimate = estimatedRemaining, usd(estimate) != usd(checked.amount) else { return nil }
        return "估算余额 " + usd(estimate)
    }
    func active(at date: Date) -> Bool { start <= date && date < expiry && amount > 0 && !amount.isNaN }

    func visible(at date: Date) -> Self {
        var value = self
        if let checked, checked.date > date || checked.date < start || checked.date >= expiry ||
            checked.amount.isNaN || checked.amount < 0 || checked.amount > amount {
            value.checked = nil
            value.costs = nil
        }
        if let costs, costs.date > date || value.estimatedRemaining == nil { value.costs = nil }
        return value
    }

    func summary(at date: Date) -> String {
        if date < start { return "尚未生效" }
        guard active(at: date) else { return "上期已到期" }
        let value = visible(at: date)
        return value.activeSummary
    }

    private var activeSummary: String {
        guard let remaining else { return "已到账 " + usd(amount) + " · 余额待核对" }
        if checked != nil {
            return "上次核对 " + usd(remaining) + (separateEstimate.map { " · " + $0 } ?? "")
        }
        return "估计剩余 " + usd(remaining)
    }
}

struct CreditLink: Codable, Equatable {
    let id: UUID
    let grantID: UUID
}

struct CreditLedger: Codable {
    var grants: [CreditGrant] = []
    var link: CreditLink? = nil
    // Snapshots preserve both the manual anchor and the old cost interval.
    var costHistory: [CreditGrant]? = nil

    func scoped(_ grant: CreditGrant) -> CreditGrant {
        var value = grant
        guard let link, link.grantID == grant.id, link.id == grant.costs?.connection else {
            value.costs = nil
            return value
        }
        return value
    }

    mutating func archiveCosts(for id: UUID) {
        guard let index = grants.firstIndex(where: { $0.id == id }), grants[index].costs != nil else { return }
        if costHistory == nil { costHistory = [] }
        costHistory?.append(grants[index])
        grants[index].costs = nil
    }

    mutating func detach() {
        if let link { archiveCosts(for: link.grantID) }
        link = nil
    }

    func priorEstimates(at date: Date) -> [CreditGrant] {
        let unassigned = grants.filter { $0.costs != nil && scoped($0).costs == nil }
        return ((costHistory ?? []) + unassigned).filter { ($0.costs?.date ?? .distantFuture) <= date }
            .sorted { ($0.costs?.date ?? .distantPast) > ($1.costs?.date ?? .distantPast) }
    }

    // Records are kept newest first. Adjacent billing periods can touch.
    func latest(at date: Date) -> CreditGrant? {
        grants.filter { $0.start <= date }.max { $0.start < $1.start }
    }

    func display(at date: Date) -> CreditGrant? {
        let last = latest(at: date)
        if let last, last.active(at: date) { return scoped(last).visible(at: date) }
        return (grants.filter { $0.start > date }.min { $0.start < $1.start } ?? last)?.visible(at: date)
    }

    func boundaries(after now: Date) -> [Date] {
        let dates = grants.flatMap { [$0.start, $0.expiry, $0.checked?.date, $0.costs?.date].compactMap { $0 } }
        return Set(dates.filter { $0 > now }).sorted()
    }

    mutating func record(_ grant: CreditGrant, now: Date, retaining selected: CreditLink? = nil) throws {
        var grant = grant
        guard !grant.amount.isNaN, grant.amount > 0 else { throw CreditError("到账金额须大于零。") }
        guard grant.start <= now else { throw CreditError("请在赠额生效后登记。") }
        guard grant.start < grant.expiry else { throw CreditError("到期时间须晚于生效时间。") }
        if let reading = grant.checked {
            guard !reading.amount.isNaN, reading.amount >= 0, reading.amount <= grant.amount,
                  reading.date >= grant.start, reading.date <= now, reading.date < grant.expiry else {
                throw CreditError("核对余额应在零和到账金额之间，核对时间应在本期有效期内。")
            }
        }
        guard !grants.contains(where: {
            $0.id != grant.id && $0.start < grant.expiry && grant.start < $0.expiry
        }) else { throw CreditError("这个账期与已有记录重叠。同一期加发的赠额可以在原记录中修改。") }
        if let old = grants.first(where: { $0.id == grant.id }) {
            // An editor may have opened before the latest sync completed.
            let samePeriod = old.start == grant.start && old.expiry == grant.expiry && old.amount == grant.amount
            if !samePeriod || old.checked != grant.checked {
                archiveCosts(for: old.id)
                grant.costs = nil
                if link?.grantID == old.id && (!samePeriod || selected != link) { link = nil }
            } else {
                grant.costs = old.costs
            }
        } else {
            // A manual entry cannot introduce a cost reading or inherit a connection.
            grant.costs = nil
            if link?.grantID == grant.id { link = nil }
        }
        if let costs = grant.costs, costs.date > now || grant.estimatedRemaining == nil { grant.costs = nil }
        grants.removeAll { $0.id == grant.id }
        grants.append(grant)
        grants.sort { $0.start > $1.start }
    }

    static func load() throws -> Self {
        let file = try WidgetData.sharedFile("api-credits.json")
        do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Self() }
    }
    func save() throws {
        try JSONEncoder().encode(self).write(to: WidgetData.sharedFile("api-credits.json"), options: .atomic)
    }
}

struct CreditError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func detailedUSD(_ amount: Decimal) -> String {
    if abs(amount) < Decimal(string: "0.01")! { return usd(amount) }
    return amount.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")).precision(.fractionLength(2...6)))
}

func usd(_ amount: Decimal) -> String {
    let style = Decimal.FormatStyle.Currency(code: "USD", locale: Locale(identifier: "en_US"))
    if amount != 0 && abs(amount) < Decimal(string: "0.01")! {
        if abs(amount) < Decimal(string: "0.000001")! {
            return amount < 0 ? "−<$0.000001" : "<$0.000001"
        }
        return amount.formatted(style.precision(.fractionLength(2...6)))
    }
    return amount.formatted(style)
}
