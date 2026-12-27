import Foundation
import Security
import WidgetKit
import Combine

struct CreditCredential {
    let key: String
    let connection: UUID?
}

private enum AdminCredential {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "CodexQuotaClock") + ".openai-costs",
         kSecAttrAccount as String: "organization-admin"]
    }
    static func read() throws -> CreditCredential {
        var find = query
        find[kSecReturnData as String] = true
        find[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(find as CFDictionary, &item)
        guard status == errSecSuccess, let fields = item as? [String: Any],
              let data = fields[kSecValueData as String] as? Data,
              let token = String(data: data, encoding: .utf8), !token.isEmpty else {
            throw CreditError("无法从钥匙串读取 Admin API Key。请解锁钥匙串或重新连接。")
        }
        let tag = fields[kSecAttrGeneric as String] as? Data
        let connection = tag.flatMap { String(data: $0, encoding: .utf8) }.flatMap(UUID.init(uuidString:))
        return CreditCredential(key: token, connection: connection)
    }
    static func save(_ key: String, connection: UUID) throws {
        let value = [kSecValueData as String: Data(key.utf8),
                     kSecAttrGeneric as String: Data(connection.uuidString.utf8)]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(value) { _, new in new }
            item[kSecAttrLabel as String] = "Codex 额度时钟 · OpenAI API 费用"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CreditError("无法把密钥保存到本机钥匙串。") }
    }
    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CreditError("无法从本机钥匙串移除密钥。")
        }
    }
}

private final class NoCostRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum OpenAICosts {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 25
        return URLSession(configuration: config, delegate: NoCostRedirects(), delegateQueue: nil)
    }()
    private struct Page: Decodable {
        struct Bucket: Decodable {
            struct Result: Decodable {
                struct Amount: Decodable { let value: Decimal; let currency: String }
                let amount: Amount
            }
            let start_time, end_time: Int
            let results: [Result]
        }
        let data: [Bucket]
        let has_more: Bool
        let next_page: String?
    }

    static func total(key: String, from start: Date, to end: Date, using transport: URLSession? = nil) async throws -> Decimal {
        guard let lower = Int(exactly: start.timeIntervalSince1970.rounded(.up)),
              let upper = Int(exactly: end.timeIntervalSince1970.rounded(.down)), lower < upper else {
            throw CreditError("当前时段不足一秒。")
        }
        let range = [URLQueryItem(name: "start_time", value: String(lower)),
                     URLQueryItem(name: "end_time", value: String(upper)),
                     URLQueryItem(name: "bucket_width", value: "1d"),
                     URLQueryItem(name: "limit", value: "180")]
        var sum: Decimal = 0
        var covered = lower
        let incomplete = CreditError("组织费用时段不完整，请重试。")
        var cursor: String?
        var cursors = Set<String>()
        repeat {
            try Task.checkCancellation()
            var url = URLComponents(string: "https://api.openai.com/v1/organization/costs")!
            url.queryItems = range + (cursor.map { [URLQueryItem(name: "page", value: $0)] } ?? [])
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            var request = URLRequest(url: url.url!)
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            let (data, response) = try await (transport ?? session).data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw CreditError("费用接口没有返回 HTTP 响应。") }
            switch http.statusCode {
            case 200: break
            case 401, 403: throw CreditError("此密钥无法读取组织费用。请使用领取赠额组织的 Admin API Key，并检查读取权限。")
            case 429: throw CreditError("费用接口暂时限流，请稍后刷新。")
            default: throw CreditError("费用接口暂时不可用（HTTP \(http.statusCode)）。")
            }
            guard let page = try? JSONDecoder().decode(Page.self, from: data) else {
                throw CreditError("无法识别组织费用数据。")
            }
            guard !page.data.isEmpty, page.data.count <= 180 else { throw incomplete }
            for bucket in page.data.sorted(by: { $0.start_time < $1.start_time }) {
                // Never prorate daily buckets over an uncovered or overlapping period.
                guard bucket.start_time == covered, bucket.end_time > covered, bucket.end_time <= upper,
                      Double(bucket.end_time) - Double(covered) <= 86400 else { throw incomplete }
                covered = bucket.end_time
                for result in bucket.results {
                    guard result.amount.currency.lowercased() == "usd" else {
                        throw CreditError("费用接口返回了其他币种，无法与美元赠额相减。")
                    }
                    var value = result.amount.value, next = Decimal()
                    guard !value.isNaN, NSDecimalAdd(&next, &sum, &value, .plain) == .noError else {
                        throw CreditError("组织费用金额无效。")
                    }
                    sum = next
                }
            }
            if page.has_more {
                guard covered < upper, let next = page.next_page,
                      !next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      cursors.count < 128, cursors.insert(next).inserted else {
                    throw CreditError("费用接口的分页数据不完整。")
                }
                cursor = next
            } else {
                guard covered == upper, page.next_page == nil else { throw incomplete }
                cursor = nil
            }
        } while cursor != nil
        return sum
    }
}

