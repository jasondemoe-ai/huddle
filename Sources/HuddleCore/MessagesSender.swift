import Foundation

public enum SendError: Error, LocalizedError, Equatable {
    case automationDenied
    case noAccount(Service)
    case messagesNotReady
    case timedOut
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .automationDenied:
            return "macOS hasn't allowed Huddle to control Messages. Open System Settings → Privacy & Security → Automation and turn on Messages under Huddle."
        case .noAccount(.iMessage):
            return "Messages isn't signed in to iMessage on this Mac."
        case .noAccount:
            return "This Mac can't send green-bubble texts. On your iPhone: Settings → Apps → Messages → Text Message Forwarding → turn on this Mac."
        case .messagesNotReady:
            return "Messages didn't respond. Open Messages and try again."
        case .timedOut:
            return "Messages took too long to respond."
        case .failed(let m):
            return m
        }
    }
}

public struct MessagesAccount: Equatable {
    public let service: String
    public let enabled: Bool
    public let status: String
}

/// Sends through the Messages app on this Mac (your own number), using AppleScript.
public enum MessagesSender {
    static let sendScript = """
    on run argv
        set theMessage to item 1 of argv
        set thePhone to item 2 of argv
        set theType to item 3 of argv
        tell application "Messages"
            if theType is "SMS" then
                set theAccount to first account whose service type is SMS and enabled is true
            else if theType is "RCS" then
                set theAccount to first account whose service type is RCS and enabled is true
            else
                set theAccount to first account whose service type is iMessage and enabled is true
            end if
            send theMessage to participant thePhone of theAccount
        end tell
    end run
    """

    static let accountsScript = """
    tell application "Messages"
        set out to ""
        repeat with a in accounts
            try
                set out to out & ((service type of a) as text) & "|" & ((enabled of a) as text) & "|" & ((connection status of a) as text) & linefeed
            end try
        end repeat
        return out
    end tell
    """

    public static func send(_ text: String, to phone: String, via service: Service) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SendError.failed("The message is empty.") }
        guard let number = Phone.normalize(phone) else { throw SendError.failed("\(phone) isn't a valid phone number.") }
        let result = try await runOSA(sendScript, args: [trimmed, number, service.rawValue], timeout: 45)
        if result.status != 0 { throw classify(result.stderr, service: service) }
    }

    public static func accounts() async throws -> [MessagesAccount] {
        let result = try await runOSA(accountsScript, args: [], timeout: 20)
        if result.status != 0 { throw classify(result.stderr, service: .iMessage) }
        return result.stdout.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map { String($0) }
            guard parts.count >= 3 else { return nil }
            return MessagesAccount(service: parts[0], enabled: parts[1] == "true", status: parts[2])
        }
    }

    static func classify(_ stderr: String, service: Service) -> SendError {
        let s = stderr.lowercased()
        if s.contains("-1743") || s.contains("not authorized") || s.contains("not allowed to send apple events") { return .automationDenied }
        // Only a missing *account* means this Mac can't use that service. A bare -1728 ("can't get …")
        // also happens when Messages is still waking up — that's a hiccup, not a reason to go green.
        if (s.contains("can’t get") || s.contains("can't get")) && s.contains("account") {
            return .noAccount(service)
        }
        if s.contains("-600") || s.contains("isn’t running") || s.contains("isn't running") || s.contains("-609") { return .messagesNotReady }
        let clean = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(clean.isEmpty ? "Messages reported an error." : clean)
    }

    struct OSAResult { let status: Int32; let stdout: String; let stderr: String }

    static func runOSA(_ script: String, args: [String], timeout: TimeInterval) async throws -> OSAResult {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<OSAResult, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-"] + args
            let input = Pipe(), out = Pipe(), err = Pipe()
            process.standardInput = input
            process.standardOutput = out
            process.standardError = err
            let lock = NSLock()
            var finished = false
            func finish(_ r: Result<OSAResult, Error>) {
                lock.lock(); defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                cont.resume(with: r)
            }
            process.terminationHandler = { p in
                let o = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                finish(.success(OSAResult(status: p.terminationStatus, stdout: o, stderr: e)))
            }
            do {
                try process.run()
                input.fileHandleForWriting.write(script.data(using: .utf8)!)
                try? input.fileHandleForWriting.close()
            } catch {
                finish(.failure(SendError.failed("Couldn't run AppleScript: \(error.localizedDescription)")))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning { process.terminate(); finish(.failure(SendError.timedOut)) }
            }
        }
    }
}
