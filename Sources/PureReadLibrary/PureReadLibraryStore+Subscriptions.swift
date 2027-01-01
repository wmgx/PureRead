import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
import PureReadStorage
import PureReadModels
#endif

extension PureReadLibraryStore {
    // MARK: - 书源订阅持久化

    public func loadSubscriptions() async throws -> [PureReadSourceSubscription] {
        try await pool.read { conn in
            let decoder = JSONDecoder()
            return try conn.query(
                "SELECT payload FROM pr_source_subscriptions ORDER BY sort_order ASC, created_at ASC"
            ) { try decoder.decode(PureReadSourceSubscription.self, from: $0.data(at: 0)) }
        }
    }

    public func upsertSubscription(_ subscription: PureReadSourceSubscription) async throws {
        let encoder = JSONEncoder()
        let payload = try encoder.encode(subscription)
        let summaryJSON: String? = subscription.lastSummary.flatMap {
            try? encoder.encode($0)
        }.map { String(decoding: $0, as: UTF8.self) }

        try await pool.writeTransaction { conn in
            try Self.upsertSubscriptionRow(
                subscription,
                payload: payload,
                summaryJSON: summaryJSON,
                in: conn
            )
        }
    }

    public func loadSubscriptionMemberships(subscriptionID: String? = nil) async throws -> [PureReadSubscriptionMembership] {
        try await pool.read { conn in
            if let subscriptionID {
                return try conn.query(
                    """
                    SELECT subscription_id, source_url, remote_rule_hash, last_seen_at
                    FROM pr_source_subscription_items
                    WHERE subscription_id = ?
                    """,
                    bindings: [.text(subscriptionID)]
                ) { row in
                    PureReadSubscriptionMembership(
                        subscriptionID: row.string(at: 0),
                        sourceURL: row.string(at: 1),
                        remoteRuleHash: row.string(at: 2),
                        lastSeenAt: Date(timeIntervalSince1970: row.double(at: 3))
                    )
                }
            }
            return try conn.query(
                """
                SELECT subscription_id, source_url, remote_rule_hash, last_seen_at
                FROM pr_source_subscription_items
                """
            ) { row in
                PureReadSubscriptionMembership(
                    subscriptionID: row.string(at: 0),
                    sourceURL: row.string(at: 1),
                    remoteRuleHash: row.string(at: 2),
                    lastSeenAt: Date(timeIntervalSince1970: row.double(at: 3))
                )
            }
        }
    }

    public func loadSourceLocalStates() async throws -> [String: PureReadSourceLocalState] {
        try await pool.read { conn in
            let decoder = JSONDecoder()
            let list: [PureReadSourceLocalState] = try conn.query(
                """
                SELECT
                    source_url,
                    is_standalone_local,
                    user_enabled,
                    custom_group_override,
                    is_weight_locked,
                    is_rule_locally_modified,
                    last_synced_rule_hash,
                    pending_remote_payload,
                    pending_remote_subscription_id,
                    updated_at
                FROM pr_source_local_states
                """
            ) { row in
                let pendingPayload = row.optionalData(at: 7)
                let pendingSource = pendingPayload.flatMap { try? decoder.decode(PureReadBookSource.self, from: $0) }
                return PureReadSourceLocalState(
                    sourceURL: row.string(at: 0),
                    isStandaloneLocal: row.bool(at: 1),
                    userEnabled: row.bool(at: 2),
                    customGroupOverride: row.optionalString(at: 3),
                    isWeightLocked: row.bool(at: 4),
                    isRuleLocallyModified: row.bool(at: 5),
                    lastSyncedRuleHash: row.optionalString(at: 6),
                    pendingRemoteSource: pendingSource,
                    pendingRemoteSubscriptionID: row.optionalString(at: 8),
                    updatedAt: Date(timeIntervalSince1970: row.double(at: 9))
                )
            }
            return Dictionary(uniqueKeysWithValues: list.map { ($0.sourceURL, $0) })
        }
    }

    public func upsertSourceLocalStates(_ states: [PureReadSourceLocalState]) async throws {
        guard !states.isEmpty else { return }
        let encoder = JSONEncoder()
        let rows = try Self.makeLocalStateRows(states, encoder: encoder)
        try await pool.writeTransaction { conn in
            try Self.upsertLocalStateRows(rows, in: conn)
            try Self.recomputeEffectiveEnabled(in: conn, sourceURLs: states.map(\.sourceURL))
        }
    }

