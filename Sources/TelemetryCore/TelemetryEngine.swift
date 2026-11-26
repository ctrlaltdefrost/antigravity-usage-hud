import Combine
import Foundation

@MainActor
public final class TelemetryEngine: ObservableObject {
    private static let pinnedProjectDefaultsKey = "com.antigravity.hud.pinnedProjectId"
    private static let calibratedQuotasDefaultsKey = "com.antigravity.hud.calibratedQuotas"
    private static let autoSyncEnabledDefaultsKey = "com.antigravity.hud.autoSyncEnabled"
    private static let autoSyncIntervalSeconds: TimeInterval = 300.0

    @Published public private(set) var snapshot: TelemetrySnapshot
    @Published public private(set) var pinnedProjectId: String?
    @Published public private(set) var calibratedQuotas: [QuotaBucketSnapshot]
    @Published public private(set) var isAutoSyncing: Bool = false
    @Published public var autoSyncEnabled: Bool {
        didSet {
            userDefaults.set(autoSyncEnabled, forKey: Self.autoSyncEnabledDefaultsKey)
        }
    }
    @Published public private(set) var lastAutoSyncStatus: String?

    public let summaryReader: SQLiteSummaryReader
    public let transcriptReader: TranscriptReader
    public let statusLineBridge: StatusLineBridge
    private let userDefaults: UserDefaults
    private var pollTimer: Timer?
    private var lastAutoSyncAttemptDate: Date = .distantPast
    private let allowAutoSyncProcessSpawn: Bool

    public init(
        summaryReader: SQLiteSummaryReader = SQLiteSummaryReader(),
        transcriptReader: TranscriptReader = TranscriptReader(),
        statusLineBridge: StatusLineBridge = StatusLineBridge(),
        userDefaults: UserDefaults = .standard,
        autoRefreshOnInit: Bool = true
    ) {
        self.summaryReader = summaryReader
        self.transcriptReader = transcriptReader
        self.statusLineBridge = statusLineBridge
        self.userDefaults = userDefaults
        self.allowAutoSyncProcessSpawn = autoRefreshOnInit

        if userDefaults.object(forKey: Self.autoSyncEnabledDefaultsKey) != nil {
            self.autoSyncEnabled = userDefaults.bool(forKey: Self.autoSyncEnabledDefaultsKey)
        } else {
            self.autoSyncEnabled = true
        }

        self.pinnedProjectId = userDefaults.string(forKey: Self.pinnedProjectDefaultsKey)
        if let data = userDefaults.data(forKey: Self.calibratedQuotasDefaultsKey),
           let decoded = try? JSONDecoder().decode([QuotaBucketSnapshot].self, from: data) {
            self.calibratedQuotas = decoded
        } else {
            self.calibratedQuotas = []
        }

        self.snapshot = TelemetrySnapshot.empty()

        if autoRefreshOnInit {
            refreshNow()
        }
    }