@MainActor
struct CreditServices {
    var now: () -> Date
    var read: () throws -> CreditCredential
    var install: (String, UUID) throws -> Void
    var remove: () throws -> Void
    var save: (CreditLedger) throws -> Void
    var costs: (String, Date, Date) async throws -> Decimal
    var setConnected: (Bool) -> Void

    static let local = CreditServices(now: Date.init, read: AdminCredential.read,
        install: AdminCredential.save, remove: AdminCredential.remove, save: { try $0.save() },
        costs: { try await OpenAICosts.total(key: $0, from: $1, to: $2) },
        setConnected: { value in
            if value { UserDefaults.standard.set(true, forKey: "apiCostKeyInstalled") }
            else { UserDefaults.standard.removeObject(forKey: "apiCostKeyInstalled") }
        })
}

@MainActor
final class APICreditStore: ObservableObject {
    @Published private(set) var ledger = CreditLedger()
    @Published private(set) var connected = false
    @Published private(set) var syncing = false
    @Published private(set) var problem: String?
    private var timer: Timer?
    private var request: Task<Void, Never>?
    private var verification: UUID?
    private var lastAttempt = Date.distantPast
    private let interval: TimeInterval = 30 * 60
    private var canWrite = true
    private var services = CreditServices.local
    private var automatic = true

    init(ledger fixture: CreditLedger? = nil) {
        if let fixture {
            ledger = fixture
            automatic = false
            canWrite = false
            return
        }
        connected = UserDefaults.standard.bool(forKey: "apiCostKeyInstalled")
        do { ledger = try CreditLedger.load() }
        catch {
            canWrite = false
            problem = "无法读取本机的 API 赠额记录。重新打开应用可重试。"
        }
    }

    #if OFFLINE_PREVIEW
    init(offline ledger: CreditLedger, connected: Bool, services: CreditServices) {
        self.services = services
        self.ledger = ledger
        self.connected = connected
        automatic = false
    }

    func finishOfflineRefresh() async { await request?.value }
    #endif

    func start() {
        timer?.invalidate()
        guard connected, canWrite, boundGrant(at: services.now()) != nil else { return }
        refresh()
        guard automatic else { return }
        let poll = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        let now = services.now()
        if let current = ledger.display(at: now), current.active(at: now), let last = current.costs?.date {
            poll.fireDate = max(now.addingTimeInterval(1), max(last, lastAttempt).addingTimeInterval(interval))
        }
        poll.tolerance = 30
        timer = poll
    }

    private func persist(_ next: CreditLedger) throws {
        guard canWrite else { throw CreditError("本机赠额记录暂时无法读取。") }
        try services.save(next)
        ledger = next
        #if !LOCAL_BUILD
        if automatic { WidgetCenter.shared.reloadTimelines(ofKind: apiCreditWidgetKind) }
        #endif
    }
    private func cancelRequest() {
        request?.cancel()
        request = nil
        syncing = false
        lastAttempt = .distantPast
    }

    func saveGrant(_ entry: CreditGrant, retaining selected: CreditLink? = nil) throws {
        var next = ledger
        try next.record(entry, now: services.now(), retaining: selected)
        try persist(next)
        verification = nil
        cancelRequest()
        problem = nil
        start()
    }

    private func activeGrant(at date: Date) -> CreditGrant? {
        let active = ledger.grants.filter { $0.active(at: date) }
        guard active.count == 1, let grant = active.first, grant.anchor <= date,
              grant.visible(at: date).checked == grant.checked,
              ledger.grants.filter({ $0.id == grant.id }).count == 1 else { return nil }
        return grant
    }

    func boundGrant(at date: Date) -> CreditGrant? {
        guard connected, let active = activeGrant(at: date), ledger.link?.grantID == active.id else { return nil }
        return ledger.scoped(active)
    }

    private func validate(_ selected: CreditGrant, at now: Date) throws -> CreditGrant {
        guard canWrite, let current = activeGrant(at: now),
              current.id == selected.id, current.start == selected.start, current.expiry == selected.expiry,
              current.amount == selected.amount, current.checked == selected.checked else {
            throw CreditError("账期或核对余额已变化，请重新选择。")
        }
        return current
    }

