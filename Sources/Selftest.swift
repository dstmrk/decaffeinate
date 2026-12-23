import Cocoa
import ServiceManagement

// `Decaffeinate --selftest`: the pure logic, checked on any Mac (CI runs it on every pull request).
func selftest() -> Never {
    precondition(bailReason(.nominal, nil) == nil)
    precondition(bailReason(.fair, 50) == "too hot" && bailReason(.fair, 100) == "too hot") // on battery: the first warm level
    precondition(bailReason(.fair, nil) == nil && bailReason(.serious, nil) == "too hot") // on power: once macOS throttles
    precondition(maxThermal(onBattery: true) == .fair && maxThermal(onBattery: false) == .serious)
    precondition(bailReason(.fair, 10, min: 20) == "too hot") // both on battery: heat is named first
    precondition(bailReason(.critical, 80) == "too hot")
    precondition(bailReason(.nominal, 14, min: 15) == "battery 14%")
    precondition(bailReason(.nominal, 15, min: 15) == nil)
    precondition(bailReason(.nominal, 1, min: 0) == nil)
    precondition(bailReason(.nominal, 19, min: 20) == "battery 19%" && bailReason(.nominal, 20, min: 20) == nil)
    precondition(bailReason(.nominal, 0, min: 0) == nil && bailReason(.nominal, 0, min: -5) == nil) // "Never" can't trigger
    // The cutoff menu: ascending, "Never" first, and the default is one of the choices.
    precondition(batteryCutoffs == [0, 5, 10, 15, 20, 30, 40, 50] && batteryCutoffs == batteryCutoffs.sorted())
    precondition(batteryCutoffs.contains(defaultMinBattery) && defaultMinBattery == 20)
    precondition(cutoffTitle(0) == "Never" && cutoffTitle(20) == "20%" && cutoffTitle(50) == "50%")
    precondition(cutoffTitle(12) == "12%" && cutoffTitle(-5) == "Never") // a hand-edited value outside the list still reads true
    let custom = "Battery Power:\n lowpowermode         1\nAC Power:\n lowpowermode         0\n"
    precondition(powerModeSettings(custom)! == ("lowpowermode", ["-b": 1, "-c": 0]))
    precondition(powerModeSettings("AC Power:\n powermode 2\n")! == ("powermode", ["-c": 2]))
    precondition(powerModeSettings("AC Power:\n sleep 1\n") == nil)
    precondition(powerModeKey == powerModeSettings()?.key) // the name read once is this Mac's
    precondition(pmsetCmds.contains("-b lowpowermode 1") && pmsetCmds.contains("-c powermode 2"))
    // Least privilege: nothing runs -a with a level other than 1, so the rule doesn't grant it.
    precondition(pmsetCmds.contains("-a powermode 1") && pmsetCmds.contains("-a lowpowermode 1"))
    precondition(!pmsetCmds.contains("-a powermode 0") && !pmsetCmds.contains("-a lowpowermode 2"))
    precondition(pmsetCmds.count == 16 && Set(pmsetCmds).count == 16)
    // countsAsExternal: only a real external display means desk mode; Decaffeinate's own virtual display must not disarm it.
    let monitor = DisplayIdentity(vendor: 0x10AC, product: 0xA0C4, serial: 0x4C4C)
    precondition(countsAsExternal(builtin: false, monitor))
    precondition(!countsAsExternal(builtin: true, monitor))
    precondition(!countsAsExternal(builtin: false, virtualDisplayIdentity))
    precondition(!countsAsExternal(builtin: true, virtualDisplayIdentity))
    // Only the exact identity is ours: a display sharing one or two of its numbers is someone else's.
    precondition(countsAsExternal(builtin: false, DisplayIdentity(vendor: 0xDECA, product: 2, serial: 1)))
    precondition(countsAsExternal(builtin: false, DisplayIdentity(vendor: 0xDECA, product: 1, serial: 0)))
    precondition(countsAsExternal(builtin: false, DisplayIdentity(vendor: 0x0610, product: 1, serial: 1)))
    precondition(countsAsExternal(builtin: false, DisplayIdentity(vendor: 0, product: 0, serial: 0))) // a dummy plug with an empty EDID
    // The identity the virtual display is created with: fixed, so macOS keeps one entry for it (#37).
    precondition(virtualDisplayIdentity == DisplayIdentity(vendor: 0xDECA, product: 1, serial: 1))
    // Fixed at 1280×800 (#37): inside the range suggested for computer use, and cheap to composite.
    precondition(virtualDisplayWidth == 1280 && virtualDisplayHeight == 800)
    precondition(virtualDisplayMillimeters == CGSize(width: 286, height: 179)) // a 13.3" panel: about 114 dpi, a 13-inch MacBook at 1x
    precondition(virtualDisplayRefreshRate == 30) // #42: the lowest rate shown to work; macOS refuses 1 Hz
    // The virtual display itself, on any Mac whose macOS has the private classes (CI included, lid or not):
    // it must come up at that size and refresh rate, read back as ours, never count as external, and leave nothing
    // behind. A refusal fails too: with the classes present, it would mean the app's option does nothing.
    precondition(virtualDisplay == nil)
    if virtualDisplayClassesFound {
        setVirtualDisplay(true)
        if let id = virtualDisplay?.display.displayID {
            // It may come online before its mode applies, so wait for the size too, up to 2 s.
            var size: [Int] { [CGDisplayPixelsWide(id), CGDisplayPixelsHigh(id)] }
            let wanted = [virtualDisplayWidth, virtualDisplayHeight]
            for _ in 0..<20 where CGDisplayIsOnline(id) == 0 || size != wanted { RunLoop.main.run(until: Date() + 0.1) }
            let read = DisplayIdentity(vendor: CGDisplayVendorNumber(id), product: CGDisplayModelNumber(id), serial: CGDisplaySerialNumber(id))
            precondition(read == virtualDisplayIdentity, "virtual display reads back as \(read)")
            precondition(!countsAsExternal(builtin: CGDisplayIsBuiltin(id) != 0, read))
            precondition(size == wanted, "virtual display is \(size), mode \(String(describing: CGDisplayCopyDisplayMode(id))), " +
                         "offered \(String(describing: CGDisplayCopyAllDisplayModes(id, nil)))")
            let rate = CGDisplayCopyDisplayMode(id)?.refreshRate
            precondition(rate == virtualDisplayRefreshRate, "virtual display runs at \(rate.map { "\($0)" } ?? "no mode") Hz")
            precondition(virtualDisplay?.assertion != 0, "no display sleep assertion") // the type allows no display without one
            let assertion = virtualDisplay?.assertion
            setVirtualDisplay(true) // idempotent: a second call while shown creates nothing
            precondition(virtualDisplay?.display.displayID == id && virtualDisplay?.assertion == assertion)
        } else {
            preconditionFailure("macOS refused the virtual display")
        }
        setVirtualDisplay(false)
        precondition(virtualDisplay == nil)
    }
    // isArmed: any one of these ends the stay-awake, so each must flip the result on its own.
    // A locked screen is not an input: the Mac keeps working behind the lock screen.
    precondition(isArmed(sessionActive: true, hasLid: true, sentToSleep: false))
    precondition(!isArmed(sessionActive: false, hasLid: true, sentToSleep: false)) // fast user switch
    precondition(!isArmed(sessionActive: true, hasLid: false, sentToSleep: false)) // Mac mini, iMac
    precondition(!isArmed(sessionActive: true, hasLid: true, sentToSleep: true)) // a cutoff or Sleep now
    // isHoldingClosed: only an armed Mac with the lid shut and no external display. That's when a cutoff or the
    // last job done may send it to sleep: never with the lid open (someone is using it) or at a desk.
    precondition(isHoldingClosed(armed: true, closed: true, desk: false))
    precondition(!isHoldingClosed(armed: true, closed: false, desk: false)) // lid open
    precondition(!isHoldingClosed(armed: true, closed: true, desk: true)) // lid closed on an external display
    precondition(!isHoldingClosed(armed: false, closed: true, desk: false)) // no lid, another user, already sent to sleep
    // Jobs (decaffeinate://start and done): the caller opens and closes its own job, and only closing the last open
    // one says the Mac may sleep. Anything else changes nothing, so a stray done can't put it to sleep.
    func job(_ s: String, _ open: Set<String>) -> (jobs: Set<String>, lastDone: Bool) { afterJobURL(URL(string: s)!, jobs: open) }
    precondition(job("decaffeinate://start?id=a", []) == (["a"], false))
    precondition(job("decaffeinate://start?id=a", ["a"]) == (["a"], false)) // a hook sends start on every prompt
    precondition(job("decaffeinate://start?id=b", ["a"]) == (["a", "b"], false))
    precondition(job("decaffeinate://done?id=a", ["a"]) == ([], true))
    precondition(job("decaffeinate://done?id=a", ["a", "b"]) == (["b"], false)) // the other agent is still working
    precondition(job("decaffeinate://done?id=a", []) == ([], false)) // nothing open: a done does nothing
    precondition(job("decaffeinate://done?id=c", ["a"]) == (["a"], false)) // not this caller's job
    precondition(job("decaffeinate://done?id=A", ["a"]) == (["a"], false)) // ids are case-sensitive
    precondition(job("Decaffeinate://DONE?id=a", ["a"]) == ([], true)) // scheme and host aren't
    precondition(job("decaffeinate://start?id=a%20b", []) == (["a b"], false) && job("decaffeinate://done?id=a%20b", ["a b"]) == ([], true))
    precondition(job("decaffeinate://start?id=a&id=b", []) == (["a"], false)) // the first id counts
    let session = "0f6c5a2e-8d1b-4c3a-9e7f-2b4d6a8c0e1f" // a Claude Code session_id goes in as is
    precondition(job("decaffeinate://start?id=\(session)", []) == ([session], false))
    for bad in ["decaffeinate://done", "decaffeinate://done?id=", "decaffeinate://done?session=a", "decaffeinate://stop?id=a",
                "decaffeinate:done?id=a", "https://done?id=a", "pilotlight://done?id=a"] {
        precondition(job(bad, ["a"]) == (["a"], false), "\(bad) changed the open jobs")
    }
    precondition(jobsTitle(1) == "Sleep when jobs are done: 1 running" && jobsTitle(3) == "Sleep when jobs are done: 3 running")
    // The line left after Decaffeinate put a closed Mac to sleep on its own: when, and the reason the cutoff or the
    // jobs gave, as they log it.
    precondition(sleptTitle("too hot", when: "03:12") == "Slept at 03:12: too hot")
    precondition(sleptTitle(bailReason(.nominal, 19, min: 20)!, when: "03:12") == "Slept at 03:12: battery 19%")
    precondition(sleptTitle("jobs done", when: "28/11/2026, 23:59") == "Slept at 28/11/2026, 23:59: jobs done")
    // The time alone on the same day; the date too from the next day on, so an old line can't pass for a recent one.
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let at0312 = Date(timeIntervalSince1970: 1_795_921_920) // 2026-11-29 03:12 UTC
    let at0730 = Date(timeIntervalSince1970: 1_795_937_400) // 07:30 the same morning
    let at2359 = Date(timeIntervalSince1970: 1_795_910_340) // 23:59 the night before
    let at0001 = Date(timeIntervalSince1970: 1_795_910_460) // 00:01, two minutes later
    precondition(!sleptShowsDay(at: at0312, now: at0730, calendar: utc) && !sleptShowsDay(at: at0312, now: at0312, calendar: utc))
    precondition(sleptShowsDay(at: at2359, now: at0001, calendar: utc)) // past midnight, even two minutes later
    precondition(sleptShowsDay(at: at0312, now: at0312 + 24 * 60 * 60, calendar: utc))
    precondition(!sleptShowsDay(at: at0730, now: at0312, calendar: utc)) // clock set back, same day
    var plus2 = utc
    plus2.timeZone = TimeZone(secondsFromGMT: 2 * 60 * 60)!
    precondition(!sleptShowsDay(at: at2359, now: at0001, calendar: plus2)) // 01:59 and 02:01 there: the user's day counts
    // The URLs reach the app only if the bundle's Info.plist (written by build.sh) claims the scheme.
    let schemes = (Bundle.main.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]])?.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    precondition(schemes == [jobURLScheme], "Info.plist doesn't claim the \(jobURLScheme):// scheme")
    // sudoersRule: one line, only whitelisted pmset commands, no wildcard.
    let bobRule = sudoersRule(user: "bob")
    precondition(bobRule.hasPrefix("bob ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, ") && bobRule.hasSuffix("\n"))
    precondition(bobRule.split(separator: "\n").count == 1 && bobRule.components(separatedBy: ", ").count == pmsetCmds.count)
    precondition(!bobRule.contains("*") && !bobRule.contains("NOPASSWD: ALL"))
    // sudoPmsetArgs
    precondition(sudoPmsetArgs(in: "a || b || /usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0") == ["-a disablesleep 0"])
    precondition(sudoPmsetArgs(in: "/usr/bin/sudo -n /usr/bin/pmset -a x 1 || /usr/bin/sudo -n /usr/bin/pmset -b y 2") == ["-a x 1", "-b y 2"])
    precondition(sudoPmsetArgs(in: "/usr/bin/pmset -g").isEmpty)
    precondition(sudoPmsetArgs(in: "x && /usr/bin/sudo -n /usr/bin/pmset -a y 0\nz; /usr/bin/sudo -n /usr/bin/pmset $f $k $v; w") == ["-a y 0", "$f $k $v"])
    precondition(sudoPmsetArgs(in: "/usr/bin/sudo -n /usr/bin/pmset -a y 0 && z") == ["-a y 0"])
    // installScript runs as root inside an AppleScript string: the file is made by root, validated, then installed,
    // and the script needs no quote or backslash escaping.
    let script = installScript(rule: bobRule, path: "/etc/sudoers.d/x")
    precondition(!bobRule.contains("'") && !script.contains("\"") && !script.contains("\\"))
    precondition(script.contains("echo '" + String(bobRule.dropLast()) + "'")) // one line, trailing newline left to echo
    precondition(script.hasPrefix("t=$(/usr/bin/mktemp /tmp/decaffeinate.XXXXXX) &&")) // root-owned, 0600, created exclusively, in sticky /tmp
    precondition(!script.contains(NSTemporaryDirectory())) // nothing the user can write between check and install
    precondition(script.range(of: "/usr/sbin/visudo -cf $t")!.lowerBound < script.range(of: "/usr/bin/install -m 0440 -o root -g wheel $t /etc/sudoers.d/x")!.lowerBound)
    precondition(script.hasSuffix("; s=$?; /bin/rm -f $t; exit $s")) // cleaned up on success and failure
    // The watchdog runs as the user through the same sudoers rule: every command it runs must be whitelisted.
    let agents = Bundle.main.bundlePath + "/Contents/Library/LaunchAgents/"
    let wd = NSDictionary(contentsOfFile: agents + "io.github.dstmrk.decaffeinate.watchdog.plist")
    let wdShell = (wd?["ProgramArguments"] as? [String])?.last ?? ""
    precondition(sudoPmsetArgs(in: wdShell) == ["-a disablesleep 0", "$f $k $v"],
                 "watchdog plist missing from the bundle, or its sudo pmset commands changed")
    // ...and it counts only this user's app: another user's, open in a background session, would keep it from
    // restoring sleep after this user's app crashed with the lid closed.
    precondition(wdShell.hasPrefix("/usr/bin/pgrep -qx -U \"$(/usr/bin/id -u)\" Decaffeinate && exit 0\n"),
                 "watchdog: the running-app check must be limited to this user")
    // $f $k $v: each power source the app saves, either Low Power Mode name, any level pmset reports.
    let wdPowerCmds = ["-b", "-c"].flatMap { f in ["powermode", "lowpowermode"].flatMap { k in (0...2).map { "\(f) \(k) \($0)" } } }
    precondition((["-a disablesleep 0"] + wdPowerCmds).allSatisfy { pmsetCmds.contains($0) })
    // ...and it restores what lowPowerOn() saved: same defaults domain, same key, the -b/-c flags powerModeSettings uses.
    precondition(wdShell.contains("d=\(Bundle.main.bundleIdentifier ?? "missing")\n") && wdShell.contains("\(savedPowerModeKey).$f"))
    precondition(wdShell.contains("for f in -b -c;") && Set(powerModeSettings(custom)!.values.keys) == ["-b", "-c"])
    // ...and a closed Mac the app was holding goes to sleep: after sleep is back on, before the early exit of
    // the Low Power restore, only if the lid is still shut. sleepnow needs no sudo, so no new sudoers entry.
    let wdSleep = "/usr/bin/defaults read $d \(heldClosedKey) > /dev/null 2>&1 && /usr/bin/defaults delete $d \(heldClosedKey) && " +
        "/usr/sbin/ioreg -r -k AppleClamshellState -d 1 | /usr/bin/grep -q '\"AppleClamshellState\" = Yes' && /usr/bin/pmset sleepnow\n"
    let wdOrder = ["-a disablesleep 0", wdSleep, "savedPowerMode > /dev/null 2>&1 || exit 0"].map { wdShell.range(of: $0)?.lowerBound }
    precondition(!wdOrder.contains(nil) && wdOrder.map { $0! } == wdOrder.map { $0! }.sorted(), "watchdog: sleep step missing or out of order")
    // The watchdog is the crash safety net: off (declined, disabled in Login Items, failed to register) must be visible.
    precondition(!watchdogNeedsAttention(hasLid: true, status: .enabled))
    precondition(watchdogNeedsAttention(hasLid: true, status: .requiresApproval))
    precondition(watchdogNeedsAttention(hasLid: true, status: .notRegistered))
    precondition(watchdogNeedsAttention(hasLid: true, status: .notFound))
    precondition(!watchdogNeedsAttention(hasLid: false, status: .notRegistered)) // no lid, never registered
    // Update check: only plain dotted numbers count as versions, so a pre-release tag is never offered.
    precondition(versionParts("v1.2.0") == [1, 2, 0] && versionParts("1.10") == [1, 10])
    precondition(versionParts("v1.3.0-rc1") == nil && versionParts("") == nil && versionParts("v") == nil)
    precondition(versionParts("1..2") == nil && versionParts("1.+2") == nil && versionParts("1.99999999999999999999") == nil)
    precondition(newerVersion("v1.2.0", than: "1.1.9") == "1.2.0" && newerVersion("v1.10.0", than: "1.9.0") == "1.10.0")
    precondition(newerVersion("v2", than: "1.9.9") == "2" && newerVersion("1.2.0", than: "1.1") == "1.2.0")
    precondition(newerVersion("v1.2.0", than: "1.2.0") == nil && newerVersion("v1.2", than: "1.2.0") == nil && newerVersion("v1.2.0", than: "1.2") == nil)
    precondition(newerVersion("v1.1.0", than: "1.2.0") == nil)
    precondition(newerVersion("v0.1.0", than: "0.0.0") == "0.1.0") // built from source without tags
    precondition(newerVersion("v1.3.0-rc1", than: "1.2.0") == nil && newerVersion("v1.3.0", than: "unknown") == nil)
    precondition(latestTag(Data(#"{"tag_name": "v1.2.0", "name": "Decaffeinate 1.2.0"}"#.utf8)) == "v1.2.0")
    precondition(latestTag(Data(#"{"message": "Not Found"}"#.utf8)) == nil && latestTag(Data(#"{"tag_name": 12}"#.utf8)) == nil)
    precondition(latestTag(Data("<html>".utf8)) == nil && latestTag(Data("[1]".utf8)) == nil)
    let day = 24 * 60 * 60.0, t0 = Date(timeIntervalSince1970: 1_000_000)
    precondition(updateCheckDue(last: nil, now: t0)) // never checked
    precondition(!updateCheckDue(last: t0, now: t0 + day - 1) && updateCheckDue(last: t0, now: t0 + day))
    precondition(updateCheckDue(last: t0, now: t0 - 1)) // clock set back past the last check
    precondition(releasesAPI.absoluteString == "https://api.github.com/repos/dstmrk/decaffeinate/releases/latest") // this fork, not upstream
    // Install: the zip CI attaches to the offered tag, and only this app at that version is put in place.
    precondition(updateZipURL("1.2.0").absoluteString == "https://github.com/dstmrk/decaffeinate/releases/download/v1.2.0/Decaffeinate.zip")
    let infoOK: [String: Any] = ["CFBundleIdentifier": "io.github.dstmrk.decaffeinate", "CFBundleShortVersionString": "1.2.0"]
    precondition(isOfferedUpdate(infoOK, version: "1.2.0"))
    precondition(!isOfferedUpdate(infoOK, version: "1.2.1") && !isOfferedUpdate(nil, version: "1.2.0")) // another release, no Info.plist
    precondition(!isOfferedUpdate(["CFBundleIdentifier": "nz.sudolabs.pilotlight", "CFBundleShortVersionString": "1.2.0"], version: "1.2.0"))
    precondition(!isOfferedUpdate(["CFBundleIdentifier": "io.github.dstmrk.decaffeinate", "CFBundleShortVersionString": 1.2], version: "1.2"))
    precondition(!isOfferedUpdate(["CFBundleIdentifier": "io.github.dstmrk.decaffeinate"], version: "1.2.0")) // no version
    // Download progress in the menu: whole percents, rounded down, so 100% means every byte arrived.
    precondition(downloadPercent(0, of: 100) == 0 && downloadPercent(42, of: 100) == 42 && downloadPercent(100, of: 100) == 100)
    precondition(downloadPercent(1, of: 3) == 33 && downloadPercent(999, of: 1000) == 99)
    precondition((0...100).allSatisfy { downloadPercent(Int64($0), of: 100) == $0 }) // no float drift (29 → 28)
    precondition(downloadPercent(10, of: -1) == nil && downloadPercent(0, of: 0) == nil) // no Content-Length: no percent
    precondition(downloadPercent(150, of: 100) == 100 && downloadPercent(-1, of: 100) == 0) // more bytes than announced
    precondition(downloadPercent(Int64.max, of: Int64.max) == 100) // no overflow
    precondition(downloadTitle("1.3.0", percent: 42) == "Downloading Decaffeinate 1.3.0… 42%")
    precondition(downloadTitle("1.3.0", percent: nil) == "Downloading Decaffeinate 1.3.0…")
    // Lid state and lid events both go through this one lookup; if it failed, every Mac would look lid-less.
    precondition(rootDomain != 0, "IOPMrootDomain not found")
    // The menu bar glyph: the padlock only while armed with the option on (#56). virtualDisplayOn already folds in
    // virtualDisplayClassesFound, so a macOS without the classes never shows it.
    precondition(glyphName(armed: false, noLock: false) == "disabled" && glyphName(armed: false, noLock: true) == "disabled")
    precondition(glyphName(armed: true, noLock: false) == "active" && glyphName(armed: true, noLock: true) == "unlocked")
    precondition(Set(glyphs.keys) == ["active", "unlocked", "disabled"] && Set(glyphFallback.keys) == Set(glyphs.keys))
    precondition(Set(glyphFallback.values).count == 3) // three states, three symbols
    // Every glyph decodes from its SVG (an SVG typo would silently fall back), and every fallback symbol exists.
    for (name, body) in glyphSVG { precondition(NSImage(data: glyphDocument(body)) != nil, "glyph \(name) doesn't decode") }
    for symbol in glyphFallback.values { precondition(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, symbol) }
    // The lid-closed group in Settings (#57): each option only where it can act; without a lid none can,
    // so the group and its separator go and Settings opens on Launch at login.
    precondition(lidOptionsShown(hasLid: false, lowPowerMode: true, virtualDisplayClasses: true) == (false, false, false))
    precondition(lidOptionsShown(hasLid: false, lowPowerMode: false, virtualDisplayClasses: false) == (false, false, false))
    precondition(lidOptionsShown(hasLid: true, lowPowerMode: true, virtualDisplayClasses: true) == (true, true, true))
    precondition(lidOptionsShown(hasLid: true, lowPowerMode: false, virtualDisplayClasses: true) == (true, false, true))
    precondition(lidOptionsShown(hasLid: true, lowPowerMode: true, virtualDisplayClasses: false) == (false, true, true))
    // An Intel MacBook without Low Power Mode on a macOS without the classes: the cutoff alone keeps the group.
    precondition(lidOptionsShown(hasLid: true, lowPowerMode: false, virtualDisplayClasses: false) == (false, false, true))
    precondition(run("/bin/echo", ["hi"]) == "hi\n")
    precondition(run("/bin/sh", ["-c", "head -c 200000 /dev/zero"]).utf8.count == 200_000) // more than a pipe buffer
    precondition(run("/nonexistent", []) == "")
    precondition(succeeds("/usr/bin/true", []) && !succeeds("/usr/bin/false", []) && !succeeds("/nonexistent", []))
    // restorePowerMode: one command per saved source, each tried even after a failure; only all of them
    // succeeding lets the saved setting go. A refused sudo (rule missing) must not lose the user's setting.
    var ran: [String] = []
    precondition(restorePowerMode(["-b": 1, "-c": 0], key: "powermode", with: { ran.append($0); return true }))
    precondition(ran == ["-b powermode 1", "-c powermode 0"])
    ran = []
    precondition(!restorePowerMode(["-b": 1, "-c": 2], key: "lowpowermode", with: { ran.append($0); return $0.hasPrefix("-c") }))
    precondition(ran == ["-b lowpowermode 1", "-c lowpowermode 2"]) // -c still tried after -b failed
    precondition(!restorePowerMode(["-b": 1, "-c": 0], key: "powermode", with: { $0.hasPrefix("-b") }))
    precondition(restorePowerMode([:], key: "powermode", with: { _ in false })) // nothing saved: nothing to keep
    precondition(ran.allSatisfy { pmsetCmds.contains($0) }) // what it runs is in the sudoers rule
    print("Self-test passed.")
    print("This Mac: lid \(hasLid ? "yes" : "no"), external display \(externalDisplayActive() ? "yes" : "no"), power setting \(powerModeKey ?? "none"), " +
          "virtual display \(virtualDisplayClassesFound ? "available" : "unavailable"), " +
          "battery \(batteryPercent().map { "\($0)%" } ?? "on AC")")
    exit(0)
}
