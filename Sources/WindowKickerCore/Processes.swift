import Foundation
import Darwin

/// Runs local tools without changing the application's directory or environment.
public struct LocalCLI: CLIExecuting {
    public init() {}

    private static var searchDirectories: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                home + "/.volta/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    }

    public static func locate(_ name: String) -> URL? {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else { return nil }
        return searchDirectories.lazy.compactMap { executable(URL(fileURLWithPath: $0).appendingPathComponent(name)) }.first
    }

    private static func executable(_ url: URL) -> URL? {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.contains("\0") else { return nil }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &directory),
              !directory.boolValue, FileManager.default.isExecutableFile(atPath: resolved.path) else { return nil }
        return resolved
    }

    public func run(_ request: CLIRequest) async throws -> CLIResult {
        let cancellation = ProcessCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do { continuation.resume(returning: try Self.execute(request, cancellation: cancellation)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { cancellation.cancel() }
    }

    private static func execute(_ request: CLIRequest, cancellation: ProcessCancellation) throws -> CLIResult {
        if cancellation.isCancelled { throw ProviderIssue.cancelled }
        guard let tool = executable(request.executable) else { throw ProviderIssue.missingTool }
        guard request.timeout.isFinite, request.timeout > 0,
              request.arguments.allSatisfy({ !$0.contains("\0") }) else { throw ProviderIssue.unavailable }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("window-kicker-" + UUID().uuidString)
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700]) }
        catch { throw ProviderIssue.unavailable }
        defer { try? FileManager.default.removeItem(at: directory) }

        var descriptors: [Int32] = []
        defer { for fd in descriptors where fd >= 0 { Darwin.close(fd) } }
        func makePipe() throws -> [Int32] {
            var fds: [Int32] = [-1, -1]
            guard pipe(&fds) == 0 else { throw ProviderIssue.unavailable }
            descriptors.append(contentsOf: fds)
            for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
            return fds
        }
        let input = try makePipe(), output = try makePipe(), errors = try makePipe()
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw ProviderIssue.unavailable }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { throw ProviderIssue.unavailable }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
              posix_spawn_file_actions_addchdir_np(&actions, directory.path) == 0 else { throw ProviderIssue.unavailable }
        for (fd, target) in [(input[0], STDIN_FILENO), (output[1], STDOUT_FILENO), (errors[1], STDERR_FILENO)] {
            guard posix_spawn_file_actions_adddup2(&actions, fd, target) == 0 else { throw ProviderIssue.unavailable }
        }
        for fd in descriptors {
            guard posix_spawn_file_actions_addclose(&actions, fd) == 0 else { throw ProviderIssue.unavailable }
        }
        // Explicit allowlist excludes API keys, billing selection, proxy and provider configuration overrides.
        let inherited = ProcessInfo.processInfo.environment
        var environment = inherited.filter { ["HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR"].contains($0.key) }
        environment["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        environment["PATH"] = searchDirectories.joined(separator: ":")
        let argv = ([tool.path] + request.arguments).map { strdup($0) }
        let envp = environment.sorted(by: { $0.key < $1.key }).map { strdup($0.key + "=" + $0.value) }
        defer { for pointer in argv + envp { free(pointer) } }
        let pid = try cancellation.launch { pid in
            (argv + [nil]).withUnsafeBufferPointer { args in
                (envp + [nil]).withUnsafeBufferPointer { env in
                    posix_spawn(&pid, tool.path, &actions, &attributes, args.baseAddress!, env.baseAddress!)
                }
            }
        }
        func closeFD(_ fd: Int32) {
            if let index = descriptors.firstIndex(of: fd) { Darwin.close(fd); descriptors[index] = -1 }
        }
        closeFD(input[0]); closeFD(output[1]); closeFD(errors[1])
        for fd in [input[1], output[0], errors[0]] { _ = fcntl(fd, F_SETFL, O_NONBLOCK) }
        _ = fcntl(input[1], F_SETNOSIGPIPE, 1)
        var reaped = false
        // SIGKILL reaches descendants even if the original process exited with pipes inherited.
        defer {
            cancellation.endGroup()
            if !reaped { var status: Int32 = 0; while waitpid(pid, &status, 0) < 0 && errno == EINTR {} }
        }
        let started = DispatchTime.now().uptimeNanoseconds
        var out = Data(), err = Data(), line = Data()
        let limit = 1_048_576
        var expected = Set<Int>()
        if let final = request.finalResponseID {
            guard let data = request.input else { throw ProviderIssue.unavailable }
            for part in data.split(separator: 10) {
                if let object = try? JSONSerialization.jsonObject(with: Data(part)) as? [String: Any],
                   let id = numericID(object["id"]) { expected.insert(id) }
            }
            guard expected.contains(final) else { throw ProviderIssue.unavailable }
        }
        var received = Set<Int>()
        let payload = request.input ?? Data()
        var offset = 0, stdinOpen = true, stdoutOpen = true, stderrOpen = true
        var status: Int32 = 0
        while true {
            if cancellation.isCancelled { throw ProviderIssue.cancelled }
            if Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000_000 >= request.timeout { throw ProviderIssue.timeout }
            if stdinOpen && offset == payload.count && (request.finalResponseID == nil || expected.isSubset(of: received)) {
                closeFD(input[1]); stdinOpen = false
            }
            if stdinOpen && offset < payload.count {
                let count = payload.withUnsafeBytes { bytes in Darwin.write(input[1], bytes.baseAddress!.advanced(by: offset), min(16_384, payload.count - offset)) }
                if count > 0 { offset += count }
                else if count < 0 && errno != EAGAIN && errno != EINTR { closeFD(input[1]); stdinOpen = false }
            }
            for (fd, isOutput) in [(output[0], true), (errors[0], false)] {
                guard isOutput ? stdoutOpen : stderrOpen else { continue }
                var buffer = [UInt8](repeating: 0, count: 16_384)
                // One bounded read per stream per turn prevents a noisy child starving cancellation.
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count > 0 {
                    let data = Data(buffer.prefix(count))
                    if isOutput {
                        guard out.count + count <= limit else { throw ProviderIssue.unavailable }
                        out.append(data)
                        if request.finalResponseID != nil {
                            line.append(data)
                            while let newline = line.firstIndex(of: 10) {
                                let record = Data(line[..<newline]); line.removeSubrange(...newline)
                                if let object = try? JSONSerialization.jsonObject(with: record) as? [String: Any],
                                   let id = numericID(object["id"]), object["result"] != nil || object["error"] != nil { received.insert(id) }
                            }
                        }
                    } else {
                        guard err.count + count <= limit else { throw ProviderIssue.unavailable }
                        err.append(data)
                    }
                } else if count == 0 {
                    closeFD(fd)
                    if isOutput { stdoutOpen = false } else { stderrOpen = false }
                } else if errno != EAGAIN && errno != EINTR { throw ProviderIssue.unavailable }
            }
            if !reaped {
                let result = waitpid(pid, &status, WNOHANG)
                if result == pid { reaped = true; cancellation.endGroup() }
                else if result < 0 && errno != EINTR { throw ProviderIssue.unavailable }
            }
            if reaped && !stdoutOpen && !stderrOpen { break }
            var pause = timespec(tv_sec: 0, tv_nsec: 5_000_000)
            nanosleep(&pause, nil)
        }
        // Darwin's wait status encoding; signal termination is always a nonzero CLI result.
        let signal = status & 0x7f
        let exitCode = signal == 0 ? (status >> 8) & 0xff : 128 + signal
        return CLIResult(status: exitCode, output: out, errors: err)
    }

    private static func numericID(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue == Double(number.intValue) else { return nil }
        return number.intValue
    }
}

private final class ProcessCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var group: pid_t?
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func launch(_ spawn: (inout pid_t) -> Int32) throws -> pid_t {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { throw ProviderIssue.cancelled }
        var child: pid_t = 0
        guard spawn(&child) == 0, child > 0 else { throw ProviderIssue.unavailable }
        group = child
        return child
    }

    func cancel() {
        lock.lock()
        cancelled = true
        stopGroup()
        lock.unlock()
    }

    func endGroup() {
        lock.lock()
        stopGroup()
        lock.unlock()
    }

    private func stopGroup() {
        if let group { _ = kill(-group, SIGKILL) }
        group = nil
    }
}
