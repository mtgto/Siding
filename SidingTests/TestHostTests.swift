import AppKit
import Testing
@testable import Siding

/// テストのホストとして起動したアプリは SidingApp を動かさない (本物の設定・トークン・GitHub に触らないため)
struct TestHostTests {
    @Test @MainActor func hostHasNoMainWindow() {
        #expect(!NSApp.windows.contains { $0.identifier?.rawValue == SidingApp.mainWindowID })
    }
}
