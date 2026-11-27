import Foundation
import Testing
@testable import EnsembleKit

/// The port field in Settings, Remote.
@Suite struct RemotePortTests {
    @Test func readsAPortAndIgnoresSpacesAroundIt() {
        #expect(RemotePort.parse("47823") == 47823)
        #expect(RemotePort.parse("  8080 ") == 8080)
        #expect(RemotePort.parse("8080\n") == 8080)
    }

    @Test func theEndsOfTheRangeAreAllowedAndOnePastThemIsNot() {
        #expect(RemotePort.parse("1024") == 1024)
        #expect(RemotePort.parse("65535") == 65535)
        #expect(RemotePort.parse("1023") == nil)
        #expect(RemotePort.parse("65536") == nil)
        #expect(RemotePort.parse("80") == nil)
    }

    @Test func anythingThatIsNotAWholeNumberIsRefused() {
        for text in ["", "   ", "port", "80a0", "8080.5", "-8080", "+8080", "8 080", "99999999999999999999"] {
            #expect(RemotePort.parse(text) == nil, "\(text)")
        }
    }

    @Test func theRuleNamesTheRange() {
        #expect(RemotePort.rule == "The port must be a whole number from 1024 to 65535.")
    }
}
