import Foundation

// Only for the app's short-lived control commands. Inherited standard streams
// are closed, so a grandchild cannot keep the caller waiting for a pipe EOF.
enum ServiceCommand {
    static func status(_ tool: String, _ args: [String], timeout: TimeInterval) throws -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = args
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in finished.signal() }
        do { try task.run() }
        catch { throw QuotaError("无法启动后台管理工具") }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            if task.isRunning {
                task.terminate()
                if finished.wait(timeout: .now() + 0.25) == .timedOut, task.isRunning {
                    Darwin.kill(task.processIdentifier, SIGKILL)
                    _ = finished.wait(timeout: .now() + 0.25)
                }
            }
            throw QuotaError("后台响应超时")
        }
        guard task.terminationReason == .exit else { throw QuotaError("后台操作中断") }
        return task.terminationStatus
    }

    static func loaded(_ code: Int32) throws -> Bool {
        switch code {
        case 0: return true
        case 113: return false   // launchctl print: service not found in domain
        default: throw QuotaError("无法确认后台状态")
        }
    }

    static func checkSave(_ code: Int32) throws {
        switch code {
        case 0: return
        case 34: throw SettingsFailure.conflict
        case 35: throw QuotaError("后台响应超时")
        case 36: throw QuotaError("保护设置无法读取")
        default: throw QuotaError("后台设置未完成")
        }
    }
}
