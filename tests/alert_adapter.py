"""Build real macOS notification requests with an in-memory delivery endpoint."""
import os
from pathlib import Path
import platform
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
adapter = (root / "QuotaAlerts.swift").read_text()
# Only the service boundary is replaced, in a temporary copy. Keep native
# authorization enums and the real UNMutableNotificationContent / UNNotificationRequest.
lookup = "UNUserNotificationCenter.current()"
if adapter.count(lookup) != 2:
    raise SystemExit("Review the notification endpoint before running the fixture")
adapter = adapter.replace(lookup, "Recorder.shared")
assert "UNUserNotificationCenter.current" not in adapter
harness = r"""
private final class Recorder {
    struct Settings { let authorizationStatus: UNAuthorizationStatus }
    static let shared = Recorder()
    weak var delegate: UNUserNotificationCenterDelegate?
    var status: UNAuthorizationStatus = .notDetermined
    var accept = false
    var failed = false
    var prompts = 0
    var requested = [UNNotificationRequest]()
    func getNotificationSettings(_ callback: @escaping (Settings) -> Void) {
        let response = Settings(authorizationStatus:status)
        DispatchQueue.global().async { callback(response) }
    }
    func requestAuthorization(options: UNAuthorizationOptions, completionHandler: @escaping (Bool,Error?) -> Void) {
        precondition(options == [.alert])
        prompts += 1
        completionHandler(accept,failed ? CocoaError(.fileReadUnknown) : nil)
    }
    func add(_ request: UNNotificationRequest, withCompletionHandler callback: @escaping (Error?) -> Void) {
        requested.append(request)
        callback(failed ? CocoaError(.fileWriteUnknown) : nil)
    }
}

private let output = Recorder.shared
private let native = LocalQuotaNotifications()
func waitFor(_ condition: () -> Bool) {
    let end = Date().addingTimeInterval(3)
    while !condition() && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.005)) }
    precondition(condition())
}
func check(_ request: Bool, _ expected: QuotaAlertAccess, _ count: Int) {
    var reply: QuotaAlertAccess?
    native.check(request) { precondition(Thread.isMainThread); reply = $0 }
    waitFor { reply != nil }
    precondition(reply == expected && output.prompts == count && output.delegate === native)
}
check(false,.unknown,0)
check(true,.denied,1)
output.accept = true
check(true,.allowed,2)
output.failed = true
check(true,.unavailable,3)
output.failed = false
output.status = .denied
check(true,.denied,3)
output.status = .authorized
check(false,.allowed,3)
output.status = .provisional
check(true,.allowed,3)
let when = Date(timeIntervalSince1970:1800000000)
let first = QuotaAlert(minutes:10080,kind:.low,used:100,reset:when)
let second = QuotaAlert(minutes:300,kind:.recovered,used:5,reset:when)
let third = QuotaAlert(minutes:10080,kind:.renewed,used:3,reset:when)
for events in [[first],[first,second],[second],[third,second]] {
    var result: Bool?
    output.failed = events == [second]
    let message = QuotaAlert.Message(events)!
    native.send(message) { precondition(Thread.isMainThread); result = $0 }
    waitFor { result != nil }
    precondition(result == !output.failed)
    let request = output.requested.last!
    precondition(request.trigger == nil && request.content.sound == nil && request.content.badge == nil)
    precondition(request.content.userInfo.isEmpty && request.content.attachments.isEmpty)
    precondition(request.content.title == message.title && request.content.body == message.body)
}
precondition(Set(output.requested.map(\.identifier)).count == 4)
precondition(output.requested[3].content.title == "周额度已重置，剩余 97%")
precondition(output.requested[1].content.title == "周额度已用尽")
precondition(output.requested[1].content.body == "5 小时额度已恢复，剩余 95%")
print("Native request objects: 7 permission scenarios, 4 requests, 0 system prompts or deliveries")
"""
with tempfile.TemporaryDirectory() as d:
    work = Path(d)
    env = dict(os.environ, HOME=d, CODEX_HOME=d, SWIFT_MODULECACHE_PATH=str(work/"modules"),
               CLANG_MODULE_CACHE_PATH=str(work/"modules"))
    (work/"main.swift").write_text(adapter + "\n" + harness)
    cmd = ["xcrun", "swiftc", "-target", platform.machine()+"-apple-macos14.0",
           root/"Shared.swift", "main.swift", "-o", "inspect"]
    subprocess.run(cmd, cwd=work, env=env, check=True)
    subprocess.run([work/"inspect"], cwd=work, env=env, check=True)
