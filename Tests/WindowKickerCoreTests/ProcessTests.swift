import Foundation
import Testing
@testable import WindowKickerCore

struct ProcessTests {
    private func shell(_ command: String, timeout: TimeInterval = 3) -> CLIRequest {
        CLIRequest(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", command], timeout: timeout)
    }

    @Test func capturesBothStreamsAndExitStatus() async throws {
        let result = try await LocalCLI().run(shell("printf output; printf error >&2; exit 7"))
        #expect(result.status == 7)
        #expect(String(decoding: result.output, as: UTF8.self) == "output")
        #expect(String(decoding: result.errors, as: UTF8.self) == "error")
    }

    @Test func closesOrdinaryInput() async throws {
        let result = try await LocalCLI().run(CLIRequest(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], input: Data("hello".utf8)))
        #expect(result.output == Data("hello".utf8))
    }

    @Test func timeoutKillsChildWithInheritedPipes() async throws {
        let start = ContinuousClock.now
        do {
            _ = try await LocalCLI().run(shell("sleep 30 & wait", timeout: 0.1))
            Issue.record("Expected timeout")
        } catch let issue as ProviderIssue { #expect(issue == .timeout) }
        #expect(start.duration(to: .now) < .seconds(3))
    }

    @Test func exitedParentDoesNotLeaveInheritedPipesOpen() async throws {
        let start = ContinuousClock.now
        let result = try await LocalCLI().run(shell("sleep 30 & exit 0"))
        #expect(result.status == 0)
        #expect(start.duration(to: .now) < .seconds(2))
    }

    @Test func cancellationKillsChildWithInheritedPipes() async throws {
        let task = Task { try await LocalCLI().run(shell("sleep 30 & wait")) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do { _ = try await task.value; Issue.record("Expected cancellation") }
        catch let issue as ProviderIssue { #expect(issue == .cancelled) }
    }

    @Test func waitsForAllJSONRepliesBeforeClosingInput() async throws {
        let input = Data("{\"id\":1}\n{\"id\":2}\n{\"id\":3}\n".utf8)
        // Emit the final ID first; the other replies must still be captured before EOF.
        let command = "read a; read b; read c; printf '%s\\n' '{\"id\":3,\"result\":{}}'; (sleep 0.05; printf '%s\\n' '{\"id\":1,\"result\":{}}' '{\"id\":2,\"result\":{}}') & cat >/dev/null; printf done; wait"
        let result = try await LocalCLI().run(CLIRequest(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", command], timeout: 3, input: input, finalResponseID: 3))
        #expect(result.status == 0)
        #expect(String(decoding: result.output, as: UTF8.self).hasSuffix("done"))
    }

    @Test func outputLimitFailsSafely() async throws {
        do {
            _ = try await LocalCLI().run(shell("/usr/bin/yes x", timeout: 5))
            Issue.record("Expected bounded output failure")
        } catch let issue as ProviderIssue { #expect(issue == .unavailable) }
    }

    @Test func rejectsUnsafeOrMissingExecutable() async throws {
        #expect(LocalCLI.locate("../sh") == nil)
        #expect(LocalCLI.locate("/bin/sh") == nil)
        #expect(LocalCLI.locate("sh")?.path.hasPrefix("/") == true)
        do {
            _ = try await LocalCLI().run(CLIRequest(executable: URL(fileURLWithPath: "/nonexistent-window-kicker"), arguments: []))
            Issue.record("Expected missing executable")
        } catch let issue as ProviderIssue { #expect(issue == .missingTool) }
    }

    @Test func suppliesIsolatedDirectoryAndFiltersOverrides() async throws {
        let result = try await LocalCLI().run(shell("pwd; printf '%s' \"${OPENAI_API_KEY-unset}:${CODEX_HOME-unset}\""))
        let text = String(decoding: result.output, as: UTF8.self)
        #expect(text.contains("window-kicker-"))
        #expect(text.hasSuffix("unset:unset"))
    }
}
