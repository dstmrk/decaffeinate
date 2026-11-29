import Cocoa
import IOKit
import IOKit.pwr_mgt

// PROBE (#49, temporary: the PR that acts on its results removes this file and its line in main.swift).
// Can the Mac stay unlocked with the lid closed without a continuous display assertion? Run from Terminal while
// Decaffeinate runs with "Don't lock while lid is closed" off, so the Mac stays awake but the app adds no display:
//
//   Decaffeinate --probe-screenlock status                 the lock delay, read the way the app would read it
//   Decaffeinate --probe-screenlock idle <min>             virtual display, no assertion: when does the Mac lock?
//   Decaffeinate --probe-screenlock wake <sec> <min> <how> [at]
//                                  the same, waking the display every <sec> seconds the way <how> says (ProbeWake);
//                                  with <at>, screenshots at minute <at> (see probeShoot())
//   --lid-open, anywhere           don't wait for the lid to close: checks whether a wake works at all
//
// idle and wake create the display, wait for the lid to close, put the displays to sleep and log every 10 s.
// LOCKED is CGSSessionScreenIsLocked: it turns on as soon as the display sleeps, and the lock delay only decides
// whether unlocking then needs the password (first run, #49). A wake that really lights the display within the
// delay turns it back off, so "unlocked" during a wake is the sign that the wake worked.
func probeScreenlock(_ all: [String]) -> Never {
    let lidOpen = all.contains("--lid-open"), args = all.filter { $0 != "--lid-open" }
    let mode = args.first ?? "status"
    let num = { (i: Int) -> Double? in args.count > i ? Double(args[i]) : nil }
    switch mode {
    case "status":
        probeStatus()
    case "idle":
        guard let minutes = num(1) else { probeUsage() }
        probeRun(minutes: minutes, wake: nil, shootAt: nil, lidOpen: lidOpen)
    case "wake":
        guard let every = num(1), let minutes = num(2), every >= 10, args.count > 3, let how = ProbeWake(rawValue: args[3])
        else { probeUsage() }
        probeRun(minutes: minutes, wake: (every, how), shootAt: num(4), lidOpen: lidOpen)
    default:
        probeUsage()
    }
    exit(0)
}

func probeUsage() -> Never {
    print("usage: --probe-screenlock status | idle <min> | wake <sec ≥ 10> <min> activity|wrangler|both|mouse|recreate " +
          "[shoot-at-min]   (add --lid-open to skip the lid)")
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

// The probe's virtual display: a variable, because recreate replaces it.
var probeDisplay: CGVirtualDisplay?

func probeLog(_ start: Date, _ note: String = "") {
    let t = Int(Date().timeIntervalSince(start))
    let asleep = probeDisplay.map { CGDisplayIsAsleep($0.displayID) != 0 } ?? true
    print(String(format: "%3ld:%02ld", t / 60, t % 60) + "  lid \(lidClosed() == true ? "closed" : "open  ")" +
          "  display \(asleep ? "asleep" : "awake ")  \(probeLocked() ? "LOCKED" : "unlocked")" + (note.isEmpty ? "" : "  \(note)"))
    fflush(stdout)
}

// The ways to light the display that the probe compares. With the lid closed, activity, wrangler and mouse all
// returned ok and changed nothing (second run, #49); --lid-open tells whether they work at all.
//   activity  IOPMAssertionDeclareUserActivity, the control
//   wrangler  IORequestIdle = false on IODisplayWrangler: ask IOKit to wake the display
//   both      wrangler, then activity: what Deskflow does on macOS 26, where wrangler alone stopped waking
//   mouse     a synthetic 1-pixel mouse move: the app would need Accessibility for it, so only a reference
//   recreate  remove the virtual display and add a new one, as plugging in a monitor wakes a Mac in clamshell
enum ProbeWake: String { case activity, wrangler, both, mouse, recreate }

func probeWrangler() -> String {
    let wrangler = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IODisplayWrangler"))
    if wrangler == 0 { return "no IODisplayWrangler on this Mac" }
    defer { IOObjectRelease(wrangler) }
    let r = IORegistryEntrySetCFProperty(wrangler, "IORequestIdle" as CFString, kCFBooleanFalse)
    return r == KERN_SUCCESS ? "ok" : String(format: "IORequestIdle refused: 0x%x", r)
}

func probeMouseMove() {
    let here = CGEvent(source: nil)?.location ?? .zero
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: here.x + 1, y: here.y),
            mouseButton: .left)?.post(tap: .cghidEventTap)
}

