import Cocoa
import IOKit.pwr_mgt

// The optional virtual display while the lid is closed (#37), for agents that work from screenshots: with the lid
// shut and no external display, macOS has no active display and every screenshot is empty. An assertion keeps it
// from sleeping, which also keeps the screen from locking. Both die with the process, so a crash needs no handling.
// The assertion is what costs power (#42): about 2.3 W on a MacBook Air, the same with or without the display.
// It has to hold the whole time the lid is closed (#49): once the display sleeps with the lid closed, nothing brings
// it back (declared user activity, IORequestIdle, synthetic input, a new virtual display), so waking it only when
// an agent needs it, or just before the lock delay runs out, can't work.

// The numbers a display reports for itself (from its EDID, or set by whoever created a virtual one).
struct DisplayIdentity: Equatable { let vendor, product, serial: UInt32 }

// Fixed, so macOS keeps a single entry for it in its display configuration.
// 0xDECA has the top bit set, which EDID reserves as 0 in a vendor ID: no real display reports it.
let virtualDisplayIdentity = DisplayIdentity(vendor: 0xDECA, product: 1, serial: 1)

func countsAsExternal(builtin: Bool, _ id: DisplayIdentity) -> Bool { !builtin && id != virtualDisplayIdentity }

let virtualDisplayWidth = 1280, virtualDisplayHeight = 800
let virtualDisplayMillimeters = CGSize(width: 286, height: 179)
// An agent takes a screenshot every few seconds. Measured against 60 Hz, 30 saves nothing measurable (#42); macOS
// refuses 1 Hz.
let virtualDisplayRefreshRate = 30.0

// A resilience fallback: a future macOS may drop the private classes. They are weak-linked, so the app runs either way.
let virtualDisplayClassesFound = ["CGVirtualDisplay", "CGVirtualDisplayDescriptor", "CGVirtualDisplaySettings", "CGVirtualDisplayMode"]
    .allSatisfy { NSClassFromString($0) != nil }

// The display and the assertion that keeps it awake: both or neither. A display without its assertion sleeps and the
// screen locks, the one thing the option is for; and since it counts as shown, nothing would try again until the lid opens.
var virtualDisplay: (display: CGVirtualDisplay, assertion: IOPMAssertionID)?

// Idempotent: the app calls it on every state change, restore() with false. After a refusal the next call tries again.
func setVirtualDisplay(_ on: Bool) {
    if !on {
        if let a = virtualDisplay?.assertion { IOPMAssertionRelease(a) }
        virtualDisplay = nil
        return
    }
    guard virtualDisplayClassesFound, virtualDisplay == nil else { return }
    guard let display = makeVirtualDisplay() else { NSLog("Decaffeinate: macOS refused the virtual display"); return }
    var a = IOPMAssertionID(0)
    guard IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                      "Decaffeinate: virtual display with the lid closed" as CFString, &a) == kIOReturnSuccess else {
        NSLog("Decaffeinate: macOS refused the display sleep assertion") // display goes away with this scope
        return
    }
    virtualDisplay = (display, a)
}

func makeVirtualDisplay() -> CGVirtualDisplay? {
    let desc = CGVirtualDisplayDescriptor()
    desc.queue = .main
    desc.name = "Decaffeinate"
    desc.maxPixelsWide = UInt32(virtualDisplayWidth)
    desc.maxPixelsHigh = UInt32(virtualDisplayHeight)
    desc.sizeInMillimeters = virtualDisplayMillimeters
    desc.vendorID = virtualDisplayIdentity.vendor
    desc.productID = virtualDisplayIdentity.product
    desc.serialNum = virtualDisplayIdentity.serial
    guard let display = CGVirtualDisplay(descriptor: desc) else { return nil }
    let settings = CGVirtualDisplaySettings()
    settings.hiDPI = 0
    settings.modes = [CGVirtualDisplayMode(width: UInt(virtualDisplayWidth), height: UInt(virtualDisplayHeight), refreshRate: virtualDisplayRefreshRate)]
    return display.applySettings(settings) ? display : nil
}