    // MARK: - 事务化复合操作

    /// 单事务应用一次订阅同步结果：更新订阅记录、替换成员关系、写入合并后的书源与本地状态、删除下线孤儿源，并重算有效启用态。
    public func applySubscriptionSync(
        subscription: PureReadSourceSubscription,
        sourcesToUpsert: [PureReadBookSource],
        localStatesToUpsert: [PureReadSourceLocalState],
        newMemberships: [PureReadSubscriptionMembership],
        sourceURLsToDelete: [String]
    ) async throws {
        let encoder = JSONEncoder()
        let subPayload = try encoder.encode(subscription)
        let summaryJSON: String? = subscription.lastSummary.flatMap {
            try? encoder.encode($0)
        }.map { String(decoding: $0, as: UTF8.self) }

        let sourceRows = try Self.makeSourceRows(sourcesToUpsert, encoder: encoder)
        let stateRows = try Self.makeLocalStateRows(localStatesToUpsert, encoder: encoder)
        let membershipRows: [[PureReadSQLiteValue]] = newMemberships.map { m in
            [
                .text(m.subscriptionID),
                .text(m.sourceURL),
                .text(m.remoteRuleHash),
                .double(m.lastSeenAt.timeIntervalSince1970)
            ]
        }

        try await pool.writeTransaction { conn in
            let previousMemberURLs: [String] = try conn.query(
                "SELECT source_url FROM pr_source_subscription_items WHERE subscription_id = ?",
                bindings: [.text(subscription.id)]
            ) { $0.string(at: 0) }

            try Self.upsertSubscriptionRow(
                subscription,
                payload: subPayload,
                summaryJSON: summaryJSON,
                in: conn
            )

            try conn.run(
                "DELETE FROM pr_source_subscription_items WHERE subscription_id = ?",
                bindings: [.text(subscription.id)]
            )
            if !membershipRows.isEmpty {
                try conn.runBatch(
                    """
                    INSERT INTO pr_source_subscription_items(
                        subscription_id, source_url, remote_rule_hash, last_seen_at
                    ) VALUES(?, ?, ?, ?)
                    """,
                    rows: membershipRows
                )
            }

            if !sourceRows.isEmpty {
                try Self.upsertSourceRows(sourceRows, in: conn)
            }
            if !stateRows.isEmpty {
                try Self.upsertLocalStateRows(stateRows, in: conn)
            }
            if !sourceURLsToDelete.isEmpty {
                for url in Set(sourceURLsToDelete) {
                    try conn.run("DELETE FROM pr_source_subscription_items WHERE source_url = ?", bindings: [.text(url)])
                    try conn.run("DELETE FROM pr_source_local_states WHERE source_url = ?", bindings: [.text(url)])
                    try conn.run("DELETE FROM pr_book_sources WHERE source_url = ?", bindings: [.text(url)])
                }
            }

            var affectedURLs = Set(previousMemberURLs)
            affectedURLs.formUnion(newMemberships.map(\.sourceURL))
            affectedURLs.formUnion(sourcesToUpsert.map(\.bookSourceUrl))
            affectedURLs.formUnion(localStatesToUpsert.map(\.sourceURL))
            affectedURLs.subtract(sourceURLsToDelete)

            if !affectedURLs.isEmpty {
                try Self.recomputeEffectiveEnabled(in: conn, sourceURLs: Array(affectedURLs))
            }
        }
    }

    /// 整包启停订阅：保留每条书源各自的用户启停偏好，并在单事务内重新物化所有成员书源的有效启用态。
    public func setSubscriptionEnabled(id: String, enabled: Bool) async throws {
        try await pool.writeTransaction { conn in
            let decoder = JSONDecoder()
            let encoder = JSONEncoder()
            guard let data: Data = try conn.queryOne(
                "SELECT payload FROM pr_source_subscriptions WHERE id = ?",
                bindings: [.text(id)],
                map: { $0.data(at: 0) }
            ) else {
                return
            }
            var sub = try decoder.decode(PureReadSourceSubscription.self, from: data)
            sub.enabled = enabled
            let updatedData = try encoder.encode(sub)
            try conn.run(
                "UPDATE pr_source_subscriptions SET enabled = ?, payload = ? WHERE id = ?",
                bindings: [.bool(enabled), .blob(updatedData), .text(id)]
            )

            let memberURLs: [String] = try conn.query(
                "SELECT source_url FROM pr_source_subscription_items WHERE subscription_id = ?",
                bindings: [.text(id)]
            ) { $0.string(at: 0) }

            if !memberURLs.isEmpty {
                try Self.recomputeEffectiveEnabled(in: conn, sourceURLs: memberURLs)
            }
        }
    }

