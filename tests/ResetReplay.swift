import AppKit
import SwiftUI

@main @MainActor
enum ResetReplay {
    static var dest: URL { URL(fileURLWithPath:CommandLine.arguments[1]) }
    static let time = Date(timeIntervalSince1970:1_800_000_000)
    static let secret = "do-not-emit-grant"
    static let owner = WeekHistory.key("sample")!
    static var cases = 0

    static func check(_ value: Bool, line: Int = #line) {
        precondition(value, "ResetReplay line \(line)")
        cases += 1
    }
    static func decode<T:Decodable>(_ data: Any, _ type:T.Type) throws -> T {
        try JSONDecoder().decode(type, from:JSONSerialization.data(withJSONObject:data))
    }
    static func row(_ id:String, _ expires: Any, _ granted:Int = 1_799_900_000) -> [String:Any] {
        ["grantedAt":granted,"expiresAt":expires,"status":"available","id":id,"resetType":"codexRateLimits",
         "title":secret,"description":secret]
    }
    static func inventory(_ n:Int, _ rows:[Any], account:String = "sample") throws -> ResetInventory {
        try decode(["accountId":account,"rateLimitResetCredits":["availableCount":n,"credits":rows]],ResetInventory.self)
    }
    static func dates() throws {
        let first = row("a",1_800_000_001)
        let next = row("b",1_800_000_002)
        let long = row("c",NSNull())
        let scope = ResetScope(owner:owner,login:nil,count:3)
        for items in [[first,next,long],[first,long,next],[next,first,long],
                      [next,long,first],[long,first,next],[long,next,first]] {
            let reply = try inventory(3,items)
            let available = scope.dates(reply, at:time)!
            check(available.count == 3 && available.map(\.expires) == [time+1,time+2,nil])
            check(reply.available(at:time+1).count == 2)
            check(reply.available(at:time+2).count == 1)
            check(reply.available(at:time-200_000).isEmpty)
        }
        check(try scope.dates(inventory(3,[first],account:"other"),at:time) == nil)
        check(try scope.dates(inventory(4,[first]),at:time) == nil)
        check(try scope.dates(inventory(3,[first]),at:time)?.count == 1)
        check(try scope.dates(inventory(3,[]),at:time)?.count == 0)
        check(try scope.dates(inventory(3,[first,first,long]),at:time)?.count == 1)
        check(try inventory(1,[first,long]).available(at:time).isEmpty)
        check(try inventory(0,[first]).available(at:time).isEmpty)
        check(try inventory(1,["malformed"]).available(at:time).isEmpty)
        var missing = first
        missing.removeValue(forKey:"expiresAt")
        check(try inventory(1,[missing]).available(at:time).isEmpty)
        for (name, value) in [("status","redeeming"),("status","redeemed"),("status","unknown"),
                              ("resetType","unknown"),("id"," "),("id","")] {
            var invalid = first
            invalid[name] = value
            check(try inventory(1,[invalid]).available(at:time).isEmpty)
        }
        for bad in [-1,0,1_799_899_999,1_800_000_000,1_800_000_002_000,Int.max] {
            check(try inventory(1,[row("d",bad)]).available(at:time).isEmpty)
        }
        for status in ["available","redeeming","redeemed","unknown"] {
            for kind in ["codexRateLimits","unknown"] {
                for grant in [-1,0,1,1_799_999_999,1_800_000_000,1_800_000_001] {
                    for expiry:Any in [NSNull(),-1,0,1,1_799_999_999,1_800_000_000,1_800_000_001,1_800_000_002_000] {
                        var r = row("a",expiry,grant)
                        r["status"] = status
                        r["resetType"] = kind
                        let ok = status == "available" && kind == "codexRateLimits" && (1...1_800_000_000).contains(grant)
                            && (expiry is NSNull || expiry as? Int == 1_800_000_001)
                        check(try inventory(1,[r]).available(at:time).count == (ok ? 1 : 0))
                    }
                }
            }
        }
    }