    public func startPolling(interval: TimeInterval = 2.5) {
        stopPolling()
        refreshNow()
        maybeTriggerPeriodicAutoSync(now: Date())
        let safeInterval = max(0.5, interval)
        pollTimer = Timer.scheduledTimer(withTimeInterval: safeInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = Date()
                self.refreshNow(now: now)
                self.maybeTriggerPeriodicAutoSync(now: now)
            }
        }
    }

    public func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    public func syncCLIQuotaNow() {
        guard !isAutoSyncing else { return }
        isAutoSyncing = true
        lastAutoSyncStatus = "Syncing CLI..."
        lastAutoSyncAttemptDate = Date()

        let bridge = statusLineBridge
        Task { @MainActor [weak self] in
            let result = await QuotaAutoSync.sync(statusLineBridge: bridge)
            guard let self else { return }
            self.isAutoSyncing = false
            self.lastAutoSyncStatus = result.statusDescription
            self.refreshNow()
        }
    }

    private func maybeTriggerPeriodicAutoSync(now: Date) {
        guard allowAutoSyncProcessSpawn, autoSyncEnabled, !isAutoSyncing else { return }
        guard now.timeIntervalSince(lastAutoSyncAttemptDate) >= Self.autoSyncIntervalSeconds else { return }

        if let attrs = try? FileManager.default.attributesOfItem(atPath: statusLineBridge.snapshotPath),
           let mtime = attrs[.modificationDate] as? Date,
           now.timeIntervalSince(mtime) < Self.autoSyncIntervalSeconds {
            return
        }

        guard QuotaAutoSync.resolveAgyExecutablePath() != nil else { return }
        syncCLIQuotaNow()
    }

    public func pinProject(_ id: String?) {
        let normalized = id?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalized, !normalized.isEmpty {
            pinnedProjectId = normalized
            userDefaults.set(normalized, forKey: Self.pinnedProjectDefaultsKey)
        } else {
            pinnedProjectId = nil
            userDefaults.removeObject(forKey: Self.pinnedProjectDefaultsKey)
        }
        refreshNow()
    }

    public func setCalibratedQuota(
        id: String,
        label: String,
        remainingFraction: Double,
        resetHours: Double
    ) {
        let now = Date()
        let clampedFraction = min(max(remainingFraction, 0.0), 1.0)
        let resetSecs = max(0.0, resetHours * 3600.0)
        let resetDate = now.addingTimeInterval(resetSecs)

        let updatedBucket = QuotaBucketSnapshot(
            id: id,
            label: label,
            remainingFraction: clampedFraction,
            resetTime: resetDate,
            resetInSeconds: resetSecs,
            sourceBadge: "CALIBRATED",
            lastUpdated: now
        )

        if let idx = calibratedQuotas.firstIndex(where: { $0.id == id }) {
            calibratedQuotas[idx] = updatedBucket
        } else {
            calibratedQuotas.append(updatedBucket)
        }

        persistCalibratedQuotas()
        refreshNow(now: now)
    }

    public func clearCalibratedQuotas() {
        calibratedQuotas.removeAll()
        userDefaults.removeObject(forKey: Self.calibratedQuotasDefaultsKey)
        refreshNow()
    }

    @discardableResult
    public func toggleCLIStatusLineHook() -> Bool {
        if statusLineBridge.isCLIStatusLineHookInstalled() {
            _ = try? statusLineBridge.uninstallCLIStatusLineHook()
        } else {
            _ = try? statusLineBridge.installCLIStatusLineHook()
        }
        let installed = statusLineBridge.isCLIStatusLineHookInstalled()
        refreshNow()
        return installed
    }

    public func refreshNow() {
        refreshNow(now: Date())
    }

    public func refreshNow(now: Date) {
        let summaries = summaryReader.readAllSummaries()
        let turns = transcriptReader.poll(now: now)

        let window5h = TranscriptReader.computeWindowMetrics(
            turns: turns,
            windowDuration: 5.0 * 3600.0,
            now: now
        )
        let window24h = TranscriptReader.computeWindowMetrics(
            turns: turns,
            windowDuration: 24.0 * 3600.0,
            now: now
        )
        let window7d = TranscriptReader.computeWindowMetrics(
            turns: turns,
            windowDuration: 7.0 * 24.0 * 3600.0,
            now: now
        )

        let projects = PriorityAdvisor.buildProjectSpends(
            summaries: summaries,
            turns: turns,
            pinnedProjectId: pinnedProjectId,
            now: now
        )

        let activeAgents = PriorityAdvisor.buildActiveAgentPulses(
            summaries: summaries,
            turns: turns,
            latestTurnLookup: { [transcriptReader] convId in
                transcriptReader.latestTurn(forConversationId: convId)
            }
        )

        let cliPayload = statusLineBridge.readSnapshot(now: now)
        let hookInstalled = statusLineBridge.isCLIStatusLineHookInstalled()

        let resolvedQuotas = buildResolvedQuotas(
            cliPayload: cliPayload,
            window5h: window5h,
            turns: turns,
            now: now
        )

        let alerts = PriorityAdvisor.evaluate(
            projects: projects,
            pinnedProjectId: pinnedProjectId,
            window5h: window5h,
            activeAgents: activeAgents,
            quotas: resolvedQuotas
        )

        snapshot = TelemetrySnapshot(
            generatedAt: now,
            window5h: window5h,
            window24h: window24h,
            window7d: window7d,
            projects: projects,
            activeAgents: activeAgents,
            quotas: resolvedQuotas,
            activeModelName: cliPayload?.modelDisplayName,
            cliAgentState: cliPayload?.agentState,
            cliContextUsedPercent: cliPayload?.contextUsedPercentage,
            planTier: cliPayload?.planTier,
            alerts: alerts,
            pinnedProjectId: pinnedProjectId,
            hookInstalled: hookInstalled
        )
    }

    private func buildResolvedQuotas(
        cliPayload: StatusLinePayload?,
        window5h: WindowMetrics,
        turns: [TurnRecord],
        now: Date
    ) -> [QuotaBucketSnapshot] {
        var result: [QuotaBucketSnapshot] = []

        if let cliQuotas = cliPayload?.quotas, !cliQuotas.isEmpty {
            result.append(contentsOf: cliQuotas)
        }

        for calibrated in calibratedQuotas {
            var adjusted = calibrated
            if let resetTime = calibrated.resetTime {
                let remainingSecs = resetTime.timeIntervalSince(now)
                if remainingSecs <= 0 {
                    adjusted.remainingFraction = 1.0
                    adjusted.resetInSeconds = 0.0
                } else {
                    adjusted.resetInSeconds = remainingSecs
                }
            }

            if let existingIdx = result.firstIndex(where: { $0.id == calibrated.id }) {
                // Allow manual calibration to override UNSYNCED upstream placeholders,
                // while verified LIVE CLI data still takes precedence automatically.
                if result[existingIdx].sourceBadge == "LIVE CLI" {
                    continue
                }
                result[existingIdx] = adjusted
            } else {
                result.append(adjusted)
            }
        }

        result.sort { lhs, rhs in
            let pL = StatusLineBridge.priorityRank(forBucketId: lhs.id)
            let pR = StatusLineBridge.priorityRank(forBucketId: rhs.id)
            if pL != pR { return pL < pR }
            return lhs.id < rhs.id
        }

        if result.isEmpty {
            // Default estimated 5h rolling quota gauges when neither live CLI nor manual calibration is set yet
            let estimatedProBudget = 25_000_000.0
            let usedFraction = min(max(Double(window5h.totalTokens) / estimatedProBudget, 0.0), 0.85)
            let remaining = min(max(1.0 - usedFraction, 0.15), 1.0)

            let windowStart = now.addingTimeInterval(-5.0 * 3600.0)
            let futureTolerance = now.addingTimeInterval(60.0)
            let earliestTurnIn5h = turns
                .filter { $0.createdAt >= windowStart && $0.createdAt <= futureTolerance }
                .min(by: { $0.createdAt < $1.createdAt })

            let windowResetTime: Date?
            let resetSecs: TimeInterval?
            if let earliest = earliestTurnIn5h {
                let targetReset = earliest.createdAt.addingTimeInterval(5.0 * 3600.0)
                windowResetTime = targetReset
                resetSecs = max(0.0, targetReset.timeIntervalSince(now))
            } else {
                windowResetTime = nil
                resetSecs = nil
            }

            result.append(
                QuotaBucketSnapshot(
                    id: "frontier-pool",
                    label: "Frontier 5h",
                    remainingFraction: remaining,
                    resetTime: windowResetTime,
                    resetInSeconds: resetSecs,
                    sourceBadge: "PACE EST.",
                    lastUpdated: now
                )
            )
            result.append(
                QuotaBucketSnapshot(
                    id: "flash-pool",
                    label: "Flash 5h",
                    remainingFraction: min(1.0, remaining + 0.15),
                    resetTime: windowResetTime,
                    resetInSeconds: resetSecs,
                    sourceBadge: "PACE EST.",
                    lastUpdated: now
                )
            )
        }

        return result
    }

    private func persistCalibratedQuotas() {
        if let data = try? JSONEncoder().encode(calibratedQuotas) {
            userDefaults.set(data, forKey: Self.calibratedQuotasDefaultsKey)
        }
    }
}
