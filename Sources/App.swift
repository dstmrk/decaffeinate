import Cocoa
import IOKit
import IOKit.ps
import ServiceManagement

// Menu bar template glyphs: Lucide "coffee" (ISC, see LICENSE) on its 24-unit grid, drawn at 18 pt so the
// 2-unit stroke lands at 1.5 pt. Filled steaming cup = on, empty outline cup = off, and an open padlock cut out of
// the filled cup = on and the Mac won't lock with the lid closed (#56). macOS tints templates for light and dark menu bars.
let lucideStroke = "fill='none' stroke='black' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'"
let cupOutline = "<path d='M16 8a1 1 0 0 1 1 1v8a4 4 0 0 1-4 4H7a4 4 0 0 1-4-4V9a1 1 0 0 1 1-1h14a4 4 0 1 1 0 8h-1' \(lucideStroke)/>"
let cupInside = "M4 8h12a1 1 0 0 1 1 1v8a4 4 0 0 1-4 4H7a4 4 0 0 1-4-4V9a1 1 0 0 1 1-1z"
let cupFill = "<path d='\(cupInside)' fill='black'/>"
// The cup fill with two holes, the padlock's body and its open shackle: even-odd, no <mask>, so any SVG decoder draws it.
let cupFillUnlocked = "<path fill-rule='evenodd' d='\(cupInside)" +
    "M8 13.5h4a1 1 0 0 1 1 1v3a1 1 0 0 1-1 1H8a1 1 0 0 1-1-1v-3a1 1 0 0 1 1-1z" +
    "M8 13.5V12a2.3 2.3 0 0 1 4.29-1.15L11.08 11.55A0.9 0.9 0 0 0 9.4 12v1.5z' fill='black'/>"
let steam = "<path d='M6 2v2M10 2v2M14 2v2' \(lucideStroke)/>"
let glyphSVG = [
    "active": cupFill + cupOutline + steam,
    "unlocked": cupFillUnlocked + cupOutline + steam,
    "disabled": cupOutline,
]
func glyphDocument(_ body: String) -> Data {
    Data("<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' width='18' height='18'>\(body)</svg>".utf8)
}
// SF Symbol fallbacks in case this macOS can't decode SVG into NSImage, one per state so the padlock still shows.
let glyphFallback = ["active": "cup.and.saucer.fill", "unlocked": "lock.open.fill", "disabled": "cup.and.saucer"]
let glyphs: [String: NSImage] = Dictionary(uniqueKeysWithValues: glyphSVG.map { name, body -> (String, NSImage) in
    let img = NSImage(data: glyphDocument(body)) ?? NSImage(systemSymbolName: glyphFallback[name]!, accessibilityDescription: nil)!
    img.size = NSSize(width: 18, height: 18)
    img.isTemplate = true
    return (name, img)
})

// Not armed, the lid closing sleeps the Mac whatever the option says. Armed, the padlock follows the option even in a
// desk setup, where it does nothing yet: unplug the external display with the lid shut and the Mac stays unlocked.
func glyphName(armed: Bool, noLock: Bool) -> String { !armed ? "disabled" : noLock ? "unlocked" : "active" }

// The update item's icon while it downloads: a ring that fills clockwise from the top, the size of an SF Symbol in a
// menu. A template, so it follows the menu's appearance and dims with the disabled item.
func progressRing(_ percent: Int) -> NSImage {
    let ring = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
        let center = NSPoint(x: r.midX, y: r.midY), radius = r.width / 2 - 1.5
        let track = NSBezierPath()
        track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
        track.lineWidth = 1.5
        NSColor.black.withAlphaComponent(0.3).setStroke()
        track.stroke()
        if percent > 0 { // at 0% only the track
            let done = NSBezierPath()
            done.appendArc(withCenter: center, radius: radius, startAngle: 90,
                           endAngle: 90 - 3.6 * CGFloat(min(percent, 100)), clockwise: true)
            done.lineWidth = 1.5
            done.lineCapStyle = .round
            NSColor.black.setStroke()
            done.stroke()
        }
        return true
    }
    ring.isTemplate = true
    return ring
}