    static func cache(_ sample:Snapshot) async throws {
        let archive = QuotaArchive()
        let mark = AuthStamp.current()!
        let d = Date()-10
        var sample = sample
        let model = Model()
        for (index,n) in [3,0,-1,7].enumerated() {
            let date = d+Double(index)
            sample.rateLimitResetCredits = try decode(["availableCount":n, "credits":[row(secret, NSNull())]],SavedResets.self)
            let publication = archive.publish(sample,at:date,fromGuard:index % 2 == 0)
            check(!publication.superseded && publication.problem == nil)
            let data = try Data(contentsOf:WidgetData.sharedFile("week.json"))
            check(!String(decoding:data,as:UTF8.self).contains(secret))
            check(WidgetData.load()?.savedResets?.availableCount == (n < 0 ? nil : Int64(n)))
            await withCheckedContinuation { continuation in
                model.restoreTestCache { continuation.resume() }
            }
            check(model.resetScope?.count == (n < 0 ? nil : Int64(n)))
            check(model.snapshot?.restoredOwner == owner && model.snapshot?.loginMark == mark.mark)
            check(model.snapshot?.accountId == nil)
        }
        let tag = model.resetScope!
        model.problem = "offline fixture"
        check(model.resetScope == nil)
        model.problem = nil
        model.now = model.updated!.addingTimeInterval(1800)
        check(model.resetScope == nil)
        model.now = model.updated!.addingTimeInterval(-1)
        check(model.resetScope == nil)
        model.now = model.updated!
        check(model.resetScope == tag)
        let legacy = WidgetData(week:sample.week, synced:d, monthly:1)
        check(try JSONDecoder().decode(WidgetData.self,from:JSONEncoder().encode(legacy)).savedResets == nil)
        model.snapshot = Snapshot(accountId:"",rateLimits:sample.rateLimits,rateLimitsByLimitId:nil,
                                  rateLimitResetCredits:sample.rateLimitResetCredits)
        check(model.resetScope == nil)
        model.snapshot = Snapshot(accountId:"other",rateLimits:sample.rateLimits,rateLimitsByLimitId:nil,
                                  rateLimitResetCredits:sample.rateLimitResetCredits)
        check(model.resetScope != tag)
        let encoded = try JSONEncoder().encode(sample)
        let json = String(decoding:encoded,as:UTF8.self)
        check(!json.contains(secret) && !json.contains("loginMark") && !json.contains("restoredOwner"))
    }