    /// 修改单条书源的用户启停偏好，并按需在“所属订阅已停用”时将其提升为本地独立源。
    public func setSourceUserEnabled(
        sourceURL: String,
        enabled: Bool,
        promoteToStandaloneIfMuted: Bool = false
    ) async throws {
        try await pool.writeTransaction { conn in
            let now = Date().timeIntervalSince1970
            var state = try Self.loadLocalState(sourceURL: sourceURL, in: conn)
                ?? PureReadSourceLocalState(sourceURL: sourceURL, isStandaloneLocal: true, userEnabled: enabled)
            state.userEnabled = enabled
            if enabled && promoteToStandaloneIfMuted {
                state.isStandaloneLocal = true
            }
            state.updatedAt = Date(timeIntervalSince1970: now)

            let rows = try Self.makeLocalStateRows([state], encoder: JSONEncoder())
            try Self.upsertLocalStateRows(rows, in: conn)
            try Self.recomputeEffectiveEnabled(in: conn, sourceURLs: [sourceURL])
        }
    }

    /// 批量设置用户启停偏好（批量管理、自动治理停用异常源/重复源等）。
    public func batchSetSourcesUserEnabled(
        sourceURLs: [String],
        enabled: Bool,
        promoteToStandaloneIfMuted: Bool = false
    ) async throws {
        let unique = Array(Set(sourceURLs))
        guard !unique.isEmpty else { return }
        try await pool.writeTransaction { conn in
            let now = Date()
            var statesToSave: [PureReadSourceLocalState] = []
            for url in unique {
                var state = try Self.loadLocalState(sourceURL: url, in: conn)
                    ?? PureReadSourceLocalState(sourceURL: url, isStandaloneLocal: true, userEnabled: enabled)
                state.userEnabled = enabled
                if enabled && promoteToStandaloneIfMuted {
                    state.isStandaloneLocal = true
                }
                state.updatedAt = now
                statesToSave.append(state)
            }
            let rows = try Self.makeLocalStateRows(statesToSave, encoder: JSONEncoder())
            try Self.upsertLocalStateRows(rows, in: conn)
            try Self.recomputeEffectiveEnabled(in: conn, sourceURLs: unique)
        }
    }

    /// 批量更新自定义分组覆盖（传 `nil` 或空串表示清除自定义覆盖，回退显示原始分组）。
    public func batchSetCustomGroupOverride(sourceURLs: [String], groupName: String?) async throws {
        let unique = Array(Set(sourceURLs))
        guard !unique.isEmpty else { return }
        let normalized: String? = {
            let trimmed = groupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }()
        try await pool.writeTransaction { conn in
            let now = Date()
            var states: [PureReadSourceLocalState] = []
            for url in unique {
                var state = try Self.loadLocalState(sourceURL: url, in: conn)
                    ?? PureReadSourceLocalState(sourceURL: url, isStandaloneLocal: true, userEnabled: true)
                state.customGroupOverride = normalized
                state.updatedAt = now
                states.append(state)
            }
            let rows = try Self.makeLocalStateRows(states, encoder: JSONEncoder())
            try Self.upsertLocalStateRows(rows, in: conn)
        }
    }

