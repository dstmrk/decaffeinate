import Cocoa
import IOKit.pwr_mgt

// PROBE (#49, temporary: the PR that acts on its results removes this file and its line in main.swift).
// Can the Mac stay unlocked with the lid closed without a continuous display assertion? Run from Terminal while
// Decaffeinate runs with "Don't lock while lid is closed" off, so the Mac stays awake but the app adds no display:
//
//   Decaffeinate --probe-screenlock status                 the lock delay, read the way the app would read it
//   Decaffeinate --probe-screenlock idle <min>             virtual display, no assertion: when does the Mac lock?
//   Decaffeinate --probe-screenlock wake <sec> <min> [at]  the same, waking the display every <sec> seconds;
//                                                          with <at>, screenshots at minute <at> (see shoot())
//
// idle and wake create the display, wait for the lid to close, put the displays to sleep and log every 10 s.
func probeScreenlock(_ args: [String]) -> Never {
    let mode = args.first ?? "status"
    let num = { (i: Int) -> Double? in args.count > i ? Double(args[i]) : nil }
    switch mode {
    case "status":
        probeStatus()
    case "idle":
        guard let minutes = num(1) else { probeUsage() }
        probeRun(minutes: minutes, wakeEvery: nil, shootAt: nil)
    case "wake":
        guard let every = num(1), let minutes = num(2), every >= 10 else { probeUsage() }
        probeRun(minutes: minutes, wakeEvery: every, shootAt: num(3))
    default:
        probeUsage()
    }
    exit(0)
}

func probeUsage() -> Never {
    print("usage: --probe-screenlock status | idle <min> | wake <sec ≥ 10> <min> [shoot-at-min]")
    exit(2)
}

// stdin is /dev/null, as it would be in the app: a password prompt reads EOF instead of waiting.
func probeStatus() {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/sysadminctl")
    p.arguments = ["-screenLock", "status"]
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = pipe; p.standardError = pipe
    do { try p.run() } catch { print("sysadminctl didn't start: \(error)"); return }
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    print("sysadminctl -screenLock status → exit \(p.terminationStatus)")
    print(String(decoding: out, as: UTF8.self), terminator: "")
}

func probeLocked() -> Bool {
    (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
}

func probeLog(_ start: Date, _ display: CGVirtualDisplay, _ note: String = "") {
    let t = Int(Date().timeIntervalSince(start))
    let asleep = CGDisplayIsAsleep(display.displayID) != 0
    print(String(format: "%3ld:%02ld", t / 60, t % 60) + "  lid \(lidClosed() == true ? "closed" : "open  ")" +
          "  display \(asleep ? "asleep" : "awake ")  \(probeLocked() ? "LOCKED" : "unlocked")" + (note.isEmpty ? "" : "  \(note)"))
    fflush(stdout)
}

// What the app would do: declare user activity, hold it a moment, release it and send the displays back to sleep.
func probeWake() {
    var id = IOPMAssertionID(0)
    guard IOPMAssertionDeclareUserActivity("Decaffeinate probe (#49)" as CFString, kIOPMUserActiveLocal, &id) == kIOReturnSuccess else {
        print("IOPMAssertionDeclareUserActivity failed"); return
    }
    RunLoop.main.run(until: Date() + 3)
    IOPMAssertionRelease(id)
    run("/usr/bin/pmset", ["displaysleepnow"])
}

// Mean brightness of a 20×20 grid of pixels: 0 is a black screenshot.
func probeBrightness(_ path: String) -> String {
    guard let data = FileManager.default.contents(atPath: path), let rep = NSBitmapImageRep(data: data),
          rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return "no image" }
    var sum: CGFloat = 0
    for i in 0..<20 { for j in 0..<20 {
        let c = rep.colorAt(x: rep.pixelsWide * (2 * i + 1) / 40, y: rep.pixelsHigh * (2 * j + 1) / 40)
        sum += c?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 0
    } }
    return String(format: "brightness %.2f", sum / 400)
}

// A screenshot as is, then a synthetic 1-pixel mouse move (what a computer-use agent posts) and two more,
// 1 s and 3 s later: does synthetic input wake the display, and how soon does the picture appear?
func probeShoot(_ label: String, _ start: Date, _ display: CGVirtualDisplay) {
    let dir = "logs/probe"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let shot = { (name: String) in
        let path = "\(dir)/\(label)-\(name).png"
        run("/usr/sbin/screencapture", ["-x", path])
        probeLog(start, display, "\(path): \(probeBrightness(path))")
    }
    shot("before")
    let here = CGEvent(source: nil)?.location ?? .zero
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: here.x + 1, y: here.y),
            mouseButton: .left)?.post(tap: .cghidEventTap)
    RunLoop.main.run(until: Date() + 1)
    shot("after-1s")
    RunLoop.main.run(until: Date() + 2)
    shot("after-3s")
}

func probeRun(minutes: Double, wakeEvery: Double?, shootAt: Double?) {
    guard virtualDisplayClassesFound, let display = makeVirtualDisplay() else { print("no virtual display on this Mac"); return }
    // Keeps the probe's timers on time while the lid is closed (no App Nap); it doesn't keep the display awake.
    let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "probe #49")
    let opened = Date()
    print("Accessibility (needed for the synthetic mouse move): \(AXIsProcessTrusted() ? "yes" : "no")")
    if shootAt != nil { probeShoot("lid-open", opened, display) } // with the lid open, so macOS can ask for Screen Recording now
    print("Close the lid.")
    while lidClosed() != true { RunLoop.main.run(until: Date() + 1) }
    run("/usr/bin/pmset", ["displaysleepnow"])
    let start = Date()
    var lastWake = start, lastLog = Date.distantPast, shot = false
    probeLog(start, display, "displaysleepnow")
    while Date().timeIntervalSince(start) < minutes * 60 {
        RunLoop.main.run(until: Date() + 1)
        if let every = wakeEvery, Date().timeIntervalSince(lastWake) >= every {
            probeWake(); lastWake = Date()
            probeLog(start, display, "woke the display for 3 s")
        }
        if let at = shootAt, !shot, Date().timeIntervalSince(start) >= at * 60 {
            probeShoot("minute-\(Int(at))", start, display); shot = true
            run("/usr/bin/pmset", ["displaysleepnow"]) // the mouse move woke it: back to the experiment's state
        }
        if Date().timeIntervalSince(lastLog) >= 10 { probeLog(start, display); lastLog = Date() }
    }
    probeLog(start, display, "done")
    ProcessInfo.processInfo.endActivity(activity)
    withExtendedLifetime(display) {}
}
