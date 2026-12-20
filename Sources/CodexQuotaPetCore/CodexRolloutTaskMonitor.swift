import Foundation
import CryptoKit

public actor CodexRolloutTaskMonitor {
    public nonisolated let events: AsyncStream<CodexTaskEvent>
    public nonisolated let statusUpdates: AsyncStream<CodexTaskStatusSummary>
    public nonisolated let threadStatusUpdates: AsyncStream<CodexTaskStatusSnapshot>
    public nonisolated let localTodayTokenUsageUpdates: AsyncStream<CodexTokenUsage>

    private struct FileState: Sendable {
        var offset: UInt64
        var modified: Date?
        var inode: UInt64?
        var boundaryHash: Data?
        var pendingData = Data()
        var skippingLongLine = false
        var parseState: CodexRolloutParseState
        var todayUsage = CodexTokenUsage.zero
        var lastCumulativeUsage: CodexTokenUsage?
    }

    private struct RolloutFile: Sendable {
        let url: URL
        let size: UInt64
        let modifiedAt: Date
    }

    private struct PendingApproval: Sendable {
        let event: CodexTaskEvent
        let fileURL: URL
        let deliverAfter: Date
    }

    // Only complete lines are checkpointed. Titles, prompts and working directories stay in memory.
    private struct Checkpoint: Codable {
        let modified: Date
        let inode: UInt64
        let boundaryHash: Data
        let active: Bool
        let turn: String?
        let activity: Date?
        let approvals: Set<String>
        let inputs: Set<String>
        let offset: UInt64
        let threadID: String
        let subagent: Bool
        let day: Date
        let usage: CodexTokenUsage
        let cumulative: CodexTokenUsage?
    }

    private let cacheURL: URL?
    private var watcher: SessionWatcher?
    private var dirtyFiles: Set<URL> = []
    private var dirtyThreads: Set<String> = []
    private var totalUsage = CodexTokenUsage.zero
    private var journalBytes = 0
    private struct Change: Codable {
        let key: String
        let record: Checkpoint?
    }
    private var nextCacheWrite = Date.distantPast

    private let continuation: AsyncStream<CodexTaskEvent>.Continuation
    private let statusContinuation: AsyncStream<CodexTaskStatusSummary>.Continuation
    private let threadStatusContinuation: AsyncStream<CodexTaskStatusSnapshot>.Continuation
    private let localTokenUsageContinuation: AsyncStream<CodexTokenUsage>.Continuation
    private let sessionsURL: URL
    private let calendar: Calendar
    private var fileStates: [URL: FileState] = [:]
    private var trackedFileURLs: Set<URL> = []
    private var pollingTask: Task<Void, Never>?
    private var nextFileDiscoveryAt = Date.distantPast
    private var startedAt = Date.distantFuture
    private var pendingApprovals: [String: PendingApproval] = [:]
    private var lastStatus = CodexTaskStatusSummary.zero
    private var lastThreadStatus = CodexTaskStatusSnapshot.empty
    private var usageDay: Date
    private var usageDirty = true
    private var lastLocalTodayUsage = CodexTokenUsage.zero

    private static let fileDiscoveryInterval: TimeInterval = 900
    private static let maxLineBytes = 8 * 1024 * 1024
    private var missingFiles: Set<URL> = []
    private var sources: [String: Set<URL>] = [:]
    private static let recentFileGraceInterval: TimeInterval = 10 * 60
    private static let tokenReadChunkSize = 1024 * 1024

    public init(
        sessionsURL: URL? = nil,
        calendar: Calendar = .autoupdatingCurrent,
        checkpointURL: URL? = nil
    ) {
        self.sessionsURL = sessionsURL
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".codex/sessions", isDirectory: true)
        self.cacheURL = checkpointURL ?? (sessionsURL == nil ? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("CodexQuotaPet/rollouts-v2.json") : nil)
        self.calendar = calendar
        self.usageDay = calendar.startOfDay(for: Date())
        var eventContinuation: AsyncStream<CodexTaskEvent>.Continuation!
        self.events = AsyncStream(bufferingPolicy: .bufferingNewest(256)) { eventContinuation = $0 }
        self.continuation = eventContinuation
        var statusContinuation: AsyncStream<CodexTaskStatusSummary>.Continuation!
        self.statusUpdates = AsyncStream(bufferingPolicy: .bufferingNewest(8)) { statusContinuation = $0 }
        self.statusContinuation = statusContinuation
        var threadStatusContinuation: AsyncStream<CodexTaskStatusSnapshot>.Continuation!
        self.threadStatusUpdates = AsyncStream(bufferingPolicy: .bufferingNewest(8)) { threadStatusContinuation = $0 }
        self.threadStatusContinuation = threadStatusContinuation
        var localTokenUsageContinuation: AsyncStream<CodexTokenUsage>.Continuation!
        self.localTodayTokenUsageUpdates = AsyncStream(bufferingPolicy: .bufferingNewest(8)) { localTokenUsageContinuation = $0 }
        self.localTokenUsageContinuation = localTokenUsageContinuation
    }

    deinit {
        continuation.finish()
        statusContinuation.finish()
        threadStatusContinuation.finish()
        localTokenUsageContinuation.finish()
        pollingTask?.cancel()
    }

    public func start(pollInterval: TimeInterval = 2) {
        guard pollingTask == nil else { return }
        startedAt = Date()
        watcher = SessionWatcher(root: sessionsURL) { [weak self] paths in
            Task { await self?.filesChanged(paths) }
        }
        baselineExistingFiles()
        publishStatus(force: true)
        publishLocalTodayTokenUsage(force: true)
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                let delay = await self?.pollDelay(pollInterval) ?? pollInterval
                try? await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(delay >= 10 ? 500 : 0))
                guard !Task.isCancelled else { return }
                await self?.scan(forceFileDiscovery: false)
            }
        }
    }

    public func stop() {
        pollingTask?.cancel()
        pollingTask = nil
        watcher = nil
        missingFiles.removeAll()
        sources.removeAll()
        saveCheckpoints()
        dirtyFiles.removeAll()
        fileStates.removeAll()
        dirtyThreads.removeAll()
        totalUsage = .zero
        trackedFileURLs.removeAll()
        nextFileDiscoveryAt = .distantPast
        pendingApprovals.removeAll()
        startedAt = .distantFuture
        lastStatus = .zero
        lastThreadStatus = .empty
        usageDay = calendar.startOfDay(for: Date())
        lastLocalTodayUsage = .zero
        statusContinuation.yield(.zero)
        threadStatusContinuation.yield(.empty)
        localTokenUsageContinuation.yield(.zero)
    }

    public func scanNow() {
        scan(forceFileDiscovery: true)
    }

    private func pollDelay(_ interval: TimeInterval) -> TimeInterval {
        if !pendingApprovals.isEmpty { return 1 }
        guard watcher != nil else { return max(0.5, interval) }
        return max(lastThreadStatus.byThreadID.isEmpty ? 60 : 10, interval)
    }

    private func filesChanged(_ paths: [String]) {
        guard pollingTask != nil else { return }
        let changed = Set(paths.filter { $0.hasPrefix(sessionsURL.path + "/") }
            .map { URL(fileURLWithPath: $0) })
        for url in changed where trackedFileURLs.insert(url).inserted {
            if let id = fileStates[url]?.parseState.threadID { dirtyThreads.insert(id) }
        }
        scan(forceFileDiscovery: changed.isEmpty, changed: changed)
    }

    private func cacheKey(_ url: URL) -> String {
        Data(SHA256.hash(data: Data(url.path.utf8))).base64EncodedString()
    }

    // Verify the bytes immediately before a saved offset when a file has grown.
    private func boundaryHash(_ handle: FileHandle, at offset: UInt64) throws -> Data? {
        let length = min(offset, 4096)
        guard length > 0 else { return nil }
        try handle.seek(toOffset: offset - length)
        guard let bytes = try handle.read(upToCount: Int(length)), bytes.count == Int(length) else { return nil }
        return Data(SHA256.hash(data: bytes))
    }

    private func restore(_ record: Checkpoint, for file: RolloutFile) -> FileState? {
        guard file.size >= record.offset, file.modifiedAt >= record.modified,
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.url.path),
              (attributes[.systemFileNumber] as? NSNumber)?.uint64Value == record.inode else { return nil }
        if file.size == record.offset {
            guard file.modifiedAt == record.modified else { return nil }
        } else {
            guard let handle = try? FileHandle(forReadingFrom: file.url) else { return nil }
            defer { try? handle.close() }
            guard (try? boundaryHash(handle, at: record.offset)) == record.boundaryHash else { return nil }
        }
        var parsed = CodexRolloutParseState(threadID: record.threadID, currentTurnID: record.turn,
            isSubagent: record.subagent, isTurnActive: record.active,
            waitingApprovalCallIDs: record.approvals, waitingInputCallIDs: record.inputs)
        parsed.lastActivity = record.activity
        return FileState(offset: record.offset, modified: record.modified, inode: record.inode,
            boundaryHash: record.boundaryHash, parseState: parsed,
            todayUsage: record.day == usageDay ? record.usage : .zero,
            lastCumulativeUsage: record.cumulative)
    }

    private func saveCheckpoints() {
        guard !dirtyFiles.isEmpty, let cacheURL else { return }
        nextCacheWrite = Date().addingTimeInterval(60)
        let journal = cacheURL.appendingPathExtension("changes")
        let compact = journalBytes >= 512 * 1024 || !FileManager.default.fileExists(atPath: cacheURL.path)
        func checkpoint(_ url: URL) -> Checkpoint? {
            guard let state = fileStates[url], !state.skippingLongLine,
                  let modified = state.modified, let inode = state.inode,
                  let hash = state.boundaryHash else { return nil }
            let parsed = state.parseState
            return Checkpoint(modified: modified, inode: inode, boundaryHash: hash,
                active: parsed.isTurnActive, turn: parsed.currentTurnID, activity: parsed.lastActivity,
                approvals: parsed.waitingApprovalCallIDs, inputs: parsed.waitingInputCallIDs,
                offset: state.offset - UInt64(state.pendingData.count),
                threadID: state.parseState.threadID, subagent: state.parseState.isSubagent,
                day: usageDay, usage: state.todayUsage, cumulative: state.lastCumulativeUsage)
        }
        do {
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            if compact {
                var records: [String: Checkpoint] = [:]
                for url in fileStates.keys { records[cacheKey(url)] = checkpoint(url) }
                // Drop the journal first. A crash leaves an older, validated baseline.
                try Data().write(to: journal, options: .atomic)
                try encoder.encode(records).write(to: cacheURL, options: .atomic)
                journalBytes = 0
            } else {
                let changes = dirtyFiles.map { Change(key: cacheKey($0), record: checkpoint($0)) }
                var batch = try encoder.encode(changes)
                batch.append(10)
                if !FileManager.default.fileExists(atPath: journal.path) {
                    try Data().write(to: journal, options: .atomic)
                }
                let handle = try FileHandle(forWritingTo: journal)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: batch)
                journalBytes += batch.count
            }
            dirtyFiles.removeAll()
        } catch { journalBytes = 512 * 1024 }
    }

    private func baselineExistingFiles() {
        fileStates.removeAll()
        dirtyThreads.removeAll()
        totalUsage = .zero
        trackedFileURLs.removeAll()
        var records = cacheURL.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: Checkpoint].self, from: $0) } ?? [:]
        if let data = cacheURL.flatMap({ try? Data(contentsOf: $0.appendingPathExtension("changes")) }) {
            journalBytes = data.count
            for line in data.split(separator: 10) {
                guard let batch = try? JSONDecoder().decode([Change].self, from: Data(line)) else {
                    journalBytes = 512 * 1024
                    break
                }
                for change in batch { records[change.key] = change.record }
            }
            if data.last != nil && data.last != 10 { journalBytes = 512 * 1024 }
        }
        let recentThreshold = Date().addingTimeInterval(-Self.recentFileGraceInterval)
        for file in rolloutFiles().sorted(by: { $0.modifiedAt > $1.modifiedAt }) {
            let restored = records[cacheKey(file.url)].flatMap { restore($0, for: file) }
            fileStates[file.url] = restored ?? FileState(offset: 0,
                parseState: CodexRolloutParseState(threadID: file.url.deletingPathExtension().lastPathComponent))
            if restored?.offset != file.size {
                readAppendedData(from: file.url, size: file.size, baseline: true)
            }
            if fileStates[file.url]?.parseState.isTurnActive == true || file.modifiedAt >= recentThreshold {
                trackedFileURLs.insert(file.url)
            }
        }
        for (url, state) in fileStates {
            totalUsage = totalUsage + state.todayUsage
            sources[state.parseState.threadID, default: []].insert(url)
        }
        saveCheckpoints()
        nextFileDiscoveryAt = Date().addingTimeInterval(watcher == nil ? 10 : Self.fileDiscoveryInterval)
    }

    private func scan(forceFileDiscovery: Bool, changed: Set<URL>? = nil) {
        let currentDay = calendar.startOfDay(for: Date())
        let didChangeUsageDay = !calendar.isDate(currentDay, inSameDayAs: usageDay)
        if didChangeUsageDay {
            usageDirty = true
            totalUsage = .zero
            usageDay = currentDay
            for url in fileStates.keys {
                fileStates[url]?.todayUsage = .zero
            }
        }

        let discover = forceFileDiscovery || Date() >= nextFileDiscoveryAt
        if discover { refreshTrackedFiles() }

        let files = discover ? trackedFileURLs : (changed ?? trackedFileURLs)
        for url in files {
            let before = fileStates[url]?.todayUsage ?? .zero
            let priorID = fileStates[url]?.parseState.threadID
            var needsStatus = true
            defer {
                let after = fileStates[url]?.todayUsage ?? .zero
                if before != after {
                    totalUsage = CodexTokenUsage(
                        inputTokens: totalUsage.inputTokens - before.inputTokens + after.inputTokens,
                        outputTokens: totalUsage.outputTokens - before.outputTokens + after.outputTokens,
                        totalTokens: totalUsage.totalTokens - before.totalTokens + after.totalTokens)
                    usageDirty = true
                }
                if needsStatus {
                    if let priorID { dirtyThreads.insert(priorID) }
                    if let id = fileStates[url]?.parseState.threadID { dirtyThreads.insert(id) }
                }
            }
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = (attributes[.size] as? NSNumber)?.uint64Value else {
                // Confirm absence on a second scan. Permission and transient I/O
                // errors must not erase a task or its accumulated token count.
                guard missingFiles.contains(url) else { missingFiles.insert(url); continue }
                do {
                    _ = try FileManager.default.attributesOfItem(atPath: url.path)
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                    // Confirmed removal.
                } catch { continue }
                missingFiles.remove(url)
                if let id = fileStates[url]?.parseState.threadID {
                    sources[id]?.remove(url)
                    if sources[id]?.isEmpty == true { sources[id] = nil }
                }
                if cacheURL != nil { dirtyFiles.insert(url) }
                trackedFileURLs.remove(url)
                usageDirty = true
                fileStates.removeValue(forKey: url)
                pendingApprovals = pendingApprovals.filter { $0.value.fileURL != url }
                continue
            }
            missingFiles.remove(url)
            if let previous = fileStates[url], previous.offset == size,
               previous.inode != nil, previous.inode == (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
               previous.modified == attributes[.modificationDate] as? Date {
                needsStatus = false
                continue
            }
            let oldID = priorID
            if let previous = fileStates[url], let inode = previous.inode,
               inode != (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ||
                (previous.offset == size && previous.modified != attributes[.modificationDate] as? Date) {
                fileStates[url] = nil
                pendingApprovals = pendingApprovals.filter { $0.value.fileURL != url }
                usageDirty = true
                if cacheURL != nil { dirtyFiles.insert(url) }
            }
            if fileStates[url] == nil {
                fileStates[url] = FileState(
                    offset: 0,
                    parseState: CodexRolloutParseState(threadID: url.deletingPathExtension().lastPathComponent)
                )
            }
            readAppendedData(from: url, size: size)
            if let id = fileStates[url]?.parseState.threadID, id != oldID || sources[id]?.contains(url) != true {
                if let oldID, oldID != id {
                    sources[oldID]?.remove(url)
                    if sources[oldID]?.isEmpty == true { sources[oldID] = nil }
                }
                sources[id, default: []].insert(url)
            }
        }
        if Date() >= nextCacheWrite { saveCheckpoints() }
        flushPendingApprovals()
        publishStatus()
        publishLocalTodayTokenUsage()
    }

    private func refreshTrackedFiles() {
        let files = rolloutFiles()
        let existingURLs = Set(files.map(\.url))
        let recentThreshold = Date().addingTimeInterval(-Self.recentFileGraceInterval)
        var nextTrackedFileURLs = Set(fileStates.keys).subtracting(existingURLs)
        for file in files {
            if fileStates[file.url] == nil {
                fileStates[file.url] = FileState(
                    offset: 0,
                    parseState: CodexRolloutParseState(
                        threadID: file.url.deletingPathExtension().lastPathComponent
                    )
                )
            }
            if fileStates[file.url]?.parseState.isTurnActive == true
                || fileStates[file.url]?.modified != file.modifiedAt || fileStates[file.url]?.offset != file.size || file.modifiedAt >= recentThreshold {
                nextTrackedFileURLs.insert(file.url)
            }
        }
        for url in trackedFileURLs.symmetricDifference(nextTrackedFileURLs) {
            if let id = fileStates[url]?.parseState.threadID { dirtyThreads.insert(id) }
        }
        trackedFileURLs = nextTrackedFileURLs
        nextFileDiscoveryAt = Date().addingTimeInterval(watcher == nil ? 10 : Self.fileDiscoveryInterval)
    }

    private func readAppendedData(from url: URL, size: UInt64, baseline: Bool = false) {
        guard var state = fileStates[url] else { return }
        if size < state.offset {
            pendingApprovals = pendingApprovals.filter { $0.value.fileURL != url }
            if cacheURL != nil { dirtyFiles.insert(url) }
            state.boundaryHash = nil
            state.offset = 0
            state.pendingData.removeAll()
            state.skippingLongLine = false
            state.parseState = CodexRolloutParseState(
                threadID: url.deletingPathExtension().lastPathComponent
            )
            usageDirty = true
            state.todayUsage = .zero
            state.lastCumulativeUsage = nil
        }
        guard size > state.offset,
              let handle = try? FileHandle(forReadingFrom: url) else {
            fileStates[url] = state
            return
        }
        defer { try? handle.close() }

        do {
            try handle.seek(toOffset: state.offset)
            while state.offset < size {
                let count = Int(min(size - state.offset, UInt64(Self.tokenReadChunkSize)))
                guard let data = try handle.read(upToCount: count), !data.isEmpty else { break }
                state.offset += UInt64(data.count)
                // Search only the new chunk, even for lines spanning many reads.
                var cursor = data.startIndex
                while cursor < data.endIndex {
                    let newline = data[cursor...].firstIndex(of: 0x0A)
                    let end = newline ?? data.endIndex
                    if state.pendingData.count + (end - cursor) > Self.maxLineBytes {
                        state.pendingData = Data()
                        state.skippingLongLine = true
                    }
                    if !state.skippingLongLine { state.pendingData.append(data[cursor..<end]) }
                    guard let newline else { break }
                    cursor = newline + 1
                    state.skippingLongLine = false
                    let line = state.pendingData
                    state.pendingData = Data()
                    consumeLine(line, in: &state, fileURL: url, baseline: baseline)
                }
            }
            if !state.parseState.isTurnActive, let last = state.parseState.lastActivity,
               Date().timeIntervalSince(last) > Self.recentFileGraceInterval {
                state.parseState.currentTitle = "Codex 任务"
                state.parseState.cwd = nil
            }
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            state.modified = attributes?[.modificationDate] as? Date
            state.inode = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
            let completeOffset = state.offset - UInt64(state.pendingData.count)
            state.boundaryHash = try? boundaryHash(handle, at: completeOffset)
            if cacheURL != nil { dirtyFiles.insert(url) }
            fileStates[url] = state
        } catch {
            // A short read can advance the parser beyond the last validated boundary.
            state.boundaryHash = nil
            fileStates[url] = state
        }
    }

    private func consumeLine(_ line: Data, in state: inout FileState, fileURL: URL, baseline: Bool) {
        guard !line.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        if let tokenEvent = CodexLocalTokenUsageParser.parse(object: object) {
            let delta = tokenUsageDelta(
                for: tokenEvent,
                previous: &state.lastCumulativeUsage
            )
            if calendar.isDate(tokenEvent.occurredAt, inSameDayAs: usageDay) {
                usageDirty = true
                state.todayUsage = state.todayUsage + delta
            }
            return
        }
        let events = CodexRolloutEventParser.parse(object: object, state: &state.parseState)
        guard !baseline else { return }
        if !pendingApprovals.isEmpty {
            pendingApprovals = pendingApprovals.filter { id, pending in
                pending.fileURL != fileURL || (state.parseState.isTurnActive
                    && pending.event.turnID == state.parseState.currentTurnID
                    && state.parseState.waitingApprovalCallIDs.contains(id))
            }
        }
        for event in events {
            guard event.occurredAt >= startedAt.addingTimeInterval(-1) else { continue }
            if event.kind == .waitingForApproval,
               let detail = event.detail,
               detail.hasPrefix("approval-call:") {
                let callID = String(detail.dropFirst("approval-call:".count))
                let cleanEvent = CodexTaskEvent(
                    kind: event.kind,
                    threadID: event.threadID,
                    turnID: event.turnID,
                    title: event.title,
                    occurredAt: event.occurredAt
                )
                pendingApprovals[callID] = PendingApproval(
                    event: cleanEvent,
                    fileURL: fileURL,
                    deliverAfter: Date().addingTimeInterval(2.5)
                )
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(2500))
                    await self?.checkApproval(callID)
                }
            } else {
                continuation.yield(event)
            }
        }
    }

    private func checkApproval(_ callID: String) {
        guard let pending = pendingApprovals[callID] else { return }
        scan(forceFileDiscovery: false, changed: [pending.fileURL])
    }

    private func flushPendingApprovals() {
        let now = Date()
        let due = pendingApprovals.filter { $0.value.deliverAfter <= now }
        for (callID, pending) in due {
            pendingApprovals.removeValue(forKey: callID)
            guard let state = fileStates[pending.fileURL]?.parseState, state.isTurnActive,
                  state.currentTurnID == pending.event.turnID,
                  state.waitingApprovalCallIDs.contains(callID) else { continue }
            continuation.yield(pending.event)
        }
    }

    private func publishStatus(force: Bool = false) {
        guard force || !dirtyThreads.isEmpty else { return }
        var turns = lastThreadStatus.turnIDs
        var updated = lastThreadStatus.updatedAt
        var byThreadID = lastThreadStatus.byThreadID
        let ids = force ? Set(trackedFileURLs.compactMap { fileStates[$0]?.parseState.threadID }) : dirtyThreads
        dirtyThreads = []
        for id in ids {
            turns[id] = nil
            updated[id] = nil
            byThreadID[id] = nil
            guard sources[id]?.isDisjoint(with: trackedFileURLs) == false else { continue }
            // A newer completion in an inactive sibling still wins.
            let winner = sources[id]?.compactMap { url -> (URL, CodexRolloutParseState)? in
                guard let state = fileStates[url]?.parseState, !state.isSubagent else { return nil }
                return (url, state)
            }.max { lhs, rhs in
                let a = lhs.1.lastActivity ?? .distantPast
                let b = rhs.1.lastActivity ?? .distantPast
                if a != b { return a < b }
                if lhs.1.isTurnActive != rhs.1.isTurnActive { return lhs.1.isTurnActive }
                return lhs.0.path < rhs.0.path
            }
            guard let state = winner?.1, state.isTurnActive else { continue }
            turns[state.threadID] = state.currentTurnID
            updated[state.threadID] = state.lastActivity
            let liveState: CodexTaskLiveState
            if !state.waitingInputCallIDs.isEmpty {
                liveState = .waitingForInput
            } else if !state.waitingApprovalCallIDs.isEmpty {
                liveState = .waitingForApproval
            } else {
                liveState = .running
            }
            byThreadID[state.threadID] = liveState
        }
        let threadStatus = CodexTaskStatusSnapshot(byThreadID: byThreadID, turnIDs: turns, updatedAt: updated)
        let summary = threadStatus.summary
        guard force || summary != lastStatus || threadStatus != lastThreadStatus else { return }
        lastStatus = summary
        lastThreadStatus = threadStatus
        statusContinuation.yield(summary)
        threadStatusContinuation.yield(threadStatus)
    }

    private func tokenUsageDelta(
        for event: CodexLocalTokenUsageEvent,
        previous: inout CodexTokenUsage?
    ) -> CodexTokenUsage {
        defer { previous = event.cumulativeUsage }
        guard let previous,
              event.cumulativeUsage.inputTokens >= previous.inputTokens,
              event.cumulativeUsage.outputTokens >= previous.outputTokens,
              event.cumulativeUsage.totalTokens >= previous.totalTokens else {
            return event.lastUsage
        }
        return CodexTokenUsage(
            inputTokens: event.cumulativeUsage.inputTokens - previous.inputTokens,
            outputTokens: event.cumulativeUsage.outputTokens - previous.outputTokens,
            totalTokens: event.cumulativeUsage.totalTokens - previous.totalTokens
        )
    }

    private func publishLocalTodayTokenUsage(force: Bool = false) {
        guard force || usageDirty else { return }
        usageDirty = false
        let total = totalUsage
        guard force || total != lastLocalTodayUsage else { return }
        lastLocalTodayUsage = total
        localTokenUsageContinuation.yield(total)
    }

    private func rolloutFiles() -> [RolloutFile] {
        guard let enumerator = FileManager.default.enumerator(
            at: sessionsURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var files: [RolloutFile] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            ), values.isRegularFile == true,
               let size = values.fileSize,
               let modifiedAt = values.contentModificationDate else {
                continue
            }
            files.append(RolloutFile(url: url, size: UInt64(size), modifiedAt: modifiedAt))
        }
        return files
    }
}
