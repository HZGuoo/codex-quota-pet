import Network
import Combine
import Foundation
import ServiceManagement
import CodexQuotaPetCore

// Only the expanded card subscribes to token updates.
@MainActor
final class TokenDisplayStore: ObservableObject {
    @Published private(set) var today: Int64?
    @Published private(set) var cloud: [CodexDailyTokenUsage]?
    @Published private(set) var unavailable = false

    func updateToday(_ count: Int64?) {
        if today != count { today = count }
    }

    func updateCloud(_ days: [CodexDailyTokenUsage]?) {
        if cloud != days { cloud = days }
        if unavailable { unavailable = false }
    }

    func markUnavailable() {
        if !unavailable { unavailable = true }
    }
}

@MainActor
final class QuotaStore: ObservableObject {
    static let shared = QuotaStore()

    @Published private(set) var state: QuotaViewState = .loading
    @Published private(set) var settings: AppSettings
    @Published private(set) var isRefreshing = false
    @Published private(set) var settingsMessage: String?
    @Published private(set) var taskStatus = CodexTaskStatusSummary.zero
    let tokens = TokenDisplayStore()

    private let client = CodexAppServerClient()
    private let taskMonitor = CodexRolloutTaskMonitor()
    private var started = false
    private var connected = false
    private var eventTask: Task<Void, Never>?
    private var pollingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var notificationRefreshTask: Task<Void, Never>?
    private var taskEventTask: Task<Void, Never>?
    private var taskStatusTask: Task<Void, Never>?
    private var localTokenUsageTask: Task<Void, Never>?
    private var inventoryTask: Task<Void, Never>?
    private var cloudTask: Task<Void, Never>?
    private var connectionGeneration = 0
    private var restartPending = false
    private var pathMonitor: NWPathMonitor?
    private var offline = false
    private var recoveryPending = false
    private var serverTurns: [String: String] = [:]
    private var reconnectAttempt = 0
    private var inventoryChanges: Set<String> = []
    private var inventoryInFlight = false
    private var lastFullInventory = Date.distantPast
    private var credentialUnavailable = false
    private var seenTaskEvents: [String: Date] = [:]
    private var rolloutTaskStatus = CodexTaskStatusSnapshot.empty
    private var appServerTaskStatus: [String: CodexTaskLiveState] = [:]
    private var appServerInactiveThreadIDs: Set<String> = []

