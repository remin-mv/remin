// Remin Host - hands-free tests with real touches on the iPhone (17 Dec 2026).
// The app is launched with "-uitest": it starts empty and saves nothing, so the real pairing is never touched.
// Nothing here ever turns control on for a real PC: power buttons are pressed on the built-in demo machine only.
// Every check prints "REMIN: PASS|FAIL <name>" and a picture is kept at each step.
import XCTest

final class ReminHostUITests: XCTestCase {
    let app = XCUIApplication()
    var failures: [String] = []

    override func setUp() { continueAfterFailure = true }

    // ---------- helpers ----------
    func log(_ s: String) { print("REMIN: " + s) }
    func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways; add(a)
    }
    func check(_ name: String, _ ok: Bool) {
        log((ok ? "PASS " : "FAIL ") + name)
        if !ok { failures.append(name); shot("FAIL " + name) }
    }
    func text(_ part: String, _ timeout: TimeInterval = 6) -> Bool {
        let p = NSPredicate(format: "label CONTAINS[c] %@", part)
        return app.staticTexts.matching(p).firstMatch.waitForExistence(timeout: timeout)
            || app.buttons.matching(p).firstMatch.exists
    }
    /// A label that reads exactly this (a tag such as MINING), not a sentence that merely contains the word.
    func tag(_ label: String, _ timeout: TimeInterval = 5) -> Bool { app.staticTexts[label].firstMatch.waitForExistence(timeout: timeout) }
    func button(_ label: String) -> XCUIElement { app.buttons[label].firstMatch }
    func tap(_ label: String, _ timeout: TimeInterval = 6) -> Bool {
        let b = button(label)
        if b.waitForExistence(timeout: timeout) { b.tap(); return true }
        let t = app.staticTexts[label].firstMatch
        if t.exists { t.tap(); return true }
        return false
    }
    func launch(terms: Bool) {
        app.launchArguments = terms ? ["-uitest", "-skipterms"] : ["-uitest"]
        app.launch()
    }
    func finish() {
        log("DONE " + (failures.isEmpty ? "all checks passed" : "\(failures.count) failed: " + failures.joined(separator: " | ")))
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: " | "))
    }

    // ---------- 1. first run, pairing screen, demo machine, every mode button, settings ----------
    func testEveryScreenOnTheDemo() {
        launch(terms: false)
        check("terms screen shows", text("Before you start"))
        check("terms: control starts off", text("Control starts off"))
        check("terms: at your own risk", text("At your own risk"))
        shot("01 terms")
        app.swipeUp()
        check("terms: I understand button", tap("I understand"))

        check("add PC: Scan the code", button("Scan the code").waitForExistence(timeout: 6))
        check("add PC: Paste pairing code", button("Paste pairing code").exists)
        check("add PC: Vast card", text("Only want to see your machines and earnings?"))
        shot("02 add a PC")

        // typing a PC that does not exist must fail cleanly
        if tap("Type it by hand") {
            let addr = app.textFields["Address (for example: 100.64.0.10)"]
            if addr.waitForExistence(timeout: 4) {
                addr.tap(); addr.typeText("10.255.255.1")
                let tok = app.textFields["Pairing token"]
                tok.tap(); tok.typeText("wrongtoken\n")
                _ = tap("Connect")
                check("by hand: unreachable PC is refused", text("Could not connect", 14))
                shot("03 by hand refused")
            } else { check("by hand: fields appear", false) }
        } else { check("by hand: opens", false) }

        // Vast: empty key, then a key Vast must reject (a real call to Vast with a made-up key)
        app.swipeUp()
        _ = tap("Connect Vast account")
        check("vast: empty key is refused", text("Paste your Vast API key first"))
        let key = app.secureTextFields["Vast API key"]
        if key.waitForExistence(timeout: 4) {
            key.tap(); key.typeText("not-a-real-key-remin-test\n")
            _ = tap("Connect Vast account")
            check("vast: made-up key is rejected by Vast", text("Vast did not accept this API key", 16) || text("Could not connect", 2))
            shot("04 vast rejected")
        } else { check("vast: key field appears", false) }

        // the demo machine
        app.swipeUp()
        check("demo: Try the demo button", tap("Try the demo"))
        check("demo: machine listed", text("Demo rig"))
        check("demo: shows RTX 4090", text("RTX 4090"))
        check("demo: shows RTX 3090", text("RTX 3090"))
        check("demo: starts watching only", tag("WATCHING ONLY"))
        shot("05 demo watching only")

        // control: cancel first, then accept
        _ = tap("Turn control on")
        check("control: confirmation shows the watts", text("between", 5))
        shot("06 control confirmation")
        _ = tap("Cancel")
        check("control: Cancel keeps watching only", text("WATCHING ONLY", 4))
        _ = tap("Turn control on")
        let confirm = app.buttons.matching(identifier: "Turn control on")
        if confirm.count > 0 { confirm.element(boundBy: confirm.count - 1).tap() }
        check("control: on starts in MINING OFF", tag("MINING OFF", 6))
        shot("07 control on, off mode")

        for (label, expect) in [("Silent", "Target 62"), ("Medium", "Target 68"), ("High", "Target 74")] {
            _ = tap(label)
            check("mode \(label): shows \(expect)", text(expect, 5))
            check("mode \(label): tag MINING", tag("MINING"))
            shot("08 mode " + label)
        }
        _ = tap("Off")
        check("mode Off: MINING OFF", tag("MINING OFF", 5))
        check("mode Off: says it earns nothing while free", text("Earns"))
        shot("09 mode off")

        // settings
        check("settings tab opens", tap("Settings"))
        check("settings: Your PCs", text("Your PCs"))
        check("settings: how Remin works", text("How Remin works") || text("What Remin does"))
        shot("10 settings")
        check("settings: turn control off", tap("Turn control off on Demo rig"))
        _ = tap("Machines")
        check("control off: back to watching only", text("WATCHING ONLY", 6))
        _ = tap("Settings")
        let row = app.staticTexts["Demo rig"].firstMatch
        if row.waitForExistence(timeout: 4) { row.swipeLeft(); _ = tap("Remove", 3) }
        check("remove PC: back to the pairing screen", button("Scan the code").waitForExistence(timeout: 6))
        shot("11 after remove")
        finish()
    }

    // ---------- 2. a pairing link that leads nowhere is refused with a message ----------
    func testBadPairingLink() {
        launch(terms: true)
        _ = button("Scan the code").waitForExistence(timeout: 6)
        XCUIDevice.shared.system.open(URL(string: "remin://pair?h=10.255.255.1:8790&t=abcdefgh&n=nowhere")!)
        acceptOpenPrompt()
        check("bad link: refused with a message", text("Could not connect", 16))
        shot("20 bad link")
        _ = tap("OK", 3)
        finish()
    }

    // ---------- 3. the real PCs, READ ONLY: pair by link, the other PC appears by itself ----------
    func testRealPCsReadOnly() {
        let link = ProcessInfo.processInfo.environment["REMIN_LINK"] ?? ""
        guard link.hasPrefix("remin://pair?") else { log("SKIP real PCs: no pairing link given"); return }
        launch(terms: true)
        _ = button("Scan the code").waitForExistence(timeout: 6)
        XCUIDevice.shared.system.open(URL(string: link)!)
        acceptOpenPrompt()
        check("real link: connected", text("Connected", 16))
        shot("30 real link connected")
        _ = tap("OK", 3)
        check("real PC: a GPU is listed", text("RTX", 12))
        check("real PC: watching only", text("WATCHING ONLY", 6))
        let second = NSPredicate(format: "label CONTAINS[c] 'WATCHING ONLY'")
        var found = false
        for _ in 0..<16 {                      // the second PC announces itself within about a minute
            if app.staticTexts.matching(second).count >= 2 { found = true; break }
            sleep(5)
        }
        check("real PCs: the second PC appeared by itself", found)
        check("real PCs: 4090 and 3090 both listed", text("RTX 4090", 3) && text("RTX 3090", 3))
        check("real PCs: activity shown", text("RENTED", 3) || text("MINING", 1) || text("IDLE", 1))
        shot("31 real PCs")
        app.swipeUp(); shot("32 real PCs lower")
        // Deliberately no tap on "Turn control on": these are real, rented machines.
        finish()
    }

    /// iOS asks "Open in Remin Host?" when a link is opened from outside the app.
    func acceptOpenPrompt() {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let open = board.buttons["Open"]
        if open.waitForExistence(timeout: 5) { open.tap() }
    }
}