// Wake, log 1 s in and 3 s in (while the wake still holds), then send the displays back to sleep.
func probeWake(_ how: ProbeWake, _ start: Date) {
    var id = IOPMAssertionID(0), held = false, result = "ok"
    let declare = {
        held = IOPMAssertionDeclareUserActivity("Decaffeinate probe (#49)" as CFString, kIOPMUserActiveLocal, &id) == kIOReturnSuccess
        if !held { result = "IOPMAssertionDeclareUserActivity failed" }
    }
    switch how {
    case .activity:
        declare()
    case .wrangler:
        result = probeWrangler()
    case .both:
        result = probeWrangler(); declare()
    case .mouse:
        probeMouseMove()
    case .recreate:
        probeDisplay = nil // removes the display before its replacement, which has the same identity
        RunLoop.main.run(until: Date() + 0.5)
        probeDisplay = makeVirtualDisplay()
        result = probeDisplay.map { "new display \($0.displayID)" } ?? "macOS refused the new display"
    }
    probeLog(start, "\(how.rawValue) wake: \(result)")
    RunLoop.main.run(until: Date() + 1)
    probeLog(start, "1 s in")
    RunLoop.main.run(until: Date() + 2)
    probeLog(start, "3 s in")
    if held { IOPMAssertionRelease(id) }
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
func probeShoot(_ label: String, _ start: Date) {
    let dir = "logs/probe"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let shot = { (name: String) in
        let path = "\(dir)/\(label)-\(name).png"
        run("/usr/sbin/screencapture", ["-x", path])
        probeLog(start, "\(path): \(probeBrightness(path))")
    }
    shot("before")
    probeMouseMove()
    RunLoop.main.run(until: Date() + 1)
    shot("after-1s")
    RunLoop.main.run(until: Date() + 2)
    shot("after-3s")
}

func probeRun(minutes: Double, wake: (every: Double, how: ProbeWake)?, shootAt: Double?, lidOpen: Bool) {
    probeDisplay = virtualDisplayClassesFound ? makeVirtualDisplay() : nil
    guard probeDisplay != nil else { print("no virtual display on this Mac"); return }
    // Keeps the probe's timers on time while the lid is closed (no App Nap); it doesn't keep the display awake.
    let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "probe #49")
    let opened = Date()
    print("Accessibility (needed for the synthetic mouse move): \(AXIsProcessTrusted() ? "yes" : "no")")
    if shootAt != nil { probeShoot("lid-open", opened) } // with the lid open, so macOS can ask for Screen Recording now
    if lidOpen {
        print("Lid stays open: don't touch the keyboard or trackpad until done.")
        RunLoop.main.run(until: Date() + 3)
    } else {
        print("Close the lid.")
        while lidClosed() != true { RunLoop.main.run(until: Date() + 1) }
    }
    run("/usr/bin/pmset", ["displaysleepnow"])
    let start = Date()
    var lastWake = start, lastLog = Date.distantPast, shot = false
    probeLog(start, "displaysleepnow")
    while Date().timeIntervalSince(start) < minutes * 60 {
        RunLoop.main.run(until: Date() + 1)
        if let wake, Date().timeIntervalSince(lastWake) >= wake.every {
            probeWake(wake.how, start); lastWake = Date()
        }
        if let at = shootAt, !shot, Date().timeIntervalSince(start) >= at * 60 {
            probeShoot("minute-\(Int(at))", start); shot = true
            run("/usr/bin/pmset", ["displaysleepnow"]) // the mouse move woke it: back to the experiment's state
        }
        if Date().timeIntervalSince(lastLog) >= 10 { probeLog(start); lastLog = Date() }
    }
    probeLog(start, "done")
    ProcessInfo.processInfo.endActivity(activity)
    probeDisplay = nil
}
