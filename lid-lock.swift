import CoreGraphics
import Foundation
import IOKit
import OSLog

let label = "local.lid-lock"
let logger = Logger(subsystem: label, category: "display")

func sessionLocked() -> Bool {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    return session?["CGSSessionScreenIsLocked"] as? Bool == true
}

// Never use a dark display as evidence that the session locked.
enum Step: Equatable { case lock, wait, sleepDisplay, fail, stop }
func nextStep(closed: Bool, locked: Bool, available: Bool, attempt: Int) -> Step {
    if !closed { return .stop }
    if locked { return .sleepDisplay }
    if !available || attempt >= 12 { return .fail }
    return attempt == 0 || attempt == 6 ? .lock : .wait
}

func lidClosed() -> Bool? {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard root != 0 else { return nil }
    defer { IOObjectRelease(root) }
    return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString,
                                          kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool
}

var generation = 0
func protectClosedLid(_ token: Int, attempt: Int = 0) {
    guard generation == token else { return }
    switch nextStep(closed: attempt == 0 || lidClosed() == true, locked: sessionLocked(),
                    available: lock != nil, attempt: attempt) {
    case .stop: return
    case .fail:
        logger.error("Lock could not be confirmed. Skipping display sleep. Lock manually.")
        return
    case .lock:
        lock?()
        fallthrough
    case .wait:
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            protectClosedLid(token, attempt: attempt + 1)
        }
        return
    case .sleepDisplay: break
    }
    guard CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
    do {
        if try run("/usr/bin/pmset", ["displaysleepnow"]) != 0 {
            logger.error("Could not turn off the display")
        }
    } catch { logger.error("Could not run pmset: \(error.localizedDescription)") }
}

func run(_ path: String, _ args: [String], quiet: Bool = false) throws -> Int32 {
    let command = Process()
    command.executableURL = URL(fileURLWithPath: path)
    command.arguments = args
    if quiet { command.standardOutput = FileHandle.nullDevice; command.standardError = FileHandle.nullDevice }
    try command.run()
    command.waitUntilExit()
    return command.terminationStatus
}

// Private macOS lock function. Resolve once so an unavailable symbol can be logged.
let lock = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY)
    .flatMap { dlsym($0, "SACLockScreenImmediate") }
    .map { unsafeBitCast($0, to: (@convention(c) () -> Void).self) }

func monitorLid() {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard root != 0 else {
        logger.error("Could not find IOPMrootDomain")
        exit(EXIT_FAILURE)
    }
    defer { IOObjectRelease(root) }

    guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
        logger.error("Could not create an IOKit notification port")
        exit(EXIT_FAILURE)
    }
    defer { IONotificationPortDestroy(port) }

    var notifier: io_object_t = 0
    let result = IOServiceAddInterestNotification(
        port,
        root,
        kIOGeneralInterest,
        { _, _, messageType, messageArgument in
            // IOKit clamshell state change: sys_iokit | sub_iokit_powermanagement | 0x100.
            let clamshellStateChange: UInt32 = (0x38 << 26) | (0xD << 14) | 0x100
            let closed = (UInt(bitPattern: messageArgument) & 1) != 0
            if messageType == clamshellStateChange {
                generation &+= 1
                if closed { protectClosedLid(generation) }
            }
        },
        nil,
        &notifier
    )
    guard result == KERN_SUCCESS else {
        logger.error("Could not register for lid notifications: \(result)")
        exit(EXIT_FAILURE)
    }
    defer { IOObjectRelease(notifier) }

    IONotificationPortSetDispatchQueue(port, .main)

    let lidState = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
    if lidState?.takeRetainedValue() as? Bool == true {
        protectClosedLid(generation)
    }
    dispatchMain()
}

let domain = "gui/\(getuid())"
let service = domain + "/" + label
let files = FileManager.default
let agent = files.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/LaunchAgents/\(label).plist")

func launchctl(_ arguments: String...) throws {
    let status = try run("/bin/launchctl", arguments, quiet: arguments.first == "bootout")
    if status == 0 || (arguments.first == "bootout" && status == ESRCH) { return }
    throw NSError(domain: "launchctl \(arguments[0])", code: Int(status))
}

