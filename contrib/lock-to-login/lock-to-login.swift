import AppKit
import Foundation

func fail(_ message: String, _ code: Int32 = 64) -> Never {
    FileHandle.standardError.write("\(message)\n".data(using: .utf8)!)
    exit(code)
}

var arguments = Array(CommandLine.arguments.dropFirst())
var agent: String?
var labels: [String] = []
while !arguments.isEmpty {
    let flag = arguments.removeFirst()
    guard let value = arguments.first else { fail("usage: lock-to-login [--agent <user> --reload <launchd-label>...]") }
    arguments.removeFirst()
    switch flag {
    case "--agent": agent = value
    case "--reload": labels.append(value)
    default: fail("usage: lock-to-login [--agent <user> --reload <launchd-label>...]")
    }
}
if !labels.isEmpty && agent == nil { fail("--reload needs --agent") }
let agentUID: uid_t? = agent.map { name in
    guard let account = getpwnam(name) else { fail("no such user: \(name)", 1) }
    return account.pointee.pw_uid
}

guard let login = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/A/login", RTLD_NOW),
      let symbol = dlsym(login, "SACSwitchToLoginWindow") else {
    fail("SACSwitchToLoginWindow is unavailable", 1)
}
typealias SwitchToLoginWindow = @convention(c) () -> Int32
let switchToLoginWindow = unsafeBitCast(symbol, to: SwitchToLoginWindow.self)

func stamp(_ message: String) {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    print("\(formatter.string(from: Date())) \(message)")
    fflush(stdout)
}

func screenOwner() -> String {
    var info = stat()
    guard stat("/dev/console", &info) == 0, let owner = getpwuid(info.st_uid) else { return "unknown" }
    return String(cString: owner.pointee.pw_name)
}

func launchctl(_ launchArguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
    process.arguments = ["-n", "-u", agent!, "/bin/launchctl"] + launchArguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return (-1, "\(error)") }
    process.waitUntilExit()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return (process.terminationStatus, output.trimmingCharacters(in: .whitespacesAndNewlines))
}

let reloads = DispatchQueue(label: "reloads")

func reloadJobs(_ reason: String) {
    guard let agent, let uid = agentUID else { return }
    reloads.async {
        Thread.sleep(forTimeInterval: 2)
        for label in labels {
            let plist = "/Users/\(agent)/Library/LaunchAgents/\(label).plist"
            let out = launchctl(["bootout", "gui/\(uid)/\(label)"])
            var result = launchctl(["bootstrap", "gui/\(uid)", plist])
            for _ in 0..<20 where result.status != 0 {
                Thread.sleep(forTimeInterval: 0.5)
                result = launchctl(["bootstrap", "gui/\(uid)", plist])
            }
            stamp("reloaded \(label) (\(reason); screen owner \(screenOwner())): bootout=\(out.status) bootstrap=\(result.status) \(result.output)")
        }
    }
}

DistributedNotificationCenter.default().addObserver(
    forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
) { _ in
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        stamp("screen locked; switching to the login window: \(switchToLoginWindow())")
    }
}

let workspace = NSWorkspace.shared.notificationCenter
workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { _ in
    stamp("this session left the screen (owner now \(screenOwner()))")
    reloadJobs("session left the screen")
}
workspace.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { _ in
    stamp("this session is back on screen (owner now \(screenOwner()))")
    reloadJobs("session back on screen")
}

stamp("watching for screen lock and session switches (reloading \(labels.isEmpty ? "nothing" : labels.joined(separator: ", ")))")
NSApplication.shared.run()