    /// 保存用户在编辑器或详情页中修改的书源：自动判定是否修改了规则字段、同步本地状态并物化有效启用态。
    public func saveEditedSource(
        _ source: PureReadBookSource,
        previousSourceURL: String? = nil,
        isNew: Bool = false,
        customGroupOverride: String? = nil,
        updateCustomGroupOverride: Bool = false,
        lockWeight: Bool? = nil
    ) async throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        try await pool.writeTransaction { conn in
            let lookupURL = previousSourceURL ?? source.bookSourceUrl
            let oldSource: PureReadBookSource? = try conn.queryOne(
                "SELECT payload FROM pr_book_sources WHERE source_url = ?",
                bindings: [.text(lookupURL)]
            ) { try? decoder.decode(PureReadBookSource.self, from: $0.data(at: 0)) } ?? nil

            var state = try Self.loadLocalState(sourceURL: lookupURL, in: conn)
                ?? PureReadSourceLocalState(
                    sourceURL: source.bookSourceUrl,
                    isStandaloneLocal: true,
                    userEnabled: source.enabled
                )

            // 若用户重命名了 bookSourceUrl，迁移旧记录键
            if let previousSourceURL, previousSourceURL != source.bookSourceUrl {
                try conn.run("DELETE FROM pr_book_sources WHERE source_url = ?", bindings: [.text(previousSourceURL)])
                try conn.run("DELETE FROM pr_source_local_states WHERE source_url = ?", bindings: [.text(previousSourceURL)])
                try conn.run(
                    "UPDATE pr_source_subscription_items SET source_url = ? WHERE source_url = ?",
                    bindings: [.text(source.bookSourceUrl), .text(previousSourceURL)]
                )
                state.sourceURL = source.bookSourceUrl
            }

            if isNew {
                state.isStandaloneLocal = true
            }
            state.userEnabled = source.enabled
            if updateCustomGroupOverride {
                let trimmed = customGroupOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                state.customGroupOverride = trimmed.isEmpty ? nil : trimmed
            }
            if let lockWeight {
                state.isWeightLocked = lockWeight
            } else if let oldSource, oldSource.weight != source.weight {
                state.isWeightLocked = true
            }

            // 仅当规则引擎相关字段发生变化且该源存在订阅归属时，打上本地修改标记
            let hasSubscription: Bool = (try conn.queryOne(
                "SELECT 1 FROM pr_source_subscription_items WHERE source_url = ? LIMIT 1",
                bindings: [.text(source.bookSourceUrl)]
            ) { $0.int(at: 0) }) != nil

            if hasSubscription, let oldSource, oldSource.ruleOnlyFingerprint() != source.ruleOnlyFingerprint() {
                state.isRuleLocallyModified = true
            }
            state.updatedAt = Date()

            let sourceRows = try Self.makeSourceRows([source], encoder: encoder)
            try Self.upsertSourceRows(sourceRows, in: conn)
            let stateRows = try Self.makeLocalStateRows([state], encoder: encoder)
            try Self.upsertLocalStateRows(stateRows, in: conn)
            try Self.recomputeEffectiveEnabled(in: conn, sourceURLs: [source.bookSourceUrl])
        }
    }

    /// 解决订阅同步产生的本地规则修改冲突：`adoptRemote = true` 采用远端新规则（保留本地偏好与 Cookie），`false` 保持本地规则并清除本次提醒。
    public func resolveSourceConflict(sourceURL: String, adoptRemote: Bool) async throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        try await pool.writeTransaction { conn in
            guard var state = try Self.loadLocalState(sourceURL: sourceURL, in: conn),
                  let pendingRemote = state.pendingRemoteSource else {
                return
            }

            let remoteHash = pendingRemote.remoteSyncFingerprint()
            if adoptRemote {
                let currentLocal: PureReadBookSource? = try conn.queryOne(
                    "SELECT payload FROM pr_book_sources WHERE source_url = ?",
                    bindings: [.text(sourceURL)]
                ) { try? decoder.decode(PureReadBookSource.self, from: $0.data(at: 0)) } ?? nil

                var merged = pendingRemote
                if let currentLocal {
                    merged.enabledExplore = currentLocal.enabledExplore
                    merged.customOrder = currentLocal.customOrder
                    if state.isWeightLocked {
                        merged.weight = currentLocal.weight
                    }
                    merged.header = PureReadSourceHeaderSanitizer.mergingHeaders(
                        remoteRaw: pendingRemote.header,
                        localRaw: currentLocal.header
                    )
                }
                merged.enabled = state.userEnabled

                state.isRuleLocallyModified = false
                state.lastSyncedRuleHash = remoteHash
                state.pendingRemoteSource = nil
                state.pendingRemoteSubscriptionID = nil
                state.updatedAt = Date()

                let sourceRows = try Self.makeSourceRows([merged], encoder: encoder)
                try Self.upsertSourceRows(sourceRows, in: conn)
                let stateRows = try Self.makeLocalStateRows([state], encoder: encoder)
                try Self.upsertLocalStateRows(stateRows, in: conn)
                try Self.recomputeEffectiveEnabled(in: conn, sourceURLs: [sourceURL])
            } else {
                // 保持本地规则，但将远端指纹推进至本版，避免相同远端版本反复冲突提醒
                state.lastSyncedRuleHash = remoteHash
                state.pendingRemoteSource = nil
                state.pendingRemoteSubscriptionID = nil
                state.updatedAt = Date()
                let stateRows = try Self.makeLocalStateRows([state], encoder: encoder)
                try Self.upsertLocalStateRows(stateRows, in: conn)
            }
        }
    }

    /// 彻底删除指定书源及其成员关系与本地覆盖状态（单事务）。
    public func deleteSourcesCompletely(urls: [String]) async throws {
        let unique = Array(Set(urls))
        guard !unique.isEmpty else { return }
        try await pool.writeTransaction { conn in
            for url in unique {
                try conn.run("DELETE FROM pr_source_subscription_items WHERE source_url = ?", bindings: [.text(url)])
                try conn.run("DELETE FROM pr_source_local_states WHERE source_url = ?", bindings: [.text(url)])
                try conn.run("DELETE FROM pr_book_sources WHERE source_url = ?", bindings: [.text(url)])
            }
        }
    }

    /// 删除订阅包：可选清理该订阅独占的未使用书源，自动豁免 `protectedSourceURLs`（书架在用源）并将其转为本地独立源保留。
    @discardableResult
    public func deleteSubscription(
        id: String,
        cleanupExclusiveSources: Bool,
        protectedSourceURLs: Set<String>
    ) async throws -> (deletedCount: Int, protectedCount: Int, keptLocalCount: Int) {
        let encoder = JSONEncoder()
        return try await pool.writeTransaction { conn in
            let memberURLs: [String] = try conn.query(
                "SELECT source_url FROM pr_source_subscription_items WHERE subscription_id = ?",
                bindings: [.text(id)]
            ) { $0.string(at: 0) }

            try conn.run("DELETE FROM pr_source_subscription_items WHERE subscription_id = ?", bindings: [.text(id)])
            try conn.run("DELETE FROM pr_source_subscriptions WHERE id = ?", bindings: [.text(id)])

            var deletedCount = 0
            var protectedCount = 0
            var keptLocalCount = 0
            var affectedURLs: [String] = []
            let now = Date()

            for url in memberURLs {
                let otherSubCount: Int = try conn.queryOne(
                    "SELECT COUNT(1) FROM pr_source_subscription_items WHERE source_url = ?",
                    bindings: [.text(url)]
                ) { $0.int(at: 0) } ?? 0

                if otherSubCount > 0 {
                    // 仍被其他订阅引用，仅重算有效启用态
                    affectedURLs.append(url)
                    continue
                }

                var state = try Self.loadLocalState(sourceURL: url, in: conn)
                    ?? PureReadSourceLocalState(sourceURL: url, isStandaloneLocal: false, userEnabled: true)

                if state.isStandaloneLocal {
                    // 本身就是本地独立源，保留
                    affectedURLs.append(url)
                    continue
                }

                if cleanupExclusiveSources {
                    if protectedSourceURLs.contains(url) {
                        state.isStandaloneLocal = true
                        state.pendingRemoteSource = nil
                        state.pendingRemoteSubscriptionID = nil
                        state.updatedAt = now
                        let rows = try Self.makeLocalStateRows([state], encoder: encoder)
                        try Self.upsertLocalStateRows(rows, in: conn)
                        affectedURLs.append(url)
                        protectedCount += 1
                    } else {
                        try conn.run("DELETE FROM pr_source_local_states WHERE source_url = ?", bindings: [.text(url)])
                        try conn.run("DELETE FROM pr_book_sources WHERE source_url = ?", bindings: [.text(url)])
                        deletedCount += 1
                    }
                } else {
                    // 不清理时，独占源全部安全转为本地独立源保留
                    state.isStandaloneLocal = true
                    state.pendingRemoteSource = nil
                    state.pendingRemoteSubscriptionID = nil
                    state.updatedAt = now
                    let rows = try Self.makeLocalStateRows([state], encoder: encoder)
                    try Self.upsertLocalStateRows(rows, in: conn)
                    affectedURLs.append(url)
                    keptLocalCount += 1
                }
            }

            if !affectedURLs.isEmpty {
                try Self.recomputeEffectiveEnabled(in: conn, sourceURLs: affectedURLs)
            }
            return (deletedCount, protectedCount, keptLocalCount)
        }
    }

    /// 一次性导入本地独立书源（保留已有书源的本地敏感 Cookie 与启用偏好，并标记为独立本地源）。
    /// 当 `respectLocalModifications` 为 `true` 时，自动跳过已在本地手动修改过的书源，避免覆盖用户规则。
    public func importStandaloneSources(
        _ sources: [PureReadBookSource],
        respectLocalModifications: Bool = true
    ) async throws {
        guard !sources.isEmpty else { return }
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        try await pool.writeTransaction { conn in
            var mergedSources: [PureReadBookSource] = []
            var statesToSave: [PureReadSourceLocalState] = []
            let now = Date()

            for incoming in sources {
                let existing: PureReadBookSource? = try conn.queryOne(
                    "SELECT payload FROM pr_book_sources WHERE source_url = ?",
                    bindings: [.text(incoming.bookSourceUrl)]
                ) { try? decoder.decode(PureReadBookSource.self, from: $0.data(at: 0)) } ?? nil

                let existingState = try Self.loadLocalState(sourceURL: incoming.bookSourceUrl, in: conn)
                if respectLocalModifications,
                   existing != nil,
                   existingState?.isRuleLocallyModified == true {
                    continue
                }

                var finalSource = incoming
                if let existing {
                    finalSource.header = PureReadSourceHeaderSanitizer.mergingHeaders(
                        remoteRaw: incoming.header,
                        localRaw: existing.header
                    )
                }

                var state = existingState
                    ?? PureReadSourceLocalState(
                        sourceURL: incoming.bookSourceUrl,
                        isStandaloneLocal: true,
                        userEnabled: incoming.enabled
                    )
                state.isStandaloneLocal = true
                if existing == nil {
                    state.userEnabled = incoming.enabled
                }
                state.updatedAt = now

                finalSource.enabled = state.userEnabled
                mergedSources.append(finalSource)
                statesToSave.append(state)
            }

            guard !mergedSources.isEmpty else { return }
            let sourceRows = try Self.makeSourceRows(mergedSources, encoder: encoder)
            try Self.upsertSourceRows(sourceRows, in: conn)
            let stateRows = try Self.makeLocalStateRows(statesToSave, encoder: encoder)
            try Self.upsertLocalStateRows(stateRows, in: conn)
            try Self.recomputeEffectiveEnabled(in: conn, sourceURLs: mergedSources.map(\.bookSourceUrl))
        }
    }

    /// 从备份快照恢复订阅与本地状态，并重算全部书源的有效启用态。
    public func restoreSubscriptionsAndLocalStates(
        subscriptions: [PureReadSourceSubscription],
        memberships: [PureReadSubscriptionMembership],
        localStates: [PureReadSourceLocalState]
    ) async throws {
        let encoder = JSONEncoder()
        try await pool.writeTransaction { conn in
            for sub in subscriptions {
                let payload = try encoder.encode(sub)
                let summaryJSON = sub.lastSummary.flatMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) }
                try Self.upsertSubscriptionRow(sub, payload: payload, summaryJSON: summaryJSON, in: conn)
            }
            if !memberships.isEmpty {
                let rows: [[PureReadSQLiteValue]] = memberships.map { m in
                    [
                        .text(m.subscriptionID),
                        .text(m.sourceURL),
                        .text(m.remoteRuleHash),
                        .double(m.lastSeenAt.timeIntervalSince1970)
                    ]
                }
                try conn.runBatch(
                    """
                    INSERT INTO pr_source_subscription_items(
                        subscription_id, source_url, remote_rule_hash, last_seen_at
                    ) VALUES(?, ?, ?, ?)
                    ON CONFLICT(subscription_id, source_url) DO UPDATE SET
                        remote_rule_hash = excluded.remote_rule_hash,
                        last_seen_at = excluded.last_seen_at
                    """,
                    rows: rows
                )
            }
            if !localStates.isEmpty {
                let rows = try Self.makeLocalStateRows(localStates, encoder: encoder)
                try Self.upsertLocalStateRows(rows, in: conn)
            }
            try Self.recomputeEffectiveEnabled(in: conn, sourceURLs: nil)
        }
    }

    // MARK: - 内部事务辅助方法

    private static func loadLocalState(
        sourceURL: String,
        in conn: PureReadSQLiteConnection
    ) throws -> PureReadSourceLocalState? {
        let decoder = JSONDecoder()
        return try conn.queryOne(
            """
            SELECT
                source_url,
                is_standalone_local,
                user_enabled,
                custom_group_override,
                is_weight_locked,
                is_rule_locally_modified,
                last_synced_rule_hash,
                pending_remote_payload,
                pending_remote_subscription_id,
                updated_at
            FROM pr_source_local_states
            WHERE source_url = ?
            """,
            bindings: [.text(sourceURL)]
        ) { row in
            let pendingPayload = row.optionalData(at: 7)
            let pendingSource = pendingPayload.flatMap { try? decoder.decode(PureReadBookSource.self, from: $0) }
            return PureReadSourceLocalState(
                sourceURL: row.string(at: 0),
                isStandaloneLocal: row.bool(at: 1),
                userEnabled: row.bool(at: 2),
                customGroupOverride: row.optionalString(at: 3),
                isWeightLocked: row.bool(at: 4),
                isRuleLocallyModified: row.bool(at: 5),
                lastSyncedRuleHash: row.optionalString(at: 6),
                pendingRemoteSource: pendingSource,
                pendingRemoteSubscriptionID: row.optionalString(at: 8),
                updatedAt: Date(timeIntervalSince1970: row.double(at: 9))
            )
        }
    }

    private static func upsertSubscriptionRow(
        _ subscription: PureReadSourceSubscription,
        payload: Data,
        summaryJSON: String?,
        in conn: PureReadSQLiteConnection
    ) throws {
        try conn.run(
            """
            INSERT INTO pr_source_subscriptions(
                id, name, url, enabled, sync_interval, wifi_only,
                auto_enable_new, removed_policy, etag, last_modified,
                last_synced_at, last_error, last_summary_json,
                sort_order, created_at, payload
            ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                url = excluded.url,
                enabled = excluded.enabled,
                sync_interval = excluded.sync_interval,
                wifi_only = excluded.wifi_only,
                auto_enable_new = excluded.auto_enable_new,
                removed_policy = excluded.removed_policy,
                etag = excluded.etag,
                last_modified = excluded.last_modified,
                last_synced_at = excluded.last_synced_at,
                last_error = excluded.last_error,
                last_summary_json = excluded.last_summary_json,
                sort_order = excluded.sort_order,
                payload = excluded.payload
            """,
            bindings: [
                .text(subscription.id),
                .text(subscription.name),
                .text(subscription.url),
                .bool(subscription.enabled),
                .text(subscription.syncInterval.rawValue),
                .bool(subscription.wifiOnly),
                .bool(subscription.autoEnableNewSources),
                .text(subscription.removedSourcePolicy.rawValue),
                .optionalText(subscription.etag),
                .optionalText(subscription.lastModified),
                .optionalDouble(subscription.lastSyncedAt?.timeIntervalSince1970),
                .optionalText(subscription.lastError),
                .optionalText(summaryJSON),
                .int(subscription.sortOrder),
                .double(subscription.createdAt.timeIntervalSince1970),
                .blob(payload)
            ]
        )
    }

    private static func makeSourceRows(
        _ sources: [PureReadBookSource],
        encoder: JSONEncoder
    ) throws -> [[PureReadSQLiteValue]] {
        try sources.map { source in
            let data = try encoder.encode(source)
            return [
                .text(source.bookSourceUrl),
                .text(source.bookSourceName),
                .optionalText(source.bookSourceGroup),
                .bool(source.enabled),
                .int(source.customOrder),
                .int(source.weight),
                .blob(data)
            ]
        }
    }

    private static func upsertSourceRows(
        _ rows: [[PureReadSQLiteValue]],
        in conn: PureReadSQLiteConnection
    ) throws {
        try conn.runBatch(
            """
            INSERT INTO pr_book_sources(
                source_url, source_name, source_group, enabled, custom_order, weight, payload
            ) VALUES(?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(source_url) DO UPDATE SET
                source_name = excluded.source_name,
                source_group = excluded.source_group,
                enabled = excluded.enabled,
                custom_order = excluded.custom_order,
                weight = excluded.weight,
                payload = excluded.payload
            """,
            rows: rows
        )
    }

    private static func makeLocalStateRows(
        _ states: [PureReadSourceLocalState],
        encoder: JSONEncoder
    ) throws -> [[PureReadSQLiteValue]] {
        try states.map { state in
            let pendingBlob = try state.pendingRemoteSource.map { try encoder.encode($0) }
            return [
                .text(state.sourceURL),
                .bool(state.isStandaloneLocal),
                .bool(state.userEnabled),
                .optionalText(state.customGroupOverride),
                .bool(state.isWeightLocked),
                .bool(state.isRuleLocallyModified),
                .optionalText(state.lastSyncedRuleHash),
                .optionalBlob(pendingBlob),
                .optionalText(state.pendingRemoteSubscriptionID),
                .double(state.updatedAt.timeIntervalSince1970)
            ]
        }
    }

    private static func upsertLocalStateRows(
        _ rows: [[PureReadSQLiteValue]],
        in conn: PureReadSQLiteConnection
    ) throws {
        try conn.runBatch(
            """
            INSERT INTO pr_source_local_states(
                source_url, is_standalone_local, user_enabled, custom_group_override,
                is_weight_locked, is_rule_locally_modified, last_synced_rule_hash,
                pending_remote_payload, pending_remote_subscription_id, updated_at
            ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(source_url) DO UPDATE SET
                is_standalone_local = excluded.is_standalone_local,
                user_enabled = excluded.user_enabled,
                custom_group_override = excluded.custom_group_override,
                is_weight_locked = excluded.is_weight_locked,
                is_rule_locally_modified = excluded.is_rule_locally_modified,
                last_synced_rule_hash = excluded.last_synced_rule_hash,
                pending_remote_payload = excluded.pending_remote_payload,
                pending_remote_subscription_id = excluded.pending_remote_subscription_id,
                updated_at = excluded.updated_at
            """,
            rows: rows
        )
    }

    /// 重算并物化 `pr_book_sources.enabled`（同时更新列与 `payload` BLOB）：
    /// 有效启用态 = `userEnabled && (isStandaloneLocal || existsEnabledSubscription)`。
    private static func recomputeEffectiveEnabled(
        in conn: PureReadSQLiteConnection,
        sourceURLs: [String]?
    ) throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        let enabledSubSourceURLs: Set<String> = Set(try conn.query(
            """
            SELECT DISTINCT i.source_url
            FROM pr_source_subscription_items i
            INNER JOIN pr_source_subscriptions s ON s.id = i.subscription_id
            WHERE s.enabled = 1
            """
        ) { $0.string(at: 0) })

        let targetURLs: [String]
        if let sourceURLs {
            targetURLs = Array(Set(sourceURLs))
        } else {
            targetURLs = try conn.query("SELECT source_url FROM pr_book_sources") { $0.string(at: 0) }
        }

        for url in targetURLs {
            guard let row: (enabled: Bool, payload: Data) = try conn.queryOne(
                "SELECT enabled, payload FROM pr_book_sources WHERE source_url = ?",
                bindings: [.text(url)],
                map: { ($0.bool(at: 0), $0.data(at: 1)) }
            ) else {
                continue
            }

            let state = try loadLocalState(sourceURL: url, in: conn)
            let userEnabled = state?.userEnabled ?? row.enabled
            let isStandalone = state?.isStandaloneLocal ?? true
            let hasEnabledSub = enabledSubSourceURLs.contains(url)
            let effectiveEnabled = userEnabled && (isStandalone || hasEnabledSub)

            guard var decoded = try? decoder.decode(PureReadBookSource.self, from: row.payload) else {
                if row.enabled != effectiveEnabled {
                    try conn.run(
                        "UPDATE pr_book_sources SET enabled = ? WHERE source_url = ?",
                        bindings: [.bool(effectiveEnabled), .text(url)]
                    )
                }
                continue
            }

            if row.enabled != effectiveEnabled || decoded.enabled != effectiveEnabled {
                decoded.enabled = effectiveEnabled
                let updatedPayload = try encoder.encode(decoded)
                try conn.run(
                    "UPDATE pr_book_sources SET enabled = ?, payload = ? WHERE source_url = ?",
                    bindings: [.bool(effectiveEnabled), .blob(updatedPayload), .text(url)]
                )
            }
        }
    }
}