func uninstall() throws {
    try launchctl("bootout", service)
    if files.fileExists(atPath: agent.path) { try files.removeItem(at: agent) }
}

// Bookmark the folder so replacing the executable does not invalidate the bookmark.
func install() throws {
    let folder = Bundle.main.executableURL!.deletingLastPathComponent()
    let bookmark = try folder.bookmarkData().base64EncodedString()
    let resolve = """
    ObjC.import("Foundation")
    var data = $.NSData.alloc.initWithBase64EncodedStringOptions("\(bookmark)",0)
    $.NSURL.URLByResolvingBookmarkDataOptionsRelativeToURLBookmarkDataIsStaleError(data,256,$(),Ref(),Ref()).path.js
    """
    let script = """
    dir=$(/usr/bin/osascript -l JavaScript -e '\(resolve)') || exit 1
    test -n "$dir" && exec "$dir/lid-lock"
    """
    let plist: [String: Any] = ["Label": label, "RunAtLoad": true,
                                "KeepAlive": ["SuccessfulExit": false],
                                "ProgramArguments": ["/bin/sh", "-c", script]]
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try files.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
    let previous = files.fileExists(atPath: agent.path) ? try Data(contentsOf: agent) : nil
    try launchctl("enable", service)
    try data.write(to: agent, options: .atomic)
    do {
        try launchctl("bootout", service)
        try launchctl("bootstrap", domain, agent.path)
    } catch {
        fputs("Install failed: \(error). Restoring previous configuration.\n", stderr)
        if let previous {
            try previous.write(to: agent, options: .atomic)
            try launchctl("bootstrap", domain, agent.path)
        } else {
            try files.removeItem(at: agent)
        }
        throw error
    }
}

func diagnostics() -> Bool {
    let closed = lidClosed()
    print("Lid sensor       " + (closed.map { $0 ? "closed" : "open" } ?? "unavailable"))
    print("Lock function    " + (lock == nil ? "unavailable" : "available"))
    print("Session lock     " + (sessionLocked() ? "confirmed" : "unconfirmed"))
    return closed != nil && lock != nil
}

let usage = """
Usage: lid-lock [--install | --uninstall | --status | --test | --test-lock | --help]
  --test       Check availability without locking the session.
  --test-lock  Lock this session immediately. Save your work first.
  No arguments monitor the lid in the foreground.
"""
do {
    switch Array(CommandLine.arguments.dropFirst()) {
    case []: monitorLid()
    case ["--install"]:
        guard diagnostics() else { exit(1) }
        try install()
    case ["--uninstall"]: try uninstall()
    case ["--status"]:
        let loaded = try run("/bin/launchctl", ["print",service], quiet: true) == 0
        print("LaunchAgent      " + (loaded ? "loaded" : "not loaded"))
        _ = diagnostics()
    case ["--test"]: exit(diagnostics() ? 0 : 1)
    case ["--test-lock"]:
        guard let lock else { fputs("Lock unavailable\n", stderr); exit(1) }
        lock()
        for _ in 0..<20 {
            if sessionLocked() { print("Lock confirmed"); exit(0) }
            Thread.sleep(forTimeInterval: 0.1)
        }
        fputs("Lock not confirmed\n", stderr)
        exit(1)
    #if TESTING
    case ["--self-test"]:
        for n in 0...12 {
            precondition(nextStep(closed:false, locked:true, available:true, attempt:n) == .stop)
            precondition(nextStep(closed:true, locked:false, available:false, attempt:n) == .fail)
            precondition(nextStep(closed:true, locked:true, available:true, attempt:n) == .sleepDisplay)
            let expected: Step = n == 12 ? .fail : [0,6].contains(n) ? .lock : .wait
            precondition(nextStep(closed:true, locked:false, available:true, attempt:n) == expected)
        }
        print("PASS lock confirmation, retry, timeout, unavailable function and reopen")
    #endif
    case ["--help"], ["-h"]: print(usage)
    default: fputs(usage + "\n", stderr); exit(64)
    }
} catch {
    fputs("lid-lock: \(error)\n", stderr)
    exit(1)
}
