import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct ActivityEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let provider: ProviderID?
    public let message: String
    public let warning: Bool

    public init(date: Date, provider: ProviderID? = nil, message: String, warning: Bool = false) {
        self.id = UUID()
        self.date = date
        self.provider = provider
        self.message = message
        self.warning = warning
    }
}

public struct SavedState: Codable, Sendable {
    public let version: Int
    public var paused = false
    public var graceMinutes = 10
    public var monitorClaude = false
    /// A usage switch never turns into permission to send when a legacy
    /// job is removed or a plan gains a five-hour allowance. Optional for v1.
    public var monitors: Set<ProviderSource>?
    public var bindings: [ProviderID: String] = [:]
    public var history: [String: KickSchedule] = [:]
    public var activity: [ActivityEntry] = []

    public init() { version = 1 }

    public subscript(_ provider: ProviderID, _ account: String) -> KickSchedule {
        get { history[provider.rawValue + "/" + account] ?? KickSchedule() }
        set { history[provider.rawValue + "/" + account] = newValue }
    }

    mutating func record(_ entry: ActivityEntry) {
        activity.insert(entry, at: 0)
        if activity.count > 100 { activity.removeLast(activity.count - 100) }
    }

    mutating func interrupt(_ source: ProviderSource? = nil) {
        for provider in ProviderID.allCases where source == nil || provider.source == source {
            if let account = bindings[provider] { self[provider, account].interrupt() }
        }
    }
}

public enum StoreError: Error, Equatable {
    case alreadyRunning, cannotAccess, invalidState
}

@MainActor
public protocol StateStoring: AnyObject {
    func load() throws -> SavedState
    func save(_ state: SavedState) throws
}

/// A lifetime lock prevents two app copies from submitting the same kickoff.
/// A corrupt or newer state file is never replaced by an empty history.
@MainActor
public final class StateStore: StateStoring {
    private let url: URL
    private let lock: Int32

    public static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/WindowKicker", directoryHint: .isDirectory)
    }

    public init(directory: URL = StateStore.directory) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(directory.appending(path: "runner.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw StoreError.cannotAccess }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK
            close(fd)
            throw busy ? StoreError.alreadyRunning : StoreError.cannotAccess
        }
        self.url = directory.appending(path: "state.json")
        self.lock = fd
    }

    deinit { close(lock) }

    public func load() throws -> SavedState {
        guard FileManager.default.fileExists(atPath: url.path) else { return SavedState() }
        let data = try Data(contentsOf: url)
        guard var state = try? JSONDecoder().decode(SavedState.self, from: data),
              state.version == 1, (0...60).contains(state.graceMinutes),
              state.bindings[.claude] == nil, state.activity.count <= 100,
              state.monitors?.allSatisfy({ $0 != .claude && state.bindings[$0.primary] == nil }) != false,
              state.bindings.values.allSatisfy({ !$0.isEmpty }) else {
            throw StoreError.invalidState
        }
        state.interrupt()
        return state
    }

    public func save(_ state: SavedState) throws {
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

@MainActor
public final class MemoryStore: StateStoring {
    public private(set) var state: SavedState
    public init(_ state: SavedState = SavedState()) { self.state = state }
    public func load() throws -> SavedState { state }
    public func save(_ state: SavedState) throws { self.state = state }
}
