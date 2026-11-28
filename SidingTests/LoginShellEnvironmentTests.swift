import Foundation
import Testing
@testable import Siding

struct LoginShellEnvironmentTests {
    @Test func parsesEnvAfterMarker() {
        let output = "Welcome to zsh!\nlast login\(LoginShellEnvironment.marker)A=1\0PATH=/bin:/usr/bin\0"
        #expect(LoginShellEnvironment.parse(output) == ["A": "1", "PATH": "/bin:/usr/bin"])
    }

    @Test func valueMayContainEquals() {
        let output = "\(LoginShellEnvironment.marker)X=a=b\0"
        #expect(LoginShellEnvironment.parse(output) == ["X": "a=b"])
    }

    @Test func valueMayContainNewlines() {
        let output = "\(LoginShellEnvironment.marker)X=line1\nline2\0Y=2\0"
        #expect(LoginShellEnvironment.parse(output) == ["X": "line1\nline2", "Y": "2"])
    }

    @Test func returnsNilWithoutMarker() {
        #expect(LoginShellEnvironment.parse("A=1\0B=2\0") == nil)
    }
}
