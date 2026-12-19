import AppKit

/// Asks on the Mac before a new phone gets control. Knowing the pairing code isn't enough on its own:
/// someone has to be at the Mac and choose Allow.
enum PairApproval {
    private static var asking = false

    /// Main thread only. Calls back with false if the prompt is refused, ignored for a minute, or
    /// another phone is already waiting.
    static func ask(name: String, ip: String, done: @escaping (Bool) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        #if DEBUG
        if let answer = ProcessInfo.processInfo.environment["REACH_TEST_APPROVE"] { done(answer == "allow"); return } // local tests only
        #endif
        guard !asking else { done(false); return }
        asking = true
        let alert = NSAlert()
        alert.messageText = "Allow “\(name)” to control this Mac?"
        alert.informativeText = """
        A device at \(ip) entered Reach's pairing code. If you allow it, it can see your screen and use \
        the keyboard and mouse.

        Only choose Allow if this is the device you're setting up right now.
        """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Don't Allow")   // the default: pressing Return doesn't allow
        alert.addButton(withTitle: "Allow")
        alert.window.level = .floating
        // Nobody answering counts as no.
        let timer = Timer(timeInterval: 60, repeats: false) { _ in NSApp.abortModal() }
        RunLoop.main.add(timer, forMode: .modalPanel)
        NSApp.activate()
        let answer = alert.runModal()
        timer.invalidate()
        asking = false
        done(answer == .alertSecondButtonReturn)
    }
}
