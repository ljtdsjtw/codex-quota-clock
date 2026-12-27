import Foundation

// The only URL loader in this session. Every request terminates here.
private final class CostFixture: URLProtocol, @unchecked Sendable {
    static var pages: [(Int, String)] = []
    static var requests: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        let (status, json) = Self.pages.isEmpty ? (500, "") : Self.pages.removeFirst()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                                                            httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

enum CreditCostsTests {
    static func run() async -> Int {
        var checks = 0, failures = 0
        func check(_ condition: Bool, _ what: String) {
            checks += 1
            if !condition { print("FAIL", what); failures += 1 }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CostFixture.self]
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        func date(_ t: Double) -> Date { Date(timeIntervalSince1970: t) }
        func bucket(_ start: Int, _ end: Int, _ amount: String, _ currency: String = "usd") -> String {
            let result = amount.isEmpty ? "" : """
            {"object":"organization.costs.result","amount":{"value":\(amount),"currency":"\(currency)"},"list_amount":{"value":999,"currency":"usd"}}
            """
            return """
            {"object":"bucket","start_time":\(start),"end_time":\(end),"results":[\(result)]}
            """
        }
        func page(_ rows: [String], _ cursor: String? = nil, more: Bool? = nil) -> String {
            let token = cursor.map { "\"" + $0 + "\"" } ?? "null"
            return """
            {"object":"page","data":[\(rows.joined(separator: ","))],"has_more":\(more ?? (cursor != nil)),"next_page":\(token)}
            """
        }
        func query(_ pages: [String], status: Int = 200, start: Double = 100, end: Double = 200) async -> Decimal? {
            CostFixture.pages = pages.map { (status, $0) }
            CostFixture.requests = []
            return try? await OpenAICosts.total(key: "offline-placeholder", from: date(start), to: date(end), using: session)
        }
        let a = bucket(100, 150, "0.100001"), b = bucket(150, 200, "0.200002", "USD")
        check(await query([page([a], "p+/=="), page([b])]) == Decimal(string: "0.300003"), "exact paged net sum")
        check(CostFixture.requests.count == 2, "two requests")
        check(CostFixture.requests.last?.url?.absoluteString.contains("%2B") == true, "cursor plus encoded")
        check(await query([page([a])]) == nil, "short final page")
        check(await query([page([b])]) == nil, "missing initial bucket")
        check(await query([page([])]) == nil, "empty response without coverage")
        check(await query([page([a], "more"), page([a, b])]) == nil, "repeated bucket")
        check(await query([page([a, bucket(151, 200, "0")])]) == nil, "gap")
        check(await query([page([a, bucket(149, 200, "0")])]) == nil, "overlap")
        check(await query([page([bucket(99, 200, "1")])]) == nil, "outside anchor")
        check(await query([page([bucket(100, 200, "")])]) == 0, "valid empty bucket")
        check(await query([page([a], more: true)]) == nil, "missing cursor")
        check(await query([page([a], "x"), page([b], "x")]) == nil, "cursor cycle")
        check(await query([page([a, b], "x", more: false)]) == nil, "contradictory cursor")
        check(await query([page([a, bucket(150, 200, "-0.001")])]) == Decimal(string: "0.099001"), "adjustment")
        check(await query([page([bucket(100, 200, "1", "eur")])]) == nil, "foreign currency")
        check(await query([page([a], "x"), "{"]) == nil, "truncated second page")
        check(await query([page([bucket(101, 200, "0.004")])], start: 100.2, end: 200.9) == Decimal(string: "0.004"), "fraction")
        check(CostFixture.requests.first?.url?.absoluteString.contains("start_time=101") == true, "no pre-anchor second")
        for status in [206, 301, 401, 403, 429, 500] {
            check(await query([page([a, b])], status: status) == nil, "HTTP \(status)")
        }
        let now = date(200)
        var grant = CreditGrant(start: date(100), expiry: date(300), amount: 80)
        check(grant.summary(at: date(99)).contains("生效"), "future grant")
        grant.checked = CreditReading(amount: 50, date: now)
        grant.costs = CreditReading(amount: 20, date: date(199))
        check(grant.estimatedRemaining == nil, "stale costs before anchor")
        check(usd(Decimal(string: "0.004")!) != usd(0), "subcent display")
        var ledger = CreditLedger()
        grant.checked = CreditReading(amount: 0, date: grant.expiry)
        check((try? ledger.record(grant, now: date(400))) == nil, "expiry excluded")
        print("\(checks) checks, \(failures) failures")
        return failures
    }
}
