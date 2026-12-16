import Foundation

#if os(macOS)
import IOKit.pwr_mgt
#elseif canImport(UIKit)
import UIKit
#endif

@MainActor
public final class StreamAwakeAssertion {
    #if os(macOS)
    private var assertionID: IOPMAssertionID = 0
    private var hasAssertion = false
    #endif

    public init() {}

    public func acquire() {
        #if os(macOS)
        guard !hasAssertion else { return }
        var id: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "PrismPlay active game stream" as CFString,
            &id
        )
        if status == kIOReturnSuccess {
            assertionID = id
            hasAssertion = true
        }
        #elseif os(iOS) || os(tvOS)
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
    }

    public func release() {
        #if os(macOS)
        guard hasAssertion else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        hasAssertion = false
        #elseif os(iOS) || os(tvOS)
        UIApplication.shared.isIdleTimerDisabled = false
        #endif
    }
}