    static func rpc(_ peer:String) async throws {
        let root = URL(fileURLWithPath:peer).deletingLastPathComponent()
        let mode = root.appendingPathComponent("mode")
        let log = root.appendingPathComponent("calls")
        let login = AuthStamp.current()!.mark
        let scope = ResetScope(owner:owner,login:login,count:3)
        WidgetData.fixtureRoot = root
        let reader = Reader(executable:peer)
        var sample:Snapshot?
        for _ in 0..<360 {
            sample = try reader.read()
            check(sample?.rateLimitResetCredits?.availableCount == 3 && sample?.week?.usedPercent == 22)
        }
        reader.close()
        try await cache(sample!)
        let store = ResetLookup()
        let get: ResetLookup.Read = { login, token in
            try Reader.resetDetails(login:login,cancellation:token,executable:peer,timeout:4)
        }
        try "open".write(to:mode,atomically:true,encoding:.utf8)
        await store.load(ResetScope(owner:owner,login:login,count:0), read:get)
        check(store.phase == .loading)
        await store.load(scope,read:get)
        guard case .loaded(let rows, _) = store.phase else { fatalError("Details") }
        check(rows.count == 1)
        // The open popover must discard its rows at the first expiry. Cancelling
        // a long wait must not clear the next view or start another request.
        let pending = Task { await store.discardAtExpiry() }
        await Task.yield()
        pending.cancel()
        await pending.value
        guard case .loaded = store.phase else { fatalError("Cancelled deadline") }
        let end = Int(Date().timeIntervalSince1970) + 3
        let short = try inventory(3,[row("short",end,end-120)])
        await store.load(scope) { _,_ in short }
        if case let .loaded(items,_) = store.phase { check(items.count == 1) }
        else { fatalError("Missing deadline") }
        let limit = Task { await store.discardAtExpiry() }
        for _ in 0..<160 {
            if store.phase == .changed { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        check(store.phase == .changed && Date().timeIntervalSince1970 >= Double(end))
        limit.cancel()
        await limit.value
        let other = try inventory(3,[],account:"other")
        await store.load(scope) { _,_ in other }
        check(store.phase == .changed)
        await store.load(scope) { _,_ in throw ReadFailure.timeout }
        check(store.phase == .failed)
        try "cancel".write(to:mode,atomically:true,encoding:.utf8)
        let job = Task { await store.load(scope,read:get) }
        for _ in 0..<200 {
            if try String(contentsOf:log,encoding:.utf8).hasSuffix("cancel False\n") { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        check(try String(contentsOf:log,encoding:.utf8).hasSuffix("cancel False\n"))
        let started = ProcessInfo.processInfo.systemUptime
        job.cancel()
        await job.value
        check(store.phase == .loading && ProcessInfo.processInfo.systemUptime-started < 2)
        try "switch".write(to:mode,atomically:true,encoding:.utf8)
        await store.load(scope,read:get)
        check(store.phase == .failed && AuthStamp.current()?.mark != login)
        await store.load(scope,read:get)
        check(store.phase == .failed)
        let next = Model()
        await withCheckedContinuation { continuation in
            next.restoreTestCache { continuation.resume() }
        }
        check(next.snapshot == nil && next.resetScope == nil)
    }

    // SwiftUI creates some nodes lazily in response to an AX client. Walk
    // this process's own offscreen window, including non-AppKit children.
    nonisolated static func strings(_ node:AXUIElement, _ depth:Int = 0) -> [String] {
        guard depth < 28 else { return [] }
        func attribute(_ name:String) -> CFTypeRef? {
            var value:CFTypeRef?
            guard AXUIElementCopyAttributeValue(node,name as CFString,&value) == .success else { return nil }
            return value
        }
        let children = attribute(depth == 0 ? "AXWindows" : "AXChildren") as? [AXUIElement] ?? []
        let words = ["AXDescription","AXValue","AXTitle","AXValueDescription"].compactMap { attribute($0) as? String }
        return words + children.flatMap { strings($0,depth+1) }
    }

    static func show<V:View>(_ view:V, _ name:String, _ scheme:ColorScheme, crop:CGFloat? = nil) async throws -> [String] {
        let host = NSHostingView(rootView:view.environment(\.colorScheme,scheme)
            .environment(\.locale,Locale(identifier:"zh_CN")))
        host.appearance = NSAppearance(named:scheme == .dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        let window = NSWindow(contentRect:CGRect(origin:.zero,size:size),styleMask:.borderless,backing:.buffered,defer:false)
        window.appearance = host.appearance
        window.contentView = host
        host.frame = CGRect(origin:.zero,size:size)
        window.setFrameOrigin(NSPoint(x:-10000,y:-10000))
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for:.milliseconds(120))
        host.layoutSubtreeIfNeeded()
        let height = crop ?? size.height
        let rect = CGRect(x:0,y:host.isFlipped ? 0 : size.height-height,width:size.width,height:height)
        let rep = host.bitmapImageRepForCachingDisplay(in:rect)!
        host.cacheDisplay(in:rect,to:rep)
        let image = rep.representation(using:.png, properties:[:])!
        try image.write(to:dest.appendingPathComponent(name+".png"))
        guard AXIsProcessTrusted() else { return [] }
        let words = await Task.detached { strings(AXUIElementCreateApplication(getpid())) }.value
        if words.isEmpty { fatalError("Empty accessibility tree") }
        return words
    }
    static func previews() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let model = Model()
        model.now=time
        model.updated=time
        model.onAC=false
        let credits=APICreditStore(ledger:CreditLedger())
        let panel=Panel(model:model,apiCredits:credits,showMenuBarQuota:.constant(false),showDesktopFee:.constant(true))
        let window:[String:Any] = ["usedPercent":22,"windowDurationMins":10080,"resetsAt":1_800_302_400]
        let base:[String:Any] = ["accountId":"sample","rateLimits":["primary":window]]
        for (suffix,scheme) in [("",ColorScheme.light),("-dark",.dark)] {
            for count in [-1,0,2,Int.max] {
                var body=base
                if count >= 0 { body["rateLimitResetCredits"]=["availableCount":count] }
                model.snapshot=try decode(body,Snapshot.self)
                let file = (count==2 ? "resets" : "count-\(count)")+suffix
                let words=try await show(panel,file,scheme,crop:240)
                guard AXIsProcessTrusted() else { continue }
                check(words.contains(where:{$0.contains("已存")}) == (count >= 0))
                if count >= 0 { check(words.contains("已存 \(count) 次重置")) }
            }
            // Keep the example dates ahead of the popover's real expiry timer
            // when this replay runs in a later calendar year.
            let calendar = Calendar(identifier:.gregorian)
            let shift = max(0,calendar.component(.year,from:Date())+1-2027)
            func future(_ seconds:Int) -> Int {
                let date = Date(timeIntervalSince1970:Double(seconds))
                return Int(calendar.date(byAdding:.year,value:shift,to:date)!.timeIntervalSince1970)
            }
            let reference = calendar.date(byAdding:.year,value:shift,to:time)!
            let rows = [row("b",future(1_802_419_200),future(1_799_827_200)),
                        row("a",future(1_801_123_200),future(1_799_308_800))]
            for n in [2,4] {
                let scope=ResetScope(owner:owner,login:nil,count:Int64(n))
                let dates=try scope.dates(inventory(n,rows),at:reference)!
                let detail=ResetList(scope:scope,phase:.loaded(dates,Date()),refresh:{},retry:{})
                    .background(QuotaPalette(scheme:scheme).surface,in:RoundedRectangle(cornerRadius:14))
                    .padding(12).background(Color(nsColor:.windowBackgroundColor))
                let words=try await show(detail,(n==2 ? "dates" : "partial")+suffix,scheme)
                guard AXIsProcessTrusted() else { continue }
                let spoken=words.filter { $0.contains("获得时间 ") && $0.contains("到期时间 ") }
                check(spoken.count == 2 && spoken[0].contains("/01/28") && spoken[1].contains("/02/12"))
                check(words.contains(where:{$0.contains("已返回 2 条时间明细")}) == (n>2))
            }
        }
        if AXIsProcessTrusted() {
            print("PASS 12 light and dark native views, count presence, exact accessibility labels and paired dates")
        } else {
            print("Rendered 12 native views. Accessibility inspection skipped without existing permission.")
        }
    }

    static func main() async throws {
        signal(SIGPIPE,SIG_IGN)
        if CommandLine.arguments.dropFirst().first == "--quota-json" {
            exit(QuotaReport.run(CommandLine.arguments.dropFirst(), read:{ fatalError("no live reads") }))
        }
        try dates()
        try await rpc(CommandLine.arguments[2])
        print("PASS \(cases) reset checks for detail dates, count, privacy, cache, cancellation and account transitions")
        try await previews()
    }
}