    // The caller must supply the grant shown and explicitly confirmed in the sheet.
    // nil reuses the saved credential, including one without a pre-migration tag.
    func connect(_ rawKey: String?, to selected: CreditGrant) async throws {
        let now = services.now()
        verification = nil
        let grant = try validate(selected, at: now)
        let end = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        guard grant.costStart < end else { throw CreditError("本期费用时段不足一秒，请稍后连接。") }
        let key: String
        if let rawKey {
            key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            guard connected else { throw CreditError("请填写 Admin API Key。") }
            key = try services.read().key
        }
        guard !key.isEmpty, !key.contains(where: \.isWhitespace) else { throw CreditError("请填写有效的 Admin API Key。") }
        let ticket = UUID()
        verification = ticket
        defer { if verification == ticket { verification = nil } }
        // Only the selected period's ordinary cost query. Never probe an unrelated interval.
        let amount = try await services.costs(key, grant.costStart, end)
        try Task.checkCancellation()
        guard verification == ticket else { throw CancellationError() }
        let commit = services.now()
        _ = try validate(selected, at: commit)
        guard end <= commit else { throw CreditError("本机时间已变化，请重试。") }

        // Durably pause the old binding before changing the separate credential store.
        // An interruption between writes leaves no permission to resume estimates.
        let previous = ledger
        var pending = previous
        pending.detach()
        pending.archiveCosts(for: grant.id)
        try persist(pending)
        cancelRequest()
        timer?.invalidate()
        let link = CreditLink(id: UUID(), grantID: grant.id)
        do {
            try services.install(key, link.id)
        } catch {
            do {
                try persist(previous)
                start()
            } catch {
                problem = "原连接已暂停，请重新选择账期。"
            }
            throw error
        }
        connected = true
        services.setConnected(true)
        var next = pending
        next.link = link
        if let index = next.grants.firstIndex(where: { $0.id == grant.id }) {
            next.grants[index].costs = CreditReading(amount: amount, date: end, from: grant.costStart, connection: link.id)
        }
        do {
            let completed = services.now()
            _ = try validate(selected, at: completed)
            guard end <= completed else { throw CreditError("本机时间已变化。") }
            try persist(next)
        } catch {
            problem = "密钥已保存，费用同步已暂停。请重新选择账期。"
            throw CreditError("密钥已保存，请重新连接本期。")
        }
        problem = nil
        start()
    }

    func disconnect() throws {
        guard automatic || canWrite else { throw CreditError("赠额记录不可用。") }
        verification = nil
        if canWrite, ledger.link != nil {
            var next = ledger
            next.detach()
            do { try persist(next) }
            catch { throw CreditError("账本写入失败，连接尚未断开。") }
        }
        cancelRequest()
        timer?.invalidate()
        timer = nil
        do { try services.remove() }
        catch {
            problem = "同步已暂停，钥匙串中的密钥尚未移除。"
            throw error
        }
        connected = false
        services.setConnected(false)
        if canWrite { problem = nil }
    }

    private func saveCosts(_ amount: Decimal, through end: Date, for grant: CreditGrant, link: CreditLink) throws {
        let now = services.now()
        guard ledger.link == link, boundGrant(at: now)?.id == grant.id, grant.costStart < end, end <= now,
              let index = ledger.grants.firstIndex(where: { $0.id == grant.id }),
              ledger.grants[index].checked == grant.checked, ledger.grants[index].start == grant.start,
              ledger.grants[index].expiry == grant.expiry, ledger.grants[index].amount == grant.amount else { return }
        var next = ledger
        next.grants[index].costs = CreditReading(amount: amount, date: end, from: grant.costStart, connection: link.id)
        try persist(next)
    }

    func refresh(force: Bool = false) {
        let now = services.now()
        guard canWrite, request == nil, let link = ledger.link, let grant = boundGrant(at: now) else { return }
        let end = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        guard end > grant.costStart else { return }
        if !force {
            let age = now.timeIntervalSince(lastAttempt)
            guard age < 0 || age >= interval - 5 else { return }
            if let costs = grant.visible(at: now).costs, now.timeIntervalSince(costs.date) < interval - 5 { return }
        }
        lastAttempt = now
        timer?.fireDate = now.addingTimeInterval(interval)
        syncing = true
        request = Task {
            defer { if !Task.isCancelled { syncing = false; request = nil } }
            do {
                try Task.checkCancellation()
                let stored = try services.read()
                guard stored.connection == link.id else {
                    var paused = ledger
                    paused.detach()
                    try persist(paused)
                    timer?.invalidate()
                    throw CreditError("本机连接已变化，请重新选择账期。")
                }
                let amount = try await services.costs(stored.key, grant.costStart, end)
                try Task.checkCancellation()
                try saveCosts(amount, through: end, for: grant, link: link)
                problem = nil
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}
