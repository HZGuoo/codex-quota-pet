import Foundation
import CodexQuotaPetCore

enum SelfTestError: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        if case let .failed(message) = self { return message }
        return nil
    }
}

@main
struct CodexQuotaPetSelfTests {
    static func main() async throws {
        if CommandLine.arguments.contains("--resolve-installed") {
            print(try CodexExecutableResolver.resolve(customPath: "").path)
            return
        }
        var passed = 0
        try run("Codex executable discovery") {
            try executableResolverChecks()
        }
        passed += 1
        if CommandLine.arguments.contains("--resolver-only") {
            print("Codex executable discovery: targeted checks passed")
            return
        }
        try run("multi-bucket decoding") {
            let data = Data(#"""
            {
              "rateLimits":{"primary":{"usedPercent":10,"windowDurationMins":300}},
              "rateLimitsByLimitId":{
                "codex":{"limitId":"codex","planType":"plus","primary":{"usedPercent":40,"windowDurationMins":300},"secondary":{"usedPercent":65,"windowDurationMins":10080}},
                "other":{"primary":{"usedPercent":20,"windowDurationMins":300}}
              },
              "rateLimitResetCredits":{"availableCount":2,"credits":[]}
            }
            """#.utf8)
            let snapshot = try QuotaSnapshot.decode(from: data)
            try expect(snapshot.buckets.count == 2, "expected two buckets")
            try expect(snapshot.remainingPercent == 35, "expected most constrained remaining value")
            try expect(snapshot.fiveHourWindow?.remainingPercent == 60, "expected five-hour window")
            try expect(snapshot.weeklyWindow?.remainingPercent == 35, "expected weekly window")
            try expect(snapshot.planType == "plus", "expected Plus plan")
            try expect(snapshot.resetCredits?.availableCount == 2, "expected reset credits")
        }
        passed += 1

        try run("Plus compact modes and 101 distinct water levels") {
            for mode in CompactQuotaDisplayMode.allCases {
                let data = try JSONEncoder().encode(AppSettings(compactQuotaDisplayMode: mode))
                let saved = try JSONDecoder().decode(AppSettings.self, from: data)
                try expect(saved.compactQuotaDisplayMode == mode, "restore selected quota mode")
            }
            for level in 0...100 {
                let data = Data(#"{"rateLimits":{"planType":"plus","primary":{"usedPercent":\#(100-level),"windowDurationMins":300},"secondary":{"usedPercent":42,"windowDurationMins":10080}}}"#.utf8)
                let snapshot = try QuotaSnapshot.decode(from: data)
                try expect(snapshot.fiveHourWindow?.remainingFraction == Double(level) / 100, "exact level")
                try expect(snapshot.weeklyWindow?.remainingPercent == 58, "independent weekly ring")
            }
        }
        passed += 1

        try run("versioned app-server fixtures") {
            let sourceFile = URL(fileURLWithPath: #filePath)
            let root = sourceFile
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            let fixtures = root.appendingPathComponent("Fixtures/app-server", isDirectory: true)
            let rateLimits = try Data(contentsOf: fixtures.appendingPathComponent("rate-limits-current.json"))
            let usage = try Data(contentsOf: fixtures.appendingPathComponent("usage-current.json"))
            let threads = try Data(contentsOf: fixtures.appendingPathComponent("thread-list-current.json"))

            let quotaSnapshot = try QuotaSnapshot.decode(from: rateLimits)
            try expect(quotaSnapshot.fiveHourWindow?.remainingPercent == 60, "fixture five-hour quota")
            try expect(quotaSnapshot.weeklyWindow?.remainingPercent == 35, "fixture weekly quota")

            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            let syncedAt = calendar.date(from: DateComponents(year: 2026, month: 9, day: 3, hour: 12))!
            let usageSnapshot = try CodexTokenUsageSnapshot.decodeCloud(
                from: usage,
                calendar: calendar,
                syncedAt: syncedAt,
                dayCount: 2
            )
            try expect(usageSnapshot.total.totalTokens == 3_650, "fixture token total")

            let taskPage = try CodexAppServerTaskEventParser.statusPage(threads)
            try expect(taskPage.activeByThreadID.count == 2, "fixture excludes child thread")
            try expect(
                taskPage.activeByThreadID["synthetic-approval-thread"] == .waitingForApproval,
                "fixture approval state"
            )
        }
        passed += 1

        try run("legacy and percentage clamping") {
            let data = Data(#"{"rateLimits":{"primary":{"usedPercent":140},"secondary":{"usedPercent":-10}},"rateLimitsByLimitId":null}"#.utf8)
            let snapshot = try QuotaSnapshot.decode(from: data)
            try expect(snapshot.buckets.count == 1, "expected legacy fallback")
            try expect(snapshot.buckets[0].id == "codex", "expected fallback id")
            try expect(snapshot.buckets[0].primary?.remainingPercent == 0, "expected upper clamp")
            try expect(snapshot.buckets[0].secondary?.remainingPercent == 100, "expected lower clamp")
            try expect(snapshot.fiveHourWindow?.remainingPercent == 0, "legacy primary should map to five-hour")
            try expect(snapshot.weeklyWindow?.remainingPercent == 100, "legacy secondary should map to weekly")

            let weeklyOnlyData = Data(#"{"rateLimits":{"primary":{"usedPercent":40,"windowDurationMins":10080}},"rateLimitsByLimitId":null}"#.utf8)
            let weeklyOnly = try QuotaSnapshot.decode(from: weeklyOnlyData)
            try expect(weeklyOnly.fiveHourWindow == nil, "weekly window must not be duplicated as five-hour")
            try expect(weeklyOnly.weeklyWindow?.remainingPercent == 60, "expected duration-based weekly window")
        }
        passed += 1

        try run("proxy environment") {
            var draft = AppSettings.defaults
            draft.proxyURL = "http://user:password@localhost:9000"
            draft.proxyMode = .http
            var latest = AppSettings.defaults
            latest.compactQuotaDisplayMode = .weekly
            let merged = draft.mergingChanges(since: .defaults, into: latest)
            try expect(merged.compactQuotaDisplayMode == .weekly, "preserve external menu changes")
            try expect(merged.proxyURL == draft.proxyURL, "preserve edited proxy")
            try expect(merged.proxySummary == "http://localhost:9000", "hide proxy credentials")
            let http = AppSettings(proxyMode: .http, proxyURL: "http://127.0.0.1:10808")
            let httpEnvironment = try ProxyEnvironment.make(
                base: ["PATH": "/bin", "HTTPS_PROXY": "http://old:1"],
                settings: http
            )
            try expect(httpEnvironment["HTTPS_PROXY"] == http.proxyURL, "expected HTTP proxy override")
            try expect(httpEnvironment["ALL_PROXY"] == http.proxyURL, "expected ALL_PROXY")

            let socks = AppSettings(proxyMode: .socks5, proxyURL: "socks5://127.0.0.1:10808")
            let socksEnvironment = try ProxyEnvironment.make(base: [:], settings: socks)
            try expect(socksEnvironment["ALL_PROXY"] == "socks5h://127.0.0.1:10808", "expected remote DNS SOCKS")
            try expect(socksEnvironment["HTTP_PROXY"] == nil, "SOCKS must not add HTTP fallback")

            let directEnvironment = try ProxyEnvironment.make(
                base: ["HTTP_PROXY": "http://old:1"],
                settings: AppSettings(proxyMode: .disabled)
            )
            try expect(directEnvironment["HTTP_PROXY"] == nil, "disabled proxy must clear inherited value")

            try ProxyEndpointPreflight.check(settings: AppSettings(proxyMode: .disabled))
        }
        passed += 1

        try run("settings validation") {
            try expect(AppSettings.defaults.proxyMode == .disabled, "proxy should default to disabled")
            try expect(AppSettings(refreshIntervalSeconds: 1).normalized.refreshIntervalSeconds == 60, "minimum interval")
            try expect(AppSettings(refreshIntervalSeconds: 9_999).normalized.refreshIntervalSeconds == 3_600, "maximum interval")
            try expect(AppSettings(refreshIntervalSeconds: 89).normalized.refreshIntervalSeconds == 60, "whole minute rounding")
            var minuteSettings = AppSettings()
            minuteSettings.refreshIntervalMinutes = 15
            try expect(minuteSettings.refreshIntervalSeconds == 900, "minute input conversion")
            do {
                try AppSettings(proxyMode: .http, proxyURL: "http://localhost").validateProxy()
                throw SelfTestError.failed("missing proxy port should fail")
            } catch is SettingsValidationError {}
        }
        passed += 1

        try run("backward-compatible notification settings") {
            let legacy = Data(#"{"proxyMode":"disabled","proxyURL":"http://127.0.0.1:10808","refreshIntervalSeconds":900,"showPet":false}"#.utf8)
            let settings = try JSONDecoder().decode(AppSettings.self, from: legacy)
            try expect(settings.refreshIntervalMinutes == 15, "legacy refresh setting should be preserved")
            try expect(settings.showPet == false, "legacy pet setting should be preserved")
            try expect(settings.collapsePetOnFocusLoss, "focus-loss collapse should default on for legacy settings")
            try expect(settings.taskNotificationsEnabled, "notifications should default on for legacy settings")
            try expect(settings.notifyTaskCompleted, "completion notification should default on")
            try expect(!settings.privateNotificationContent, "privacy mode should default off")
            try expect(settings.compactQuotaDisplayMode == .both, "legacy compact display should show both quotas")
            try expect(settings.tokenUsageDisplayMode == .today, "legacy settings should default to today's token usage")

            var updated = settings
            updated.compactQuotaDisplayMode = .weekly
            updated.tokenUsageDisplayMode = .last30Days
            let roundTrip = try JSONDecoder().decode(
                AppSettings.self,
                from: JSONEncoder().encode(updated)
            )
            try expect(roundTrip.compactQuotaDisplayMode == .weekly, "compact display mode should persist")
            try expect(roundTrip.tokenUsageDisplayMode == .last30Days, "token display mode should persist")
        }
        passed += 1

        try run("cloud token usage parsing and aggregation") {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 8 * 60 * 60)!
            let syncedAt = calendar.date(from: DateComponents(
                year: 2026, month: 8, day: 30, hour: 12
            ))!
            let data = Data(#"{"dailyUsageBuckets":[{"startDate":"2026-08-29","tokens":55},{"startDate":"2026-08-30","tokens":120}],"summary":{"lifetimeTokens":175}}"#.utf8)
            let snapshot = try CodexTokenUsageSnapshot.decodeCloud(
                from: data,
                calendar: calendar,
                syncedAt: syncedAt
            )
            try expect(snapshot.days.count == 30, "expected a complete 30-day range")
            try expect(snapshot.total.totalTokens == 175, "expected cloud token total")
            try expect(snapshot.usage(on: syncedAt, calendar: calendar).totalTokens == 120, "expected today's cloud total")
            try expect(snapshot.total.inputTokens == 0, "cloud account usage has no input breakdown")
            try expect(snapshot.total.outputTokens == 0, "cloud account usage has no output breakdown")
            try expect(snapshot.averageDailyTokens == 5, "expected 30-day daily average")
            try expect(snapshot.peakDailyTokens == 120, "expected daily peak")
            try expect(
                snapshot.lastReportedDay.map { calendar.isDate($0, inSameDayAs: syncedAt) } == true,
                "expected latest cloud bucket date"
            )
        }
        passed += 1

        try run("local token usage event parsing") {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 8 * 60 * 60)!
            let line = Data(#"{"timestamp":"2026-08-30T00:30:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":999,"output_tokens":99,"total_tokens":1098},"last_token_usage":{"input_tokens":100,"output_tokens":20,"total_tokens":120}}}}"#.utf8)
            let event = CodexLocalTokenUsageParser.parse(line: line)
            try expect(event?.lastUsage.inputTokens == 100, "expected latest input usage")
            try expect(event?.lastUsage.outputTokens == 20, "expected latest output usage")
            try expect(event?.lastUsage.totalTokens == 120, "expected latest total usage")
            try expect(event?.cumulativeUsage.totalTokens == 1098, "expected cumulative usage")
            let expectedDay = calendar.date(from: DateComponents(year: 2026, month: 8, day: 30))!
            try expect(
                event.map { calendar.isDate($0.occurredAt, inSameDayAs: expectedDay) } == true,
                "expected token usage to use the local calendar day"
            )
        }
        passed += 1

        try run("Codex conversation deep links") {
            let plain = CodexDeepLink.conversationURL(threadID: "  thread-123_abc  ")
            try expect(
                plain?.absoluteString == "codex://threads/thread-123_abc",
                "expected a portable conversation route"
            )

            let opaque = CodexDeepLink.conversationURL(threadID: "thread/with?reserved#characters")
            try expect(
                opaque?.absoluteString == "codex://threads/thread%2Fwith%3Freserved%23characters",
                "thread id must remain one encoded path component"
            )
            try expect(
                CodexDeepLink.conversationURL(threadID: " \n ") == nil,
                "blank thread id should not produce a route"
            )
        }
        passed += 1

        try run("task event parsing") {
            var state = CodexRolloutParseState()
            _ = CodexRolloutEventParser.parse(line: Data(#"{"timestamp":"2026-08-15T01:00:00.000Z","type":"session_meta","payload":{"id":"thread-1","cwd":"/tmp/project","thread_source":"user","source":"vscode"}}"#.utf8), state: &state)
            _ = CodexRolloutEventParser.parse(line: Data(#"{"timestamp":"2026-08-15T01:00:01.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-1"}}"#.utf8), state: &state)
            _ = CodexRolloutEventParser.parse(line: Data(#"{"timestamp":"2026-08-15T01:00:02.000Z","type":"event_msg","payload":{"type":"user_message","message":"修复通知功能\n请补测试"}}"#.utf8), state: &state)
            try expect(state.isTurnActive, "task should be marked active after task_started")
            let late = Data(#"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"previous"}}"#.utf8)
            let stale = CodexRolloutEventParser.parse(line: late, state: &state)
            try expect(stale.isEmpty && state.isTurnActive, "late completion must not stop a new turn")

            let inputLine = Data(#"{"timestamp":"2026-08-15T01:00:03.000Z","type":"response_item","payload":{"type":"function_call","name":"request_user_input","call_id":"input-1","arguments":"{\"questions\":[{\"question\":\"请选择发布方式\"}]}","internal_chat_message_metadata_passthrough":{"turn_id":"turn-1"}}}"#.utf8)
            let inputEvent = CodexRolloutEventParser.parse(line: inputLine, state: &state).first
            try expect(inputEvent?.kind == .waitingForInput, "expected waiting-for-input event")
            try expect(inputEvent?.detail == "请选择发布方式", "expected question detail")
            try expect(state.waitingInputCallIDs == ["input-1"], "expected waiting input state")
            let inputOutput = Data(#"{"timestamp":"2026-08-15T01:00:03.500Z","type":"response_item","payload":{"type":"function_call_output","call_id":"input-1","output":"ok"}}"#.utf8)
            _ = CodexRolloutEventParser.parse(line: inputOutput, state: &state)
            try expect(state.waitingInputCallIDs.isEmpty, "input response should resume the task")

            let approvalLine = Data(#"{"timestamp":"2026-08-15T01:00:04.000Z","type":"response_item","payload":{"type":"custom_tool_call","name":"exec","call_id":"approval-1","input":"{\"sandbox_permissions\":\"require_escalated\"}"}}"#.utf8)
            let approvalEvent = CodexRolloutEventParser.parse(line: approvalLine, state: &state).first
            try expect(approvalEvent?.kind == .waitingForApproval, "expected waiting-for-approval event")
            try expect(state.waitingApprovalCallIDs == ["approval-1"], "expected waiting approval state")
            let approvalOutput = Data(#"{"timestamp":"2026-08-15T01:00:04.500Z","type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"approval-1","output":[]}}"#.utf8)
            try expect(
                CodexRolloutEventParser.resolvedToolCallID(line: approvalOutput) == "approval-1",
                "expected approval resolution id"
            )
            _ = CodexRolloutEventParser.parse(line: approvalOutput, state: &state)
            try expect(state.waitingApprovalCallIDs.isEmpty, "approval result should resume the task")

            let permissionLine = Data(#"{"timestamp":"2026-08-15T01:00:04.600Z","type":"response_item","payload":{"type":"custom_tool_call","name":"exec","call_id":"approval-2","input":"const r = await tools.request_permissions({permissions:[{type:\"network\"}]});"}}"#.utf8)
            let permissionEvent = CodexRolloutEventParser.parse(line: permissionLine, state: &state).first
            try expect(permissionEvent?.kind == .waitingForApproval, "expected request_permissions approval event")
            try expect(state.waitingApprovalCallIDs == ["approval-2"], "expected request_permissions waiting state")
            let permissionOutput = Data(#"{"timestamp":"2026-08-15T01:00:04.700Z","type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"approval-2","output":[]}}"#.utf8)
            _ = CodexRolloutEventParser.parse(line: permissionOutput, state: &state)
            try expect(state.waitingApprovalCallIDs.isEmpty, "permission result should resume the task")

            let completeLine = Data(#"{"timestamp":"2026-08-15T01:00:05.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-1","completed_at":1786755605}}"#.utf8)
            let completeEvent = CodexRolloutEventParser.parse(line: completeLine, state: &state).first
            try expect(completeEvent?.kind == .completed, "expected completion event")
            try expect(completeEvent?.threadID == "thread-1", "expected thread id")
            try expect(completeEvent?.turnID == "turn-1", "expected turn id")
            try expect(completeEvent?.title == "修复通知功能", "expected prompt-derived title")
            try expect(!state.isTurnActive, "completed task should no longer be active")
        }
        passed += 1

        try run("app-server task notification parsing") {
            let params = Data(#"{"threadId":"thread-2","status":{"type":"active","activeFlags":["waitingOnApproval"]}}"#.utf8)
            let notification = CodexNotification(method: "thread/status/changed", params: params)
            let event = CodexAppServerTaskEventParser.parse(notification)
            let status = CodexAppServerTaskEventParser.statusUpdate(notification)
            try expect(event?.kind == .waitingForApproval, "expected app-server approval event")
            try expect(event?.threadID == "thread-2", "expected app-server thread id")
            try expect(status?.state == .waitingForApproval, "expected authoritative approval state")

            let runningParams = Data(#"{"threadId":"thread-2","status":{"type":"active","activeFlags":[]}}"#.utf8)
            let running = CodexAppServerTaskEventParser.statusUpdate(
                CodexNotification(method: "thread/status/changed", params: runningParams)
            )
            try expect(running?.state == .running, "active app-server thread should be running")

            let idleParams = Data(#"{"threadId":"thread-2","status":{"type":"idle"}}"#.utf8)
            let idle = CodexAppServerTaskEventParser.statusUpdate(
                CodexNotification(method: "thread/status/changed", params: idleParams)
            )
            try expect(idle != nil && idle?.state == nil && idle?.turnID == nil, "idle may omit turn identity")
            let identified = Data(#"{"threadId":"thread-2","turnId":"turn-a","status":{"type":"idle"}}"#.utf8)
            let update = CodexAppServerTaskEventParser.statusUpdate(
                CodexNotification(method: "thread/status/changed", params: identified)
            )
            try expect(update?.turnID == "turn-a", "preserve turn identity for late idle events")
        }
        passed += 1

        try run("task status source merging") {
            let rollout = CodexTaskStatusSnapshot(byThreadID: [
                "thread-1": .running,
                "thread-2": .waitingForInput
            ])
            let merged = rollout.overlaying([
                "thread-1": .waitingForApproval,
                "thread-3": .running
            ])
            try expect(merged.summary.runningCount == 1, "expected one merged running thread")
            try expect(merged.summary.waitingApprovalCount == 1, "app-server should override rollout")
            try expect(merged.summary.waitingInputCount == 1, "rollout fallback should be retained")
            try expect(merged.summary.totalActiveCount == 3, "same thread must not be counted twice")

            let afterCompletion = rollout.overlaying(
                ["thread-1": .waitingForApproval],
                inactiveThreadIDs: ["thread-2"]
            )
            try expect(
                afterCompletion.byThreadID["thread-2"] == nil,
                "authoritative inactive state should suppress stale rollout activity"
            )
        }
        passed += 1

        try run("retry only temporary server errors") {
            try expect(CodexAppServerError.serverError(code: 503, message: "").isTransientServerError,
                       "retry temporary outage")
            for code in [401, 403, 429, -32602] {
                try expect(!CodexAppServerError.serverError(code: code, message: "timeout").isTransientServerError,
                           "avoid automatic retries for non-transient errors")
            }
        }
        passed += 1

        try await runAsync("select newest sibling rollout after oversized line") {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let header = #"{"type":"session_meta","payload":{"id":"shared"}}"# + "\n"
            let old = header + """
            {"timestamp":"2026-08-15T01:00:00.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"old"}}
            {"type":"response_item","payload":{"type":"function_call","name":"request_user_input","call_id":"choice"}}
            """ + "\n"
            let new = header + String(repeating: "x", count: 9 * 1024 * 1024) + "\n" +
                #"{"timestamp":"2026-08-15T02:00:00.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"new"}}"# + "\n"
            try Data(old.utf8).write(to: directory.appendingPathComponent("a.jsonl"))
            try Data(new.utf8).write(to: directory.appendingPathComponent("b.jsonl"))
            let monitor = CodexRolloutTaskMonitor(sessionsURL: directory)
            await monitor.start()
            var iterator = monitor.threadStatusUpdates.makeAsyncIterator()
            let snapshot = await iterator.next()
            await monitor.stop()
            try expect(snapshot?.turnIDs["shared"] == "new" && snapshot?.byThreadID["shared"] == .running,
                       "take ID and state from the same newest log")
            let params = Data(#"{"threadId":"shared","turn":{"id":"new"}}"#.utf8)
            let update = CodexAppServerTaskEventParser.statusUpdate(CodexNotification(method: "turn/started", params: params))
            try expect(update?.turnID == "new" && update?.state == .running, "explicit server start")
        }
        passed += 1

        try await runAsync("restore active checkpoints and consume a split log line") {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let cache = directory.appendingPathComponent("checkpoint.json")
            let log = directory.appendingPathComponent("rollout.jsonl")
            let initial = """
            {"type":"session_meta","payload":{"id":"checkpoint-thread"}}
            {"type":"event_msg","payload":{"type":"task_started","turn_id":"checkpoint-turn"}}
            {"type":"event_msg","payload":{"type":"user_message","message":"private prompt sample"}}
            {"type":"response_item","payload":{"type":"function_call","name":"request_user_input","call_id":"choice"}}
            {"type":"response_item","payload":{
            """
            try initial.write(to: log, atomically: true, encoding: .utf8)
            let first = CodexRolloutTaskMonitor(sessionsURL: directory, checkpointURL: cache)
            await first.start()
            await first.stop()
            let metadata = try String(contentsOf: cache, encoding: .utf8)
            try expect(!metadata.contains("private prompt sample"), "do not persist prompt text")
            try expect(metadata.contains("checkpoint-turn") && metadata.contains("choice"), "cache active task")
            let handle = try FileHandle(forWritingTo: log)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((#""type":"function_call_output","call_id":"choice"}}"# + "\n").utf8))
            try handle.close()
            let second = CodexRolloutTaskMonitor(sessionsURL: directory, checkpointURL: cache)
            await second.start()
            var iterator = second.threadStatusUpdates.makeAsyncIterator()
            let snapshot = await iterator.next()
            await second.stop()
            try expect(snapshot?.byThreadID["checkpoint-thread"] == .running, "resume after split response")
            try expect(snapshot?.turnIDs["checkpoint-thread"] == "checkpoint-turn", "restore active turn")
        }
        passed += 1

        try await runAsync("rollout monitor suppresses history and emits appended state") {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let rollout = directory.appendingPathComponent("rollout-test.jsonl")
            let baseline = """
            {"timestamp":"2026-08-15T00:00:00.000Z","type":"session_meta","payload":{"id":"thread-monitor","thread_source":"user","source":"vscode"}}
            {"timestamp":"2026-08-15T00:00:01.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"old-turn","completed_at":1}}
            """
            try (baseline + "\n").write(to: rollout, atomically: true, encoding: .utf8)

            let monitor = CodexRolloutTaskMonitor(sessionsURL: directory)
            let collector = Task<CodexTaskEvent?, Never> {
                for await event in monitor.events { return event }
                return nil
            }
            await monitor.start(pollInterval: 60)

            let now = Int(Date().timeIntervalSince1970)
            let appended = """
            {"timestamp":"2026-08-15T01:00:00.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"new-turn"}}
            {"timestamp":"2026-08-15T01:00:01.000Z","type":"event_msg","payload":{"type":"user_message","message":"测试新增状态"}}
            {"timestamp":"2026-08-15T01:00:02.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"new-turn","completed_at":\(now)}}
            """
            let handle = try FileHandle(forWritingTo: rollout)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((appended + "\n").utf8))
            try handle.close()
            await monitor.scanNow()
            let event = await collector.value
            try expect(event?.turnID == "new-turn", "monitor should ignore baseline completion")
            try expect(event?.title == "测试新增状态", "monitor should use the latest prompt")
            await monitor.stop()
        }
        passed += 1

        try await runAsync("rollout monitor aggregates today's local token usage") {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let rollout = directory.appendingPathComponent("rollout-token-usage.jsonl")
            let timestampFormatter = ISO8601DateFormatter()
            timestampFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let timestamp = timestampFormatter.string(from: Date())
            let baseline = #"{"timestamp":"\#(timestamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"output_tokens":20,"total_tokens":120},"last_token_usage":{"input_tokens":100,"output_tokens":20,"total_tokens":120}}}}"#
            try (baseline + "\n").write(to: rollout, atomically: true, encoding: .utf8)

            let monitor = CodexRolloutTaskMonitor(sessionsURL: directory)
            let collector = Task<[CodexTokenUsage], Never> {
                var values: [CodexTokenUsage] = []
                for await usage in monitor.localTodayTokenUsageUpdates {
                    values.append(usage)
                    if values.count == 2 { return values }
                }
                return values
            }
            await monitor.start(pollInterval: 60)

            let appended = #"{"timestamp":"\#(timestamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":140,"output_tokens":35,"total_tokens":175},"last_token_usage":{"input_tokens":40,"output_tokens":15,"total_tokens":55}}}}"#
            let handle = try FileHandle(forWritingTo: rollout)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((appended + "\n").utf8))
            try handle.close()
            await monitor.scanNow()

            let values = await collector.value
            try expect(values.first?.totalTokens == 120, "expected baseline local token usage")
            try expect(values.last?.inputTokens == 140, "expected appended input usage")
            try expect(values.last?.outputTokens == 35, "expected appended output usage")
            try expect(values.last?.totalTokens == 175, "expected appended total usage")
            await monitor.stop()
        }
        passed += 1

        try await runAsync("rollout monitor publishes live task counts") {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let rollout = directory.appendingPathComponent("rollout-status.jsonl")
            let baseline = """
            {"timestamp":"2026-08-15T01:00:00.000Z","type":"session_meta","payload":{"id":"thread-status","thread_source":"user","source":"vscode"}}
            {"timestamp":"2026-08-15T01:00:01.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-status"}}
            {"timestamp":"2026-08-15T01:00:02.000Z","type":"event_msg","payload":{"type":"user_message","message":"验证状态计数"}}
            """
            try (baseline + "\n").write(to: rollout, atomically: true, encoding: .utf8)

            let monitor = CodexRolloutTaskMonitor(sessionsURL: directory)
            let statusCollector = Task<[CodexTaskStatusSummary], Never> {
                var values: [CodexTaskStatusSummary] = []
                for await status in monitor.statusUpdates {
                    values.append(status)
                    if values.count == 4 { return values }
                }
                return values
            }
            await monitor.start(pollInterval: 60)

            func append(_ line: String) throws {
                let handle = try FileHandle(forWritingTo: rollout)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data((line + "\n").utf8))
                try handle.close()
            }

            try append(#"{"timestamp":"2026-08-15T01:00:03.000Z","type":"response_item","payload":{"type":"function_call","name":"request_user_input","call_id":"input-status","arguments":"{\"questions\":[{\"question\":\"请选择\"}]}"}}"#)
            await monitor.scanNow()
            try append(#"{"timestamp":"2026-08-15T01:00:04.000Z","type":"response_item","payload":{"type":"function_call_output","call_id":"input-status","output":"ok"}}"#)
            await monitor.scanNow()
            let now = Int(Date().timeIntervalSince1970)
            try append(#"{"timestamp":"2026-08-15T01:00:05.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-status","completed_at":\#(now)}}"#)
            await monitor.scanNow()

            let statuses = await statusCollector.value
            try expect(statuses.count == 4, "expected running, waiting, resumed, and completed states")
            try expect(statuses[0] == CodexTaskStatusSummary(runningCount: 1), "expected initial running count")
            try expect(statuses[1] == CodexTaskStatusSummary(waitingInputCount: 1), "expected waiting input count")
            try expect(statuses[2] == CodexTaskStatusSummary(runningCount: 1), "expected resumed running count")
            try expect(statuses[3] == .zero, "expected zero active tasks after completion")
            await monitor.stop()
        }
        passed += 1

        try await runAsync("rollout approval updates status without notification debounce") {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let rollout = directory.appendingPathComponent("rollout-approval.jsonl")
            let baseline = """
            {"timestamp":"2026-08-23T01:00:00.000Z","type":"session_meta","payload":{"id":"thread-approval","thread_source":"user","source":"vscode"}}
            {"timestamp":"2026-08-23T01:00:01.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-approval"}}
            """
            try (baseline + "\n").write(to: rollout, atomically: true, encoding: .utf8)

            let monitor = CodexRolloutTaskMonitor(sessionsURL: directory)
            let collector = Task<[CodexTaskStatusSnapshot], Never> {
                var values: [CodexTaskStatusSnapshot] = []
                for await status in monitor.threadStatusUpdates {
                    values.append(status)
                    if values.count == 2 { return values }
                }
                return values
            }
            await monitor.start(pollInterval: 60)

            let approval = #"{"timestamp":"2026-08-23T01:00:02.000Z","type":"response_item","payload":{"type":"custom_tool_call","name":"exec","call_id":"approval-live","input":"const r = await tools.request_permissions({permissions:[{type:\"network\"}]});"}}"#
            let handle = try FileHandle(forWritingTo: rollout)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((approval + "\n").utf8))
            try handle.close()
            await monitor.scanNow()

            let statuses = await collector.value
            try expect(statuses.count == 2, "expected running and waiting snapshots")
            try expect(
                statuses[0].byThreadID["thread-approval"] == .running,
                "expected initial running state"
            )
            try expect(
                statuses[1].byThreadID["thread-approval"] == .waitingForApproval,
                "approval status should not wait for notification debounce"
            )
            await monitor.stop()
        }
        passed += 1

        try await runAsync("app-server handshake and JSONL request matching") {
            let executable = try makeFakeServer(respondToRateLimits: true)
            let client = CodexAppServerClient()
            let notificationTask = Task<CodexNotification?, Never> {
                for await event in client.events {
                    if case let .notification(notification) = event { return notification }
                }
                return nil
            }
            var settings = AppSettings.defaults
            settings.proxyMode = .disabled
            try await client.start(settings: settings, executableURL: executable)
            let account = try await client.readAccount(timeoutSeconds: 2)
            let inventory = try await client.readThreadStatusInventory(timeoutSeconds: 2)
            let snapshot = try await client.readRateLimits(timeoutSeconds: 2)
            let notification = await notificationTask.value
            try expect(account.account == .chatgpt(email: nil, planType: "plus"), "expected ChatGPT account")
            try expect(inventory.activeByThreadID["thread-running"] == .running, "expected paged running thread")
            try expect(inventory.activeByThreadID["thread-approval"] == .waitingForApproval, "expected paged approval thread")
            try expect(inventory.activeByThreadID["thread-child"] == nil, "child thread should not be counted")
            try expect(
                inventory.inactiveThreadIDs == ["thread-idle", "thread-error"],
                "expected all authoritative inactive states"
            )
            let staleRollout = CodexTaskStatusSnapshot(byThreadID: ["thread-stale": .running, "thread-idle": .running])
            try expect(
                staleRollout.overlaying(
                    inventory.activeByThreadID,
                    inactiveThreadIDs: inventory.inactiveThreadIDs
                ).summary == CodexTaskStatusSummary(runningCount: 2, waitingApprovalCount: 1),
                "keep locally running notLoaded threads and suppress explicitly idle threads"
            )
            try expect(snapshot.remainingPercent == 60, "expected fake remaining value")
            try expect(notification?.method == "thread/status/changed", "expected full notification method")
            try expect(notification?.params != nil, "expected notification params to be preserved")
            await client.stop()
        }
        passed += 1

        try await runAsync("request timeout") {
            let executable = try makeFakeServer(respondToRateLimits: false)
            let client = CodexAppServerClient()
            var settings = AppSettings.defaults
            settings.proxyMode = .disabled
            try await client.start(settings: settings, executableURL: executable)
            do {
                _ = try await client.readRateLimits(timeoutSeconds: 0.15)
                throw SelfTestError.failed("expected timeout")
            } catch let error as CodexAppServerError {
                try expect(error == .requestTimedOut("account/rateLimits/read"), "unexpected timeout error")
            }
            await client.stop()
        }
        passed += 1

        print("CodexQuotaPetSelfTests: \(passed) groups passed")
        if CommandLine.arguments.contains("--live") {
            try await liveProbe()
        }
        if CommandLine.arguments.contains("--dead-proxy") {
            try await deadProxyProbe()
        }
    }

    private static func executableResolverChecks() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(
            "codex-resolver-\(UUID().uuidString)", isDirectory: true
        )
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        func fixture(_ path: String, executable: Bool = true) throws -> URL {
            let url = root.appendingPathComponent(path)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("synthetic executable fixture".utf8).write(to: url)
            try fileManager.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
            return url
        }

        let layouts = [
            "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "Contents/Resources/codex-cli/bin/codex",
            "Contents/Resources/codex"
        ]
        for (index, layout) in layouts.enumerated() {
            let app = root.appendingPathComponent("layout-\(index)/ChatGPT.app", isDirectory: true)
            let cli = try fixture("layout-\(index)/ChatGPT.app/\(layout)")
            let automatic = try CodexExecutableResolver.resolve(customPath: "", searchPaths: [app.path])
            let selected = try CodexExecutableResolver.resolve(customPath: app.path, searchPaths: [])
            try expect(automatic.path == cli.path, "automatic discovery should recognize layout \(index)")
            try expect(selected.path == cli.path, "selected app should recognize layout \(index)")
            try expect(
                CodexExecutableResolver.standardPaths.contains("/Applications/ChatGPT.app/\(layout)"),
                "default discovery should include ChatGPT layout \(index)"
            )
            try expect(
                CodexExecutableResolver.standardPaths.contains("/Applications/Codex.app/\(layout)"),
                "default discovery should include Codex layout \(index)"
            )
        }

        let app = root.appendingPathComponent("relocated/Codex.app", isDirectory: true)
        let modern = try fixture("relocated/Codex.app/\(layouts[0])")
        let oldPath = app.appendingPathComponent(layouts[2]).path
        let migrated = try CodexExecutableResolver.resolve(customPath: oldPath, searchPaths: [])
        try expect(migrated.path == modern.path, "saved legacy CLI path should recover inside the same app")
        let chosen = try CodexExecutableResolver.resolve(customPath: " \n\(modern.path)\t ", searchPaths: [])
        try expect(chosen.path == modern.path, "explicit executable should be preserved after trimming")

        let directory = root.appendingPathComponent("cli-directory", isDirectory: true)
        let directoryCLI = try fixture("cli-directory/bin/codex")
        let directorySelection = try CodexExecutableResolver.resolve(customPath: directory.path, searchPaths: [])
        try expect(directorySelection.path == directoryCLI.path, "selected CLI directory should resolve its binary")
        let link = root.appendingPathComponent("symlink-codex")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: modern)
        let linked = try CodexExecutableResolver.resolve(customPath: "", searchPaths: [link.path])
        try expect(linked.path == link.path, "CLI symlinks should remain supported")

        let empty = root.appendingPathComponent("empty/codex", isDirectory: true)
        try fileManager.createDirectory(at: empty, withIntermediateDirectories: true)
        let nonExecutable = try fixture("not-executable", executable: false)
        let fallback = try CodexExecutableResolver.resolve(
            customPath: "", searchPaths: [empty.path, nonExecutable.path, modern.path]
        )
        try expect(fallback.path == modern.path, "skip directories and files without executable permission")

        for invalid in [empty.path, nonExecutable.path, app.appendingPathComponent("unknown-custom-cli").path] {
            do {
                _ = try CodexExecutableResolver.resolve(customPath: invalid, searchPaths: [modern.path])
                throw SelfTestError.failed("invalid custom path must not silently fall back")
            } catch CodexExecutableError.customPathNotExecutable {}
        }
        _ = try fixture("GuiOnly.app/Contents/MacOS/ChatGPT")
        do {
            _ = try CodexExecutableResolver.resolve(customPath: root.appendingPathComponent("GuiOnly.app").path)
            throw SelfTestError.failed("an app's GUI executable must not be used for app-server")
        } catch CodexExecutableError.customPathNotExecutable {}
        do {
            _ = try CodexExecutableResolver.resolve(customPath: "", searchPaths: [empty.path, nonExecutable.path])
            throw SelfTestError.failed("missing CLI should report not found")
        } catch CodexExecutableError.notFound {}
    }

    private static func run(_ name: String, operation: () throws -> Void) throws {
        try operation()
        print("✓ \(name)")
    }

    @MainActor
    private static func runAsync(
        _ name: String,
        operation: @MainActor () async throws -> Void
    ) async throws {
        try await operation()
        print("✓ \(name)")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw SelfTestError.failed(message) }
    }

    @MainActor
    private static func liveProbe() async throws {
        let client = CodexAppServerClient()
        do {
            let settings = AppSettings(proxyMode: .http)
            try await client.start(settings: settings)
            let account = try await client.readAccount(timeoutSeconds: 10)
            guard case let .chatgpt(_, planType)? = account.account else {
                throw SelfTestError.failed("live probe requires ChatGPT authentication")
            }
            let snapshot = try await client.readRateLimits(timeoutSeconds: 10)
            print("✓ live proxy probe: plan=\(planType), remaining=\(snapshot.remainingPercent.map(String.init) ?? "--")%")
            await client.stop()
        } catch {
            await client.stop()
            throw error
        }
    }

    @MainActor
    private static func deadProxyProbe() async throws {
        let client = CodexAppServerClient()
        var settings = AppSettings(proxyMode: .http)
        settings.proxyURL = "http://127.0.0.1:1"
        do {
            try await client.start(settings: settings)
            _ = try await client.readRateLimits(timeoutSeconds: 3)
            await client.stop()
            throw SelfTestError.failed("dead proxy unexpectedly succeeded; direct fallback may have occurred")
        } catch is SelfTestError {
            await client.stop()
            throw SelfTestError.failed("dead proxy unexpectedly succeeded; direct fallback may have occurred")
        } catch {
            await client.stop()
            print("✓ dead proxy blocks request without direct fallback")
        }
    }

    private static func makeFakeServer(respondToRateLimits: Bool) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("fake-codex")
        let accountResponse = respondToRateLimits
            ? #"printf '%s\n' '{"id":2,"result":{"account":{"type":"chatgpt","email":null,"planType":"plus"},"requiresOpenaiAuth":true}}'"#
            : ":"
        let firstThreadPageResponse = respondToRateLimits
            ? #"printf '%s\n' '{"id":3,"result":{"data":[{"id":"thread-running","parentThreadId":null,"status":{"type":"active","activeFlags":[]}},{"id":"thread-stale","parentThreadId":null,"status":{"type":"notLoaded"}},{"id":"thread-child","parentThreadId":"thread-running","status":{"type":"active","activeFlags":[]}}],"nextCursor":"page-2"}}'"#
            : ":"
        let secondThreadPageResponse = respondToRateLimits
            ? #"printf '%s\n' '{"id":4,"result":{"data":[{"id":"thread-approval","parentThreadId":null,"status":{"type":"active","activeFlags":["waitingOnApproval"]}},{"id":"thread-idle","parentThreadId":null,"status":{"type":"idle"}},{"id":"thread-error","parentThreadId":null,"status":{"type":"systemError"}}],"nextCursor":null}}'"#
            : ":"
        let rateLimitResponse = respondToRateLimits
            ? #"printf '%s\n' '{"id":5,"result":{"rateLimits":{"limitId":"codex","planType":"plus","primary":{"usedPercent":40,"windowDurationMins":10080,"resetsAt":1787200782}}}}'"#
            : ":"
        let contents = """
        #!/bin/sh
        count=0
        while IFS= read -r line; do
          count=$((count + 1))
          case "$count" in
            1)
              printf '%s\\n' '{"id":1,"result":{"userAgent":"fake","platformFamily":"unix","platformOs":"macos"}}'
              ;;
            2)
              printf '%s\\n' '{"method":"thread/status/changed","params":{"threadId":"fake-thread","status":{"type":"active","activeFlags":["waitingOnUserInput"]}}}'
              ;;
            3)
              \(accountResponse)
              ;;
            4)
              \(firstThreadPageResponse)
              ;;
            5)
              \(secondThreadPageResponse)
              ;;
            6)
              \(rateLimitResponse)
              ;;
          esac
        done
        """
        try contents.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }
}
