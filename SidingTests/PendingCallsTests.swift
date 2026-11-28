import Testing
@testable import Siding

struct PendingCallsTests {
    @Test func keepsLastPerKindAndDrainsInKindOrder() {
        var calls = PendingCalls<String>()
        calls.set(.findings, "findings 1")
        calls.set(.content, "content")
        calls.set(.findings, "findings 2")
        #expect(calls.drain() == ["content", "findings 2"])
    }

    @Test func drainEmpties() {
        var calls = PendingCalls<String>()
        calls.set(.reveal, "reveal")
        calls.set(.options, "options")
        #expect(calls.drain() == ["options", "reveal"])
        #expect(calls.drain().isEmpty)
    }

    @Test func contentDropsOlderFindingsAndReveal() {
        var calls = PendingCalls<String>()
        calls.set(.reveal, "reveal")
        calls.set(.findings, "findings")
        calls.set(.content, "content")
        #expect(calls.drain() == ["content"])
    }
}