    private static let settingsKey = "CodexQuotaPet.settings.v1"
    private static let legacyDefaultsSuite = "com.local.CodexQuotaPet"
    private static let panelFrameKey = "NSWindow Frame CodexQuotaPet.panelFrame"
    private static let reconnectDelays: [UInt64] = [1, 2, 5, 15, 30]
    private static let taskInventoryRefreshInterval: Duration = .seconds(300)
    private static let timeoutRetryDelay: Duration = .milliseconds(750)
    private static let syncTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate("HHmmss")
        return formatter
    }()

    private init() {
        var loaded = Self.loadSettings().normalized
        loaded.launchAtLogin = SMAppService.mainApp.status == .enabled
        settings = loaded
        do {
            settings = try ProxySettingsStorage.restore(loaded)
            if loaded.proxyURL.contains("@") {
                try ProxySettingsStorage.save(settings, key: Self.settingsKey)
            }
        } catch {
            credentialUnavailable = loaded.proxyURL.isEmpty
            settingsMessage = error.localizedDescription
        }
    }

    var snapshot: QuotaSnapshot? { state.snapshot }
    var remainingPercent: Int? { snapshot?.remainingPercent }

    var menuTitle: String {
        switch state {
        case .loading:
            "…"
        case .error:
            "--"
        case let .current(snapshot):
            snapshot.remainingPercent.map { "\($0)%" } ?? "--"
        case let .stale(snapshot, _):
            snapshot.remainingPercent.map { "\($0)%*" } ?? "--"
        }
    }

    var statusMessage: String {
        switch state {
        case .loading:
            "正在连接 Codex…"
        case let .current(snapshot):
            "数据同步于 \(Self.syncTimeFormatter.string(from: snapshot.refreshedAt))"
        case let .stale(_, message), let .error(message):
            message
        }
    }

    func start() {
        guard !started else { return }
        started = true
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            let unavailable = path.status == .unsatisfied
            Task { @MainActor in
                guard let self, let monitor, self.pathMonitor === monitor,
                      unavailable != self.offline else { return }
                self.offline = unavailable
                self.reconnectTask?.cancel()
                self.reconnectTask = nil
                self.cancelBackgroundDataRefresh()
                if unavailable {
                    self.markFailure("网络不可用，连接恢复后将自动刷新")
                } else {
                    self.reconnectAttempt = 0
                    if self.isRefreshing { self.recoveryPending = true }
                    else { self.refresh() }
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "CodexQuotaPet.network"))

        eventTask = Task { [weak self] in
            guard let self else { return }
            for await event in client.events {
                guard !Task.isCancelled else { return }
                self.handle(event)
            }
        }
        taskEventTask = Task { [weak self] in
            guard let self else { return }
            for await event in taskMonitor.events {
                guard !Task.isCancelled else { return }
                self.handleTaskEvent(event)
            }
        }
        taskStatusTask = Task { [weak self] in
            guard let self else { return }
            for await status in taskMonitor.threadStatusUpdates {
                guard !Task.isCancelled else { return }
                let old = self.rolloutTaskStatus
                for id in Set(old.byThreadID.keys).union(status.byThreadID.keys) {
                    guard old.byThreadID[id] != status.byThreadID[id] || old.turnIDs[id] != status.turnIDs[id]
                            || old.updatedAt[id] != status.updatedAt[id] else { continue }
                    if self.inventoryInFlight { self.inventoryChanges.insert(id) }
                    if let server = self.serverTurns[id], server != old.turnIDs[id],
                       status.turnIDs[id] == old.turnIDs[id] || status.turnIDs[id] == nil { continue }
                    self.serverTurns[id] = nil
                    self.appServerInactiveThreadIDs.remove(id)
                    self.appServerTaskStatus.removeValue(forKey: id)
                }
                self.rolloutTaskStatus = status
                self.publishMergedTaskStatus()
            }
        }
        localTokenUsageTask = Task { [weak self] in
            guard let self else { return }
            for await usage in taskMonitor.localTodayTokenUsageUpdates {
                guard !Task.isCancelled else { return }
                self.tokens.updateToday(usage.totalTokens)
            }
        }
        Task { await taskMonitor.start() }
        updateTaskMonitoring()
        restartPolling()
        Task { [weak self] in await self?.connectAndRefresh() }
    }

    func stop() {
        started = false
        pathMonitor?.cancel()
        pathMonitor = nil
        offline = false
        recoveryPending = false
        serverTurns.removeAll()
        eventTask?.cancel()
        pollingTask?.cancel()
        reconnectTask?.cancel()
        notificationRefreshTask?.cancel()
        taskEventTask?.cancel()
        taskStatusTask?.cancel()
        localTokenUsageTask?.cancel()
        cancelBackgroundDataRefresh()
        rolloutTaskStatus = .empty
        appServerTaskStatus.removeAll()
        appServerInactiveThreadIDs.removeAll()
        taskStatus = .zero
        tokens.updateCloud(nil)
        tokens.updateToday(nil)
        Task { await client.stop() }
        Task { await taskMonitor.stop() }
    }

    func refresh() {
        Task { [weak self] in await self?.connectAndRefresh() }
    }

    func applySettings(_ newSettings: AppSettings) {
        let normalized = newSettings.normalized
        do {
            try normalized.validateProxy()
        } catch {
            settingsMessage = error.localizedDescription
            return
        }

        let old = settings
        guard !credentialUnavailable || !normalized.proxyURL.isEmpty else {
            settingsMessage = "请重新输入代理地址以恢复保存。"
            return
        }
        do {
            try ProxySettingsStorage.save(normalized, key: Self.settingsKey)
        } catch {
            settingsMessage = error.localizedDescription
            return
        }
        do {
            if old.launchAtLogin != normalized.launchAtLogin {
                if normalized.launchAtLogin {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            }
        } catch {
            try? ProxySettingsStorage.save(old, key: Self.settingsKey)
            settingsMessage = "登录启动设置失败：\(error.localizedDescription)"
            return
        }

        if settings != normalized { settings = normalized }
        credentialUnavailable = false
        settingsMessage = "设置已保存"

        if old.taskNotificationsEnabled != normalized.taskNotificationsEnabled {
            updateTaskMonitoring()
        }

        let intervalChanged = old.refreshIntervalSeconds != normalized.refreshIntervalSeconds
        if intervalChanged { restartPolling() }

        let connectionChanged = old.proxyMode != normalized.proxyMode
            || old.proxyURL != normalized.proxyURL
            || old.allowDirectFallback != normalized.allowDirectFallback
            || old.customCodexPath != normalized.customCodexPath
        if connectionChanged {
            restartPending = true
            connected = false
            reconnectAttempt = 0
            reconnectTask?.cancel()
            reconnectTask = nil
            cancelBackgroundDataRefresh()
            clearAppServerTaskStatus()
            tokens.updateCloud(nil)
            if isRefreshing {
                Task { [weak self] in
                    guard let self, self.restartPending else { return }
                    await self.client.stop()
                }
            } else {
                refresh()
            }
        } else if intervalChanged {
            refresh()
        }
    }

    func wake() {
        Task { await taskMonitor.scanNow() }
        cancelBackgroundDataRefresh()
        if connected { scheduleBackgroundDataRefresh() }
        refresh()
    }

    func mutateSettings(_ mutation: (inout AppSettings) -> Void) {
        var copy = settings
        mutation(&copy)
        applySettings(copy)
    }

    func testConnection(with draft: AppSettings) async -> Result<QuotaSnapshot, Error> {
        let testClient = CodexAppServerClient()
        do {
            let normalized = draft.normalized
            try normalized.validateProxy()
            try await testClient.start(settings: normalized)
            let account = try await testClient.readAccount(timeoutSeconds: 10)
            try Self.validateAccount(account)
            let snapshot = try await testClient.readRateLimits(timeoutSeconds: 10)
            await testClient.stop()
            return .success(snapshot)
        } catch {
            await testClient.stop()
            return .failure(error)
        }
    }

    private func connectAndRefresh() async {
        guard started, !offline, !isRefreshing else { return }
        isRefreshing = true
        defer {
            isRefreshing = false
            if (restartPending || recoveryPending) && started {
                recoveryPending = false
                refresh()
            }
        }
        if restartPending {
            restartPending = false
            await client.stop()
            guard !restartPending else { return }
        }
        do {
            if !(await client.isRunning) {
                connected = false
                clearAppServerTaskStatus()
                try await client.start(settings: settings)
            }
            if !connected {
                let account = try await withSingleReadRetry { try await client.readAccount() }
                try Self.validateAccount(account)
                guard !restartPending else { return }
                connected = true
            }
            scheduleBackgroundDataRefresh()
            let snapshot = try await withSingleReadRetry { try await client.readRateLimits() }
            guard !restartPending, !offline, started else { return }
            state = .current(snapshot)
            reconnectAttempt = 0
            reconnectTask?.cancel()
            reconnectTask = nil
        } catch is CancellationError {
            return
        } catch {
            guard !restartPending, started else { return }
            markFailure(error.localizedDescription)
            if error is QuotaStoreError {
                connected = false
                cancelBackgroundDataRefresh()
                return
            }
            if let failure = error as? CodexAppServerError {
                switch failure {
                case .requestTimedOut, .writeFailed, .invalidMessage:
                    await client.stop()
                case .serverError where failure.isTransientServerError:
                    if reconnectAttempt < Self.reconnectDelays.count { scheduleReconnect() }
                    return
                default: break
                }
            }
            if !(await client.isRunning) {
                connected = false
                cancelBackgroundDataRefresh()
                clearAppServerTaskStatus()
                scheduleReconnect()
            }
        }
    }

    private func scheduleBackgroundDataRefresh() {
        guard started, !offline, connected, !restartPending else { return }
        let generation = connectionGeneration
        if inventoryTask == nil {
            inventoryTask = Task { [weak self] in
                while let self, !Task.isCancelled, generation == self.connectionGeneration {
                    let success = await self.refreshTaskInventory(generation)
                    try? await Task.sleep(for: success ? Self.taskInventoryRefreshInterval : .seconds(60), tolerance: .seconds(3))
                }
            }
        }
        if cloudTask == nil {
            cloudTask = Task { [weak self] in
                while let self, !Task.isCancelled, generation == self.connectionGeneration {
                    do {
                        let usage = try await self.withSingleReadRetry { try await self.client.readAccountTokenUsage() }
                        guard generation == self.connectionGeneration, !Task.isCancelled else { return }
                        self.tokens.updateCloud(usage.days)
                    } catch {
                        guard generation == self.connectionGeneration, !Task.isCancelled else { return }
                        self.tokens.markUnavailable()
                    }
                    try? await Task.sleep(for: self.tokens.unavailable ? .seconds(60) : .seconds(600), tolerance: .seconds(5))
                }
            }
        }
    }

    private func cancelBackgroundDataRefresh() {
        connectionGeneration += 1
        lastFullInventory = .distantPast
        inventoryTask?.cancel()
        inventoryTask = nil
        cloudTask?.cancel()
        cloudTask = nil
        inventoryInFlight = false
        inventoryChanges.removeAll()
    }

    private func refreshTaskInventory(_ generation: Int) async -> Bool {
        inventoryInFlight = true
        inventoryChanges.removeAll()
        defer {
            if generation == connectionGeneration { inventoryInFlight = false }
        }
        do {
            let recentOnly = Date().timeIntervalSince(lastFullInventory) < 1800
            let inventory = try await withSingleReadRetry {
                try await client.readThreadStatusInventory(recentOnly: recentOnly)
            }
            guard generation == connectionGeneration, !Task.isCancelled else { return false }
            if !recentOnly { lastFullInventory = Date() }
            applyAppServerTaskStatusInventory(inventory, recentOnly: recentOnly)
            return true
        } catch {
            return false
        }
    }

    private func withSingleReadRetry<T: Sendable>(
        _ operation: @MainActor @Sendable () async throws -> T
    ) async throws -> T {
        do {
            return try await operation()
        } catch let error as CodexAppServerError {
            if case .requestTimedOut = error {
                try await Task.sleep(for: Self.timeoutRetryDelay)
            } else if error.isTransientServerError {
                try await Task.sleep(for: .seconds(2))
            } else {
                throw error
            }
            guard started, !restartPending else { throw CancellationError() }
            return try await operation()
        }
    }

    private func handle(_ event: CodexClientEvent) {
        switch event {
        case let .notification(notification):
            if notification.method == "account/rateLimits/updated" {
                notificationRefreshTask?.cancel()
                notificationRefreshTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    await self?.connectAndRefresh()
                }
            }
            if let statusUpdate = CodexAppServerTaskEventParser.statusUpdate(notification) {
                applyAppServerTaskStatus(statusUpdate, startedTurn: notification.method == "turn/started")
            }
            if var taskEvent = CodexAppServerTaskEventParser.parse(notification) {
                if taskEvent.turnID == nil, let turn = rolloutTaskStatus.turnIDs[taskEvent.threadID] {
                    taskEvent = CodexTaskEvent(kind: taskEvent.kind, threadID: taskEvent.threadID,
                        turnID: turn, title: taskEvent.title, detail: taskEvent.detail, occurredAt: taskEvent.occurredAt)
                }
                handleTaskEvent(taskEvent)
            }
        case let .terminated(message):
            connected = false
            cancelBackgroundDataRefresh()
            clearAppServerTaskStatus()
            tokens.markUnavailable()
            markFailure(message ?? "Codex app-server 已退出")
            scheduleReconnect()
        }
    }

    private func updateTaskMonitoring() {
        if settings.taskNotificationsEnabled {
            TaskNotificationService.shared.requestAuthorizationIfNeeded()
        } else {
            seenTaskEvents.removeAll()
        }
    }

    private func handleTaskEvent(_ event: CodexTaskEvent) {
        guard settings.taskNotificationsEnabled, shouldNotify(event.kind) else { return }
        if let last = seenTaskEvents[event.dedupeKey],
           event.turnID != nil || Date().timeIntervalSince(last) < 5 { return }
        seenTaskEvents[event.dedupeKey] = Date()
        if seenTaskEvents.count > 500 {
            let oldestKeys = seenTaskEvents
                .sorted { $0.value < $1.value }
                .prefix(seenTaskEvents.count - 400)
                .map(\.key)
            oldestKeys.forEach { seenTaskEvents.removeValue(forKey: $0) }
        }
        TaskNotificationService.shared.deliver(
            event,
            privateContent: settings.privateNotificationContent
        )
    }

    private func applyAppServerTaskStatus(_ update: CodexThreadTaskStatusUpdate, startedTurn: Bool) {
        let id = update.threadID
        // Only an explicit start may supersede a different local turn.
        if startedTurn, let turn = update.turnID {
            serverTurns[id] = turn
        } else if let turn = update.turnID, let current = serverTurns[id] ?? rolloutTaskStatus.turnIDs[id],
                  turn != current { return }
        // An idle signal without a turn ID cannot close a newer server turn.
        if update.state == nil, update.turnID == nil, serverTurns[id] != nil { return }
        let matchesServer = serverTurns[id] != nil && serverTurns[id] == update.turnID
        if update.state == nil, matchesServer { serverTurns[id] = nil }
        if update.state == nil, !matchesServer, rolloutTaskStatus.byThreadID[id] != nil {
            // An unversioned idle signal cannot establish which local turn ended.
            // Drop any server overlay and wait for the log or a dated inventory.
            guard let turn = update.turnID else {
                if !appServerInactiveThreadIDs.contains(update.threadID) {
                    if inventoryInFlight { inventoryChanges.insert(update.threadID) }
                    appServerTaskStatus.removeValue(forKey: update.threadID)
                    publishMergedTaskStatus()
                }
                return
            }
            guard turn == rolloutTaskStatus.turnIDs[update.threadID] else { return }
        }
        if inventoryInFlight { inventoryChanges.insert(update.threadID) }
        if let state = update.state {
            appServerTaskStatus[update.threadID] = state
            appServerInactiveThreadIDs.remove(update.threadID)
        } else {
            appServerTaskStatus.removeValue(forKey: update.threadID)
            appServerInactiveThreadIDs.insert(update.threadID)
        }
        publishMergedTaskStatus()
    }

    private func applyAppServerTaskStatusInventory(_ inventory: CodexThreadTaskStatusInventory, recentOnly: Bool) {
        // A partial page says nothing about older threads. An older server record
        // cannot terminate a newer local turn, even if both refer to the same thread.
        var active = recentOnly ? appServerTaskStatus : [:]
        var inactive = recentOnly ? appServerInactiveThreadIDs : []
        for id in inventory.inactiveThreadIDs.union(inventory.activeByThreadID.keys) {
            if let local = rolloutTaskStatus.updatedAt[id] {
                if let remote = inventory.updatedAt[id] {
                    // thread/list timestamps can be rounded down to whole seconds.
                    guard remote > local else { continue }
                } else if inventory.inactiveThreadIDs.contains(id) {
                    continue
                }
            }
            active[id] = inventory.activeByThreadID[id]
            if inventory.inactiveThreadIDs.contains(id) { inactive.insert(id) }
            else { inactive.remove(id) }
        }
        for id in inventoryChanges {
            active[id] = appServerTaskStatus[id]
            if appServerInactiveThreadIDs.contains(id) { inactive.insert(id) }
            else { inactive.remove(id) }
        }
        serverTurns = serverTurns.filter { active[$0.key] != nil }
        appServerTaskStatus = active
        appServerInactiveThreadIDs = inactive
        publishMergedTaskStatus()
    }

    private func clearAppServerTaskStatus() {
        serverTurns.removeAll()
        guard !appServerTaskStatus.isEmpty || !appServerInactiveThreadIDs.isEmpty else { return }
        appServerTaskStatus.removeAll()
        appServerInactiveThreadIDs.removeAll()
        publishMergedTaskStatus()
    }

    private func publishMergedTaskStatus() {
        let summary = rolloutTaskStatus.overlaying(
            appServerTaskStatus,
            inactiveThreadIDs: appServerInactiveThreadIDs
        ).summary
        if summary != taskStatus { taskStatus = summary }
    }

    private func shouldNotify(_ kind: CodexTaskEventKind) -> Bool {
        switch kind {
        case .completed:
            settings.notifyTaskCompleted
        case .failed:
            settings.notifyTaskFailed
        case .interrupted:
            false
        case .waitingForApproval:
            settings.notifyWaitingForApproval
        case .waitingForInput:
            settings.notifyWaitingForInput
        }
    }

    private func markFailure(_ message: String) {
        let next = state.snapshot.map { QuotaViewState.stale($0, message: message) } ?? .error(message)
        if state != next { state = next }
    }

    private func scheduleReconnect() {
        guard started, !offline, reconnectTask == nil else { return }
        let index = min(reconnectAttempt, Self.reconnectDelays.count - 1)
        let delay = Self.reconnectDelays[index]
        reconnectAttempt += 1
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            reconnectTask = nil
            await connectAndRefresh()
        }
    }

    private func restartPolling() {
        pollingTask?.cancel()
        let interval = settings.normalized.refreshIntervalSeconds
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(1))
                guard !Task.isCancelled else { return }
                await self?.connectAndRefresh()
            }
        }
    }

    private static func validateAccount(_ response: AccountResponse) throws {
        guard let account = response.account else {
            throw QuotaStoreError.notLoggedIn
        }
        guard case .chatgpt = account else {
            throw QuotaStoreError.unsupportedAccount(account.typeName)
        }
    }

    private static func loadSettings() -> AppSettings {
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            return decoded
        }

        guard let legacyDefaults = UserDefaults(suiteName: legacyDefaultsSuite),
              let data = legacyDefaults.data(forKey: settingsKey),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return .defaults
        }

        if !decoded.proxyURL.contains("@") { UserDefaults.standard.set(data, forKey: settingsKey) }
        if UserDefaults.standard.object(forKey: panelFrameKey) == nil,
           let legacyFrame = legacyDefaults.object(forKey: panelFrameKey) {
            UserDefaults.standard.set(legacyFrame, forKey: panelFrameKey)
        }
        return decoded
    }
}

enum QuotaStoreError: LocalizedError {
    case notLoggedIn
    case unsupportedAccount(String)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn:
            "尚未登录 ChatGPT。请先打开 ChatGPT 或 Codex 完成登录。"
        case let .unsupportedAccount(type):
            "当前认证类型为 \(type)，订阅额度查询仅支持 ChatGPT 登录。"
        }
    }
}
