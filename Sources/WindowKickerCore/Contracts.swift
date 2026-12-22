import Foundation

public enum ProviderID: String, CaseIterable, Codable, Sendable, Identifiable {
    case codex, gemini, partners, claude
    public var id: Self { self }
    public var source: ProviderSource {
        switch self {
        case .codex: .codex
        case .gemini, .partners: .antigravity
        case .claude: .claude
        }
    }

    /// A model must also appear in the corresponding CLI's current list.
    func allows(model: String) -> Bool {
        switch self {
        case .codex: model == "gpt-6-luna"
        case .gemini: model == "gemini-4-hydrogen-low"
        case .partners:
            !model.contains("claude") &&
                model.range(of: #"^gpt-[0-9]+(?:\.[0-9]+)?(?:-[a-z0-9]+)*\z"#, options: .regularExpression) != nil
        case .claude: false
        }
    }
}

public enum ProviderSource: String, CaseIterable, Codable, Sendable {
    case codex, antigravity, claude
    /// One switch per subscription. Antigravity's other allowance is shown in its disclosure.
    public var primary: ProviderID {
        switch self {
        case .codex: .codex
        case .antigravity: .gemini
        case .claude: .claude
        }
    }
    public var providers: [ProviderID] { ProviderID.allCases.filter { $0.source == self } }
    public var executable: String {
        switch self {
        case .codex: "codex"
        case .antigravity: "agy"
        case .claude: "codexbar"
        }
    }
}

public struct QuotaWindow: Equatable, Sendable {
    /// Fraction remaining from zero (exhausted) to one (unused).
    public let remaining: Double
    public let resetsAt: Date?
    public init(remaining: Double, resetsAt: Date?) {
        self.remaining = remaining
        self.resetsAt = resetsAt
    }
}

public enum ProviderIssue: String, Error, Equatable, Sendable {
    case missingTool, signIn, identity, invalidUsage, unavailable, timeout, unsupportedModel
    case accountChanged, rejected, unconfirmed, cancelled
}

public struct ProviderReading: Equatable, Sendable {
    public let provider: ProviderID
    public let observedAt: Date
    /// A one-way account fingerprint. Never use raw identity or credential material.
    public let accountID: String?
    public let session: QuotaWindow?
    public let weekly: QuotaWindow?
    public let model: String?
    public let issue: ProviderIssue?

    public init(provider: ProviderID, observedAt: Date, accountID: String? = nil,
                session: QuotaWindow? = nil, weekly: QuotaWindow? = nil,
                model: String? = nil, issue: ProviderIssue? = nil) {
        self.provider = provider
        self.observedAt = observedAt
        self.accountID = accountID
        self.session = session
        self.weekly = weekly
        self.model = model
        self.issue = issue
    }
}

public protocol QuotaReader: Sendable {
    func read(_ source: ProviderSource) async -> [ProviderReading]
}

public protocol QuotaGateway: QuotaReader {
    func readUsage(_ source: ProviderSource) async -> [ProviderReading]
    func send(_ reading: ProviderReading) async throws
    func send(_ reading: ProviderReading, verifying schedule: KickSchedule) async throws
}

public extension QuotaGateway {
    func readUsage(_ source: ProviderSource) async -> [ProviderReading] { await read(source) }
    func send(_ reading: ProviderReading, verifying schedule: KickSchedule) async throws {
        try await send(reading)
    }
}

public struct CLIRequest: Sendable {
    public let executable: URL
    public let arguments: [String]
    public let timeout: TimeInterval
    /// Optional Codex JSONL request sequence. Keep stdin open until the final response.
    public let input: Data?
    public let finalResponseID: Int?

    public init(executable: URL, arguments: [String], timeout: TimeInterval = 30,
                input: Data? = nil, finalResponseID: Int? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.timeout = timeout
        self.input = input
        self.finalResponseID = finalResponseID
    }
}

public struct CLIResult: Sendable {
    public let status: Int32
    public let output: Data
    public let errors: Data
    public init(status: Int32, output: Data, errors: Data = Data()) {
        self.status = status
        self.output = output
        self.errors = errors
    }
}

public protocol CLIExecuting: Sendable {
    func run(_ request: CLIRequest) async throws -> CLIResult
}