// The first-level line after Decaffeinate put a closed Mac to sleep on its own (a cutoff, the last job done), kept
// until it next holds one awake: why the agent you left stopped. `when` is the time, the date too on a later day.
func sleptTitle(_ why: String, when: String) -> String { "Slept at \(when): \(why)" }

// From the next day on, the line shows the date too, so an old line can't pass for a recent one.
func sleptShowsDay(at: Date, now: Date, calendar: Calendar = .current) -> Bool { !calendar.isDate(at, inSameDayAs: now) }

// The lid-closed options Settings shows: each only where it can act. Without a lid nothing is ever checked or armed.
func lidOptionsShown(hasLid: Bool, lowPowerMode: Bool, virtualDisplayClasses: Bool)
    -> (virtualDisplay: Bool, lowPower: Bool, cutoff: Bool) {
    (hasLid && virtualDisplayClasses, hasLid && lowPowerMode, hasLid)
}

class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    // Shown only on a Mac without a lid. There is no on/off item: running is on, Quit is off.
    let noLidItem = NSMenuItem(title: "This Mac has no lid, nothing to do", action: nil, keyEquivalent: "")
    let uninstallItem = NSMenuItem(title: "Uninstall…", action: #selector(uninstall), keyEquivalent: "")
    let lowPowerItem = NSMenuItem(title: "Low Power Mode when lid closed", action: #selector(flipLowPower), keyEquivalent: "")
    let cutoffItem = NSMenuItem(title: "Sleep when battery below", action: nil, keyEquivalent: "")
    // While armed, disablesleep 1 makes Apple menu › Sleep do nothing.
    let sleepItem = NSMenuItem(title: "Sleep now", action: #selector(sleepNow), keyEquivalent: "")
    // Shown after a sleep Decaffeinate decided on its own (sleptTitle); no action, like the jobs line below it.
    let sleptItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    // Shown while jobs are open (Jobs.swift); no action, it only says what the next done can do.
    let jobsItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    // Off by default. The title names the consequence; the virtual display that causes it is in the tooltip.
    let virtualDisplayItem = NSMenuItem(title: "Don't lock while lid is closed", action: #selector(flipVirtualDisplay), keyEquivalent: "")
    let loginItem = NSMenuItem(title: "Launch at login", action: #selector(flipLogin), keyEquivalent: "")
    let watchdogItem = NSMenuItem(title: "Crash protection is off, fix…", action: #selector(openLoginItems), keyEquivalent: "")
    let updateItem = NSMenuItem(title: "", action: #selector(installLatest), keyEquivalent: "")
    let dailyUpdatesItem = NSMenuItem(title: "Check for updates daily", action: #selector(flipDailyUpdates), keyEquivalent: "")
    let checkUpdatesItem = NSMenuItem(title: "Check for updates…", action: #selector(checkUpdatesNow), keyEquivalent: "")
    // Keeps an alert from reading as part of Sleep now; hidden while there is no alert.
    let alertsSeparator = NSMenuItem.separator()
    let lidSeparator = NSMenuItem.separator() // ends the lid-closed group in Settings; hidden with the group
    var dailyUpdates: Bool { UserDefaults.standard.bool(forKey: "dailyUpdates") } // opt-in: off means no network requests
    var latestVersion: String? // set when a check found a newer release
    var updating = false // downloading it
    var downloadProgress: Int? // whole percent of that download, nil while its size is unknown
    let downloadIcon = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
    var lowPower: Bool { UserDefaults.standard.object(forKey: "lowPower") as? Bool ?? true }
    var sessionActive = true
    var virtualDisplayOn: Bool { UserDefaults.standard.bool(forKey: "virtualDisplay") && virtualDisplayClassesFound }
    var wasClosed = false
    var sentToSleep = false // see isArmed; ends when the Mac is back out of a bag (lid open or desk setup)
    var deskMode = false // lid closed with an external display in use
    var heldClosed = false // mirrors heldClosedKey, so syncHold() writes it only on a change
    var installing = false
    var jobs = Set<String>() // open jobs, by the id their caller gave (Jobs.swift)
    var slept: (why: String, at: Date)? // the last sleep Decaffeinate decided on its own, until the next hold starts

    var armed: Bool {
        isArmed(sessionActive: sessionActive, hasLid: hasLid, sentToSleep: sentToSleep)
    }
    var holdingClosed: Bool {
        isHoldingClosed(armed: armed, closed: wasClosed, desk: deskMode)
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        // Without the sudoers rule every pmset call fails silently, so on a Mac with a lid there's nothing to run.
        if !ensureHelper() { return }
        let menu = NSMenu()
        let cutoffs = NSMenu()
        for pct in batteryCutoffs {
            let i = NSMenuItem(title: cutoffTitle(pct), action: #selector(setCutoff), keyEquivalent: "")
            i.tag = pct; i.target = self
            cutoffs.addItem(i)
        }
        cutoffItem.submenu = cutoffs
        uninstallItem.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        virtualDisplayItem.toolTip = "For agents that work from screenshots: Decaffeinate adds a virtual display so they " +
            "see a screen. Whoever opens the lid gets an unlocked Mac."
        sleptItem.toolTip = "Why Decaffeinate last put the closed Mac to sleep on its own. Cleared the next time " +
            "it keeps the Mac awake with the lid closed."
        jobsItem.toolTip = "Agents and scripts open a job with decaffeinate://start?id=… and close it with " +
            "decaffeinate://done?id=…. With the lid closed, the Mac sleeps when the last one is done. " +
            "Quit Decaffeinate to forget them."
        // The first level holds alerts, status lines and the one action, Sleep now; every option lives in Settings:
        // first what happens while the lid is closed, then how the app behaves, then the one-off actions.
        let settings = NSMenu()
        [virtualDisplayItem, lowPowerItem, cutoffItem].forEach { $0.target = self; settings.addItem($0) }
        settings.addItem(lidSeparator)
        [loginItem, dailyUpdatesItem].forEach { $0.target = self; settings.addItem($0) }
        settings.addItem(.separator())
        [checkUpdatesItem, uninstallItem].forEach { $0.target = self; settings.addItem($0) }
        let settingsItem = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        settingsItem.submenu = settings
        [watchdogItem, updateItem].forEach { $0.target = self; menu.addItem($0) }
        menu.addItem(alertsSeparator)
        [noLidItem, sleptItem, jobsItem, sleepItem].forEach { $0.target = self; menu.addItem($0) }
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApp.terminate), keyEquivalent: "q"))
        menu.delegate = self
        item.menu = menu

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.sessionActive = false; self?.apply()
        }
        ws.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.sessionActive = true; self?.apply()
        }
        // Posted on logout/shutdown/restart.
        ws.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in restore() }

        restorePowerMode() // in case a previous run quit or crashed with the lid closed
        UserDefaults.standard.removeObject(forKey: heldClosedKey) // likewise; syncHold() writes it again if it still holds
        if hasLid {
            do { try watchdog.register() } catch { NSLog("Decaffeinate: watchdog registration failed: \(error)") }
        }
        // No timer: the app sleeps until something reevaluate() reads changes. Without a lid nothing can.
        if hasLid { observeLidAndCutoffs() }
        // Hourly, so a day that passes during sleep or a failed check is caught up within the hour.
        // The first one waits a little: at login the network is often not up yet.
        Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in self?.checkDaily() }.tolerance = 10 * 60
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.checkDaily() }
        apply()
        reevaluate()
        warnIfWatchdogOff()
    }

    func applicationWillTerminate(_ n: Notification) { restore() }

    // The rule can disappear while the app runs (someone follows the README's manual removal), which makes
    // every pmset call fail silently. One stat per state change; apply() runs when someone is at the screen.
    // Declining quits the app. Returns false when it did.
    func ensureHelper() -> Bool {
        if !hasLid || FileManager.default.fileExists(atPath: sudoersPath) { return true }
        if installHelper() { return true }
        NSApp.terminate(nil)
        return false
    }

    // Once per launch; the menu item keeps showing it after that.
    func warnIfWatchdogOff() {
        guard watchdogNeedsAttention(hasLid: hasLid, status: watchdog.status) else { return }
        let alert = NSAlert()
        alert.messageText = "Crash protection is off"
        alert.informativeText = "The background check that turns sleep back on after a crash is not running. " +
            "If Decaffeinate crashes with the lid closed, your Mac stays awake until you open it again. " +
            "Allow Decaffeinate in System Settings › General › Login Items."
        alert.addButton(withTitle: "Open Login Items")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { openLoginItems() }
    }

    @objc func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    func apply() {
        if installing || !ensureHelper() { return }
        // disablesleep has to be set before the lid closes (lid close sleeps instantly),
        // so while armed it also stops idle sleep with the lid open. Display sleep is unaffected.
        pmset(armed ? "-a disablesleep 1" : "-a disablesleep 0")
        if !armed { restorePowerMode() }
        syncHold() // before a sleepnow: the virtual display goes first
        // Turning sleep back on while the lid is already shut doesn't sleep the Mac by itself.
        // Repeated while sentToSleep, so an event during the sleep (a session change) can't re-arm it.
        if !armed && (sentToSleep || wasClosed && !deskMode) { run("/usr/bin/pmset", ["sleepnow"]) }
        refreshUI()
    }

    // Safety cutoffs, the last job done and Sleep now. Stays asleep until the Mac is out of a bag again: a wake with
    // the lid still shut and no external display (a key press, the power button) only sleeps it again.
    // `why` names a sleep Decaffeinate decided on its own, for the log and the menu; Sleep now has none.
    func sendToSleep(_ why: String? = nil) {
        if let why {
            NSLog("Decaffeinate: sleeping, \(why)")
            slept = (why, Date())
        }
        sentToSleep = true
        apply()
    }

    @objc func sleepNow() { sendToSleep() }

    // decaffeinate://start and done (Jobs.swift). Can arrive before applicationDidFinishLaunching when a URL
    // launches the app; nothing is open yet then, so a done does nothing and a start only records the job.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            let after = afterJobURL(url, jobs: jobs)
            jobs = after.jobs
            guard after.lastDone else { continue }
            reevaluate() // the lid may have just opened, with its notification still queued behind this URL
            if holdingClosed { sendToSleep("jobs done") }
        }
        refreshUI()
    }

    // Keeps the watchdog's flag and the virtual display in step with what the Mac is doing.
    func syncHold() {
        let held = holdingClosed
        setVirtualDisplay(held && virtualDisplayOn)
        guard held != heldClosed else { return }
        heldClosed = held
        if held { UserDefaults.standard.set(true, forKey: heldClosedKey) } else { UserDefaults.standard.removeObject(forKey: heldClosedKey) }
    }

    // Saves the user's per-source Low Power setting (persisted, survives a crash) then turns it on everywhere.
    // A save that a failed restore kept is the user's own setting: it stays, and Low Power still goes on.
    func lowPowerOn() {
        guard let cur = powerModeSettings() else { return }
        if UserDefaults.standard.dictionary(forKey: savedPowerModeKey) == nil {
            UserDefaults.standard.set(cur.values, forKey: savedPowerModeKey)
        }
        pmset("-a \(cur.key) 1")
    }

    // Each input of reevaluate() as an event: the lid (root domain messages), an external display coming or going,
    // battery level and power source, heat, and waking from sleep (the lid can open while the Mac sleeps).
    // Events in between that change nothing cost one IOKit read.
    func observeLidAndCutoffs() {
        let me = Unmanaged.passUnretained(self).toOpaque() // the delegate lives as long as the app
        let port = IONotificationPortCreate(kIOMainPortDefault)
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
        var notifier: io_object_t = 0
        // Every root domain message, not just the clamshell one: they are rare and reevaluate() ignores the rest.
        IOServiceAddInterestNotification(port, rootDomain, kIOGeneralInterest, { ctx, _, _, _ in
            Unmanaged<App>.fromOpaque(ctx!).takeUnretainedValue().reevaluate()
        }, me, &notifier)
        if let battery = IOPSNotificationCreateRunLoopSource({ ctx in
            Unmanaged<App>.fromOpaque(ctx!).takeUnretainedValue().reevaluate()
        }, me)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), battery, .defaultMode)
        }
        for name in [NSApplication.didChangeScreenParametersNotification, ProcessInfo.thermalStateDidChangeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.reevaluate() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
            [weak self] _ in
            guard let self else { return }
            self.reevaluate()
            // A wake after sendToSleep(). Lid open: back to normal. Lid closed: an external display can take a few
            // seconds to come back, so wait; then a desk setup goes back to normal and a Mac still in a bag to sleep.
            guard self.sentToSleep else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + (lidClosed() == true ? 15 : 0)) { [weak self] in
                guard let self, self.sentToSleep else { return }
                if !(lidClosed() == true && !externalDisplayActive()) { self.sentToSleep = false }
                self.apply()
            }
        }
    }

    func reevaluate() {
        let closed = lidClosed() ?? false
        let desk = closed && externalDisplayActive()
        if closed != wasClosed || desk != deskMode {
            wasClosed = closed
            deskMode = desk
            if !closed || desk { sentToSleep = false } // see sendToSleep()
            if holdingClosed {
                slept = nil // a new hold: how the last one ended is no longer news
                if lowPower { lowPowerOn() }
                if !virtualDisplayOn { run("/usr/bin/pmset", ["displaysleepnow"]) } // syncHold() below puts it up instead
            } else if armed {
                // Lid opened, or an external display took over while closed: back to normal.
                restorePowerMode()
                apply() // also re-arms after a safety sleep
            }
            syncHold()
            refreshUI()
        }
        // Safety cutoff: lid closed and too hot or battery low → let it sleep. Not in a desk setup,
        // where someone is using the Mac on an external display.
        if holdingClosed, let why = bailReason(ProcessInfo.processInfo.thermalState, batteryPercent()) { sendToSleep(why) }
    }

    // The slept line names its day only once a day has passed: work it out when someone looks.
    func menuWillOpen(_ menu: NSMenu) { refreshUI() }

    func refreshUI() {
        noLidItem.isHidden = hasLid
        let lidShown = lidOptionsShown(hasLid: hasLid, lowPowerMode: powerModeKey != nil, virtualDisplayClasses: virtualDisplayClassesFound)
        virtualDisplayItem.isHidden = !lidShown.virtualDisplay
        lowPowerItem.isHidden = !lidShown.lowPower
        cutoffItem.isHidden = !lidShown.cutoff
        lidSeparator.isHidden = !(lidShown.virtualDisplay || lidShown.lowPower || lidShown.cutoff)
        item.button?.image = glyphs[glyphName(armed: armed, noLock: virtualDisplayOn)]
        item.button?.setAccessibilityLabel(!armed ? "Decaffeinate: off" : virtualDisplayOn ? "Decaffeinate: on, no lock" : "Decaffeinate: on")
        item.button?.toolTip = !armed ? "Lid close: sleep"
            : deskMode ? "Lid closed with an external display: normal desk use"
            : virtualDisplayOn ? "Lid close: stay awake, low power, virtual display, no lock"
            : "Lid close: stay awake, low power, screen off"
        lowPowerItem.state = lowPower ? .on : .off
        virtualDisplayItem.state = virtualDisplayOn ? .on : .off
        cutoffItem.title = "Sleep when battery below: \(cutoffTitle(minBatteryPercent))"
        cutoffItem.submenu?.items.forEach { $0.state = $0.tag == minBatteryPercent ? .on : .off }
        sleepItem.isHidden = !armed
        sleptItem.isHidden = slept == nil
        if let slept {
            let date: DateFormatter.Style = sleptShowsDay(at: slept.at, now: Date()) ? .short : .none
            sleptItem.title = sleptTitle(slept.why, when: DateFormatter.localizedString(from: slept.at, dateStyle: date, timeStyle: .short))
        }
        jobsItem.isHidden = jobs.isEmpty || !hasLid
        jobsItem.title = jobsTitle(jobs.count)
        watchdogItem.isHidden = !watchdogNeedsAttention(hasLid: hasLid, status: watchdog.status)
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        dailyUpdatesItem.state = dailyUpdates ? .on : .off
        updateItem.isHidden = latestVersion == nil
        alertsSeparator.isHidden = watchdogItem.isHidden && updateItem.isHidden
        refreshUpdateItem()
    }

    // Also on its own while downloading, once per percent: an open menu redraws the item as it changes.
    func refreshUpdateItem() {
        let v = latestVersion ?? ""
        updateItem.title = updating ? downloadTitle(v, percent: downloadProgress) : "Install Decaffeinate \(v)"
        updateItem.image = updating ? downloadProgress.map(progressRing) ?? downloadIcon : downloadIcon
        updateItem.isEnabled = !updating
    }

    func checkDaily() {
        if dailyUpdates && updateCheckDue(last: UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date) {
            checkForUpdate(manual: false)
        }
    }

    // Only a successful check counts as the day's check. The daily one stays quiet: a newer release
    // shows up as the Install item at the top of the menu. A manual one answers with an alert either way.
    func checkForUpdate(manual: Bool) {
        fetchLatestTag { [weak self] tag in
            guard let self else { return }
            if let tag {
                UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
                self.latestVersion = newerVersion(tag, than: appVersion)
                self.refreshUI()
            }
            if manual { self.showUpdateResult(found: tag != nil) }
        }
    }

    func showUpdateResult(found: Bool) {
        let alert = NSAlert()
        let offered = found ? latestVersion : nil // a check finishing while the alert is up can't change what Install means
        if !found {
            alert.messageText = "Couldn't check for updates"
            alert.informativeText = "GitHub didn't return a release. Check your connection and try again later."
        } else if let v = offered {
            alert.messageText = "Decaffeinate \(v) is available"
            alert.informativeText = "You have \(appVersion). Decaffeinate downloads it, quits and opens again."
            alert.addButton(withTitle: "Install")
            alert.addButton(withTitle: "Later")
        } else {
            alert.messageText = "Decaffeinate is up to date"
            alert.informativeText = "\(appVersion) is the latest version."
        }
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn, let offered { install(offered) }
    }

    @objc func installLatest() { if let v = latestVersion { install(v) } }

    // Downloads, swaps the bundle in place and relaunches. Quitting runs restore() like any quit; the new app
    // re-arms at launch. Not with the lid closed (it can close during the download): a quit then would leave a Mac
    // in a bag awake with nothing watching it, so the Install item just stays for later.
    func install(_ v: String) {
        guard !updating else { return }
        updating = true
        refreshUI()
        let app = Bundle.main.bundleURL
        downloadUpdate(v, beside: app, progress: { [weak self] pct in
            guard let self, self.updating, pct != self.downloadProgress else { return }
            self.downloadProgress = pct
            self.refreshUpdateItem()
        }) { [weak self] new in
            guard let self else { return }
            self.updating = false
            self.downloadProgress = nil
            self.refreshUI()
            defer { if let new { try? FileManager.default.removeItem(at: new.deletingLastPathComponent()) } }
            if lidClosed() == true { return }
            // replaceItemAt fails on a read-only copy (run from the dmg, or translocated) or without write access.
            guard let new, (try? FileManager.default.replaceItemAt(app, withItemAt: new)) != nil else {
                self.showInstallFailed(v)
                return
            }
            relaunch(app)
            DispatchQueue.main.async { NSApp.terminate(nil) } // after the defer: terminate never returns
        }
    }

    func showInstallFailed(_ v: String) {
        let alert = NSAlert()
        alert.messageText = "Couldn't install Decaffeinate \(v)"
        alert.informativeText = "The download failed, or macOS didn't let Decaffeinate replace itself. " +
            "You can download it from the release page instead."
        alert.addButton(withTitle: "Open Release Page")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { openReleases() }
    }

    @objc func checkUpdatesNow() { checkForUpdate(manual: true) }

    func openReleases() { NSWorkspace.shared.open(releasesPage) }

    @objc func flipDailyUpdates() {
        UserDefaults.standard.set(!dailyUpdates, forKey: "dailyUpdates")
        checkDaily()
        refreshUI()
    }

    @objc func flipLowPower() {
        UserDefaults.standard.set(!lowPower, forKey: "lowPower")
        refreshUI()
    }

    @objc func flipVirtualDisplay() {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "virtualDisplay"), forKey: "virtualDisplay")
        apply()
    }

    @objc func setCutoff(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.tag, forKey: "minBattery")
        refreshUI()
    }

    @objc func flipLogin() {
        let svc = SMAppService.mainApp
        do {
            try svc.status == .enabled ? svc.unregister() : svc.register()
        } catch {
            NSLog("Decaffeinate: launch at login failed: \(error)")
        }
        if svc.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        refreshUI()
    }

    // Explains the rule before the admin prompt. False if declined or the install failed.
    func installHelper() -> Bool {
        // runModal spins the run loop, so lock/session notifications can re-enter apply() while the alert is up.
        installing = true
        defer { installing = false }
        let alert = NSAlert()
        alert.messageText = "Decaffeinate needs your permission, once"
        alert.informativeText = "To keep your Mac awake with the lid closed, Decaffeinate needs to change a few power settings. " +
            "macOS will ask for your password to allow this, and then never again.\n\n" +
            "It can only change sleep and Low Power Mode settings, nothing else on your Mac."
        alert.addButton(withTitle: "Continue…")
        alert.addButton(withTitle: "Quit")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        let user = NSUserName()
        let rule = sudoersRule(user: user)
        let sh = installScript(rule: rule, path: sudoersPath)
        NSAppleScript(source: "do shell script \"\(sh)\" with administrator privileges")?.executeAndReturnError(nil)
        return FileManager.default.fileExists(atPath: sudoersPath)
    }

    // Leaves the Mac as it was before the first launch: the Bin alone would keep the sudoers rule,
    // the watchdog and the login item registered.
    @objc func uninstall() {
        let alert = NSAlert()
        alert.messageText = "Uninstall Decaffeinate?"
        alert.informativeText = "Your Mac goes back to sleeping when the lid closes. Decaffeinate removes its helper, " +
            "background check, login item and settings, moves itself to the Bin and quits."
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        restore() // while sudo still allows it
        if FileManager.default.fileExists(atPath: sudoersPath) {
            let removed = NSAppleScript(source: "do shell script \"/bin/rm -f \(sudoersPath)\" with administrator privileges")?.executeAndReturnError(nil) != nil
            guard removed else { apply(); return } // admin prompt cancelled: nothing removed, re-arm
        }
        try? watchdog.unregister()
        try? SMAppService.mainApp.unregister()
        if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        if (try? FileManager.default.trashItem(at: Bundle.main.bundleURL, resultingItemURL: nil)) == nil {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) // no write access: let the user drag it
        }
        NSApp.terminate(nil)
    }
}
