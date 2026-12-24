import Foundation

enum OrbFront: Equatable { case previous, target }

protocol OrbFocusDriver: OrbPageDriver {
    var expected: OrbFront { get set }
    func direct() throws -> OrbAXQuota
    func foreground() throws -> OrbFront
    func request(_ destination: OrbFront) throws -> Bool
    func waitForFocus() throws
    func verifyWindow() throws
}

enum OrbFocusRead {
    // Navigation is permitted only on a positive "no model page" probe.
    // A failed parse, conflicting readings or a disappearing page never
    // falls through to an action. Do not require a background AX focus.
    static func run(_ driver: OrbFocusDriver) throws -> OrbAXQuota {
        func checkFront() throws {
            try Task.checkCancellation()
            guard try driver.foreground() == driver.expected else { throw OrbAXError.activity }
        }
        try checkFront()
        let first: OrbAXQuota
        do { first = try driver.direct() }
        catch OrbAXError.noOpenModel {
            try checkFront()
            // A late accessibility update can expose Models without a
            // switch. Probe once more, without retrying any UI action.
            try driver.pause()
            try checkFront()
            do { first = try driver.direct() }
            catch OrbAXError.noOpenModel {
                try checkFront()
                var reading = try navigate(driver)
                if reading.path == nil { reading.path = .temporary }
                return reading
            }
        }
        try checkFront()
        try driver.waitForFocus()
        try checkFront()
        var second:OrbAXQuota
        do { second = try driver.direct() }
        catch OrbAXError.noOpenModel { throw OrbAXError.diagnostic(.changedPage) }
        try checkFront()
        guard first.values == second.values else { throw OrbAXError.ambiguous }
        guard second.reading(at:second.readAt).percent != nil else { throw OrbAXError.incomplete }
        second.path = .direct
        return second
    }

    private static func navigate(_ driver: OrbFocusDriver) throws -> OrbAXQuota {
        func transition(to destination: OrbFront) throws {
            let failure: OrbAXError = destination == .target ? .activation : .focusRestore
            try driver.check()
            guard try driver.request(destination) else { throw failure }
            var seen = false
            for _ in 0..<20 {
                try driver.waitForFocus()
                if try driver.foreground() == destination {
                    if seen {
                        driver.expected = destination
                        try driver.check()
                        try driver.verifyWindow()
                        return
                    }
                    seen = true
                } else if seen {
                    throw OrbAXError.activity
                }
            }
            throw failure
        }

        func readInFront() throws -> OrbAXQuota {
            // Check identity, origin and closed state twice *in the foreground*
            // before any AXPress. Never take ownership of an existing overlay.
            let initial = try driver.page()
            if initial == .models {
                // Chromium may publish its Models route only after activation.
                // Re-probe passively and never toggle, close or own this overlay.
                do {
                    let first = try driver.direct()
                    try driver.pause()
                    guard try driver.page() == .models else { throw OrbAXError.diagnostic(.changedPage) }
                    var second = try driver.direct()
                    guard first.values == second.values else { throw OrbAXError.ambiguous }
                    guard second.reading(at:second.readAt).percent != nil else { throw OrbAXError.incomplete }
                    guard try driver.page() == .models else { throw OrbAXError.diagnostic(.changedPage) }
                    try driver.verifyWindow()
                    second.path = .foreground
                    return second
                } catch OrbAXError.noOpenModel { throw OrbAXError.diagnostic(.changedPage) }
            }
            guard initial == .closed else { throw OrbAXError.diagnostic(.otherSettings) }
            try driver.pause()
            guard try driver.page() == .closed else { throw OrbAXError.diagnostic(.notReady) }
            let result = try OrbPageRead.run(driver,requireClosed:true)
            try driver.pause()
            guard try driver.page() == .closed else { throw OrbAXError.restore }
            try driver.verifyWindow()
            return result
        }

        try driver.check()
        try driver.verifyWindow()
        if driver.expected == .target { return try readInFront() }
        try transition(to:.target)
        let result: Result<OrbAXQuota,Error>
        do { result = .success(try readInFront()) }
        catch let issue as OrbAXError where issue.stopsActions { throw issue }
        catch is CancellationError { throw CancellationError() }
        catch { result = .failure(error) }

        // Only inspect window identity after returning. The web tree may be
        // suspended by Chromium as soon as it goes into the background.
        do {
            try transition(to:.previous)
            try driver.check()
            try driver.verifyWindow()
        } catch let issue as OrbAXError where issue.stopsActions { throw issue }
          catch is CancellationError { throw CancellationError() }
          catch { throw OrbAXError.recoveryFailure(result,cleanup:error,focus:true) }
        return try result.get()
    }
}
