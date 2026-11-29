import Cocoa
import IOKit
import IOKit.ps

@discardableResult
func run(_ path: String, _ args: [String]) -> String {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = pipe; p.standardError = pipe
    guard (try? p.run()) != nil else { return "" }
    // Drain before waiting: a child that fills the pipe buffer (64 KB) blocks until someone reads it.
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: out, as: UTF8.self)
}

// Whether the command ran and exited 0. Its output is thrown away.
func succeeds(_ path: String, _ args: [String]) -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return false }
    p.waitUntilExit()
    return p.terminationStatus == 0
}

// Only the exact commands whitelisted in sudoers; -n never prompts. False if sudo refused it or pmset failed.
@discardableResult
func pmset(_ cmd: String) -> Bool { succeeds("/usr/bin/sudo", ["-n", "/usr/bin/pmset"] + cmd.split(separator: " ").map(String.init)) }

// The power management root: it holds the lid state and posts its changes. Looked up once, kept for the app's lifetime.
let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))

// nil on Macs without a lid (Mac mini, iMac, Studio, Pro).
func lidClosed() -> Bool? {
    IORegistryEntryCreateCFProperty(rootDomain, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue() as? Bool
}
let hasLid = lidClosed() != nil

// Whether Decaffeinate should hold the Mac awake right now. Every false here must lead to `disablesleep 0`.
// sentToSleep: Decaffeinate put the Mac to sleep (a safety cutoff, or Sleep now) and it hasn't come back yet.
func isArmed(sessionActive: Bool, hasLid: Bool, sentToSleep: Bool) -> Bool {
    sessionActive && hasLid && !sentToSleep
}

// Whether Decaffeinate alone is keeping a closed Mac awake: armed, lid shut, no external display in use. Only then
// do a safety cutoff and the last job done send it to sleep, the virtual display come up and the watchdog's flag hold.
func isHoldingClosed(armed: Bool, closed: Bool, desk: Bool) -> Bool { armed && closed && !desk }

// True when an external display is in use. With the lid closed that's a normal desk setup
// (clamshell mode), so Decaffeinate leaves the displays and power mode alone. Its own virtual display doesn't count.
func externalDisplayActive() -> Bool {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
    guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return false }
    return ids.prefix(Int(count)).contains {
        countsAsExternal(builtin: CGDisplayIsBuiltin($0) != 0,
                         DisplayIdentity(vendor: CGDisplayVendorNumber($0), product: CGDisplayModelNumber($0), serial: CGDisplaySerialNumber($0)))
    }
}

// Current Low Power Mode setting per power source, e.g. ["-b": 1, "-c": 0], from `pmset -g custom`.
// Key is whichever name this Mac uses; nil if the Mac has no Low Power Mode.
func powerModeSettings(_ out: String = run("/usr/bin/pmset", ["-g", "custom"])) -> (key: String, values: [String: Int])? {
    var key: String?, flag = "-c", values: [String: Int] = [:]
    for line in out.split(separator: "\n") {
        if line.hasPrefix("Battery Power") { flag = "-b" } else if line.hasPrefix("AC Power") { flag = "-c" }
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        if parts.count == 2, ["powermode", "lowpowermode"].contains(String(parts[0])), let v = Int(parts[1]) {
            key = String(parts[0]); values[flag] = v
        }
    }
    return key.map { ($0, values) }
}

// The name this Mac gives Low Power Mode, nil without one. Read once: only a macOS update can change it, and that
// restarts the Mac, so restoring a setting doesn't start a pmset just to learn the name.
let powerModeKey = powerModeSettings()?.key

// Safety cutoffs while the lid is closed. The battery limit is set from the menu (0 = never).
let batteryCutoffs = [0, 5, 10, 15, 20, 30, 40, 50]
let defaultMinBattery = 20
var minBatteryPercent: Int { UserDefaults.standard.object(forKey: "minBattery") as? Int ?? defaultMinBattery }

// Also names a stored value that isn't in the menu, so the menu always shows the limit in force.
func cutoffTitle(_ pct: Int) -> String { pct <= 0 ? "Never" : "\(pct)%" }

// On battery a closed MacBook is most likely in a bag, where it can't shed heat: the first level above normal.
// On power it's most likely on a desk running a long build: only once macOS starts slowing it down.
// A USB-C power bank counts as power, so a Mac charging from one in a bag gets the second.
func maxThermal(onBattery: Bool) -> ProcessInfo.ThermalState { onBattery ? .fair : .serious }

// Battery percent when running on battery, nil on AC.
func batteryPercent() -> Int? {
    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    guard IOPSGetProvidingPowerSourceType(info).takeUnretainedValue() as String == kIOPSBatteryPowerValue else { return nil }
    for ps in IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef] {
        if let d = IOPSGetPowerSourceDescription(info, ps).takeUnretainedValue() as? [String: Any],
           let pct = d[kIOPSCurrentCapacityKey] as? Int { return pct }
    }
    return nil
}

func bailReason(_ thermal: ProcessInfo.ThermalState, _ battery: Int?, min: Int = minBatteryPercent) -> String? {
    if thermal.rawValue >= maxThermal(onBattery: battery != nil).rawValue { return "too hot" }
    if let b = battery, b < min { return "battery \(b)%" }
    return nil
}

// The user's Low Power Mode per power source while the lid is closed, e.g. ["-b": 1, "-c": 0].
// The watchdog reads it by this name to restore it after a crash.
let savedPowerModeKey = "savedPowerMode"

// Set while Decaffeinate holds the Mac awake with the lid closed and no external display. The watchdog reads it
// by this name: if the app died meanwhile (or quit), nothing else would put the closed Mac to sleep.
let heldClosedKey = "heldClosed"

// Runs one restore command per saved power source, every one even after a failure. True only if all succeeded:
// otherwise the saved setting must be kept, so the next call or the watchdog tries again, as the watchdog does.
func restorePowerMode(_ saved: [String: Int], key: String, with pmset: (String) -> Bool) -> Bool {
    saved.sorted { $0.key < $1.key }.map { pmset("\($0.key) \(key) \($0.value)") }.allSatisfy { $0 }
}

// Puts back exactly what lowPowerOn() saved, per power source, and forgets it once that worked.
func restorePowerMode() {
    guard let saved = UserDefaults.standard.dictionary(forKey: savedPowerModeKey) as? [String: Int],
          let key = powerModeKey,
          restorePowerMode(saved, key: key, with: { pmset($0) }) else { return }
    UserDefaults.standard.removeObject(forKey: savedPowerModeKey)
}

func restore() {
    pmset("-a disablesleep 0")
    restorePowerMode()
    setVirtualDisplay(false)
}
