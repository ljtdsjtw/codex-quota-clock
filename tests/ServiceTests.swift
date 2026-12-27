import Foundation

enum ServiceTests {
    static func run() throws {
        var checks = 0
        func check(_ value: Bool, line: Int = #line) {
            precondition(value, "ServiceTests.swift line \(line)")
            checks += 1
        }
        func failure(_ body: () throws -> Void) -> String {
            do { try body(); return "" } catch { return error.localizedDescription }
        }
        check(try ServiceCommand.loaded(0))
        check(try !ServiceCommand.loaded(113))
        for code: Int32 in [1, 112, -9] {
            check(failure { _ = try ServiceCommand.loaded(code) } == "无法确认后台状态")
        }
        try ServiceCommand.checkSave(0)
        do {
            try ServiceCommand.checkSave(34)
            check(false)
        } catch {
            check(SettingsFailure(error) == .conflict)
        }
        check(SettingsFailure(QuotaError("设置已变化")) == .unavailable("设置已变化"))
        for (code, text): (Int32, String) in [(34, "设置已变化"), (35, "后台响应超时"), (36, "保护设置无法读取"), (1, "后台设置未完成")] {
            check(failure { try ServiceCommand.checkSave(code) }.hasPrefix(text))
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("ServiceTest-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        check(failure { _ = try ServiceCommand.status(temp.path + "/absent", [], timeout: 1) } == "无法启动后台管理工具")
        // Only synthetic local commands. Never invoke launchctl or quota_guard.
        check(try ServiceCommand.status("/usr/bin/true", [], timeout: 2) == 0)
        check(try ServiceCommand.status("/bin/sh", ["-c", "exit 113"], timeout: 2) == 113)
        check(try ServiceCommand.status("/usr/bin/python3", ["-IB", "-c",
                  "import sys; sys.stderr.write('x'*4_000_000)"], timeout: 5) == 0)
        let pidFile = temp.appendingPathComponent("child.pid")
        let start = ProcessInfo.processInfo.systemUptime
        let error = failure {
            _ = try ServiceCommand.status("/bin/sh", ["-c",
                    "trap '' TERM; echo $$ > \"$1\"; exec /bin/sleep 8", "fixture", pidFile.path], timeout: 0.65)
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        check(error == "后台响应超时")
        check(elapsed >= 0.60 && elapsed < 2)
        let pid = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = Int32(pid), id > 1 { check(Darwin.kill(id, 0) == -1 && errno == ESRCH) }
        else { preconditionFailure("missing fixture PID") }
        check(try ServiceCommand.status("/usr/bin/true", [], timeout: 2) == 0)
        print("\(checks) helper checks passed, stalled child reaped in \(String(format: "%.2f", elapsed)) s")
    }
}
