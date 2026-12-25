import Foundation
import XCTest
@testable import D101Core

/// 覆盖 SQLite 存储、Backup v2 互通、AutoBackup、Session/HostTable 回合与工具、Protocol v4 与隐私过滤。
final class BehaviorTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("d101-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeStore() throws -> (Store, URL) {
        let dir = try makeTempDir()
        let db = try SqliteDb(path: dir.appendingPathComponent("aicoc.db").path)
        return (try Store(db: db), dir)
    }

    func testStoreCrudAndNestedTransactions() throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }

        let ch = Character.create(name: "林默", attrs: Attrs(STR: 60, CON: 55, SIZ: 60, DEX: 70, APP: 50, INT: 75, POW: 65, EDU: 70), age: 28, skills: ["侦查": 65])
        try store.save(ch)
        XCTAssertEqual(store.character(ch.id)?.name, "林默")

        let b = Book(id: "b1", role: .module, title: "测试模组", text: "一间阴暗的旧书屋。")
        try store.save(b)
        XCTAssertEqual(store.book("b1")?.title, "测试模组")

        let g = Game(id: "g1", title: "旧书屋", seats: [Seat(id: Seat.kp, name: "KP", control: .ai), Seat(id: "p1", name: "玩家", control: .local, character: ch)], moduleId: "b1")
        try store.save(g)

        // 被存档引用的资料不能删
        XCTAssertThrowsError(try store.deleteBook("b1"))

        // 嵌套事务回滚
        struct RollbackTrigger: Error {}
        XCTAssertThrowsError(try store.transaction {
            try store.save(Character.create(name: "不该存在"))
            try store.transaction {
                throw RollbackTrigger()
            }
        })
        XCTAssertEqual(store.characters().count, 1)

        // 事件追加与撤回
        let appended = try store.append("g1", items: [
            .scene(title: "门口", description: "雨下个不停"),
            .message(.action, speaker: "林默", text: "推开木门"),
        ], by: "p1")
        XCTAssertEqual(appended.map(\.seq), [1, 2])
        XCTAssertEqual(store.log("g1").count, 2)

        try store.deleteGame("g1")
        XCTAssertNil(store.game("g1"))
        XCTAssertTrue(store.log("g1").isEmpty)
        XCTAssertNoThrow(try store.deleteBook("b1"))
    }

    func testBackupV2HandoutsWorldNotesAndNoKeyLeak() throws {
        let (store1, dir1) = try makeStore()
        let (store2, dir2) = try makeStore()
        defer {
            store1.close(); store2.close()
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
        }

        let ch = Character.create(name: "苏晚", skills: ["图书馆使用": 70])
        try store1.save(ch)
        var profile = LlmProfile(id: "llm1", name: "测试模型", kind: .openai, baseUrl: "https://example.com/v1", model: "gpt-test", hasKey: true)
        try store1.save(profile)
        let g = Game(id: "g1", title: "青潮测试", seats: [Seat(id: Seat.kp, name: "KP", control: .ai), Seat(id: "p1", name: "苏晚", control: .local, character: ch)])
        try store1.save(g)
        let fakePng = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        _ = try store1.append("g1", items: [.handout(handoutId: "h1", title: "信件", caption: "发黄的纸条", image: fakePng)], by: Seat.kp)
        store1.setSetting("notes:g1", "怀疑管家")
        store1.setSetting("world:g1", WorldNotes(npcs: ["管家": "行为可疑"], places: ["门厅": "积灰"]))

        let zipData = try Backup.export(store1)
        XCTAssertTrue(Backup.isBackup(zipData))

        let report = try Backup.import(store2, file: zipData)
        XCTAssertGreaterThan(report.added, 0)
        XCTAssertEqual(store2.character(ch.id)?.name, "苏晚")
        XCTAssertEqual(store2.profile("llm1")?.hasKey, false) // 密钥标志绝不随备份导出
        XCTAssertEqual(store2.setting("notes:g1", as: String.self), "怀疑管家")
        XCTAssertEqual(store2.setting("world:g1", as: WorldNotes.self)?.npcs["管家"], "行为可疑")

        let restoredLog = store2.log("g1")
        XCTAssertEqual(restoredLog.count, 1)
        if case .handout(let h) = restoredLog[0].kind {
            XCTAssertEqual(h.image, fakePng)
        } else {
            XCTFail("应还原 handout 事件")
        }

        // 再次导入相同数据应全部跳过
        let second = try Backup.import(store2, file: zipData)
        XCTAssertEqual(second.added, 0)
        XCTAssertEqual(second.copied, 0)
        XCTAssertGreaterThan(second.skipped, 0)

        // 自动备份与恢复
        let backupDir = dir1.appendingPathComponent("backups")
        XCTAssertTrue(try AutoBackup.run(store: store1, dir: backupDir, today: "2026-12-25"))
        XCTAssertFalse(try AutoBackup.run(store: store1, dir: backupDir, today: "2026-12-25"))
        XCTAssertEqual(AutoBackup.list(backupDir).count, 1)

        let secrets = MemorySecretStore()
        secrets.set("llm-llm1", value: "sk-secret-1234567890")
        let (store3, dir3) = try makeStore()
        defer { store3.close(); try? FileManager.default.removeItem(at: dir3) }
        _ = try AutoBackup.restore(store: store3, secrets: secrets, file: AutoBackup.list(backupDir)[0].url)
        profile.hasKey = true
        XCTAssertEqual(store3.profile("llm1")?.hasKey, true)
    }

    func testProtocolV4AndPrivacyFiltering() throws {
        let ch = Character.create(name: "陈屿", skills: ["潜行": 60])
        let msgs: [GuestMsg] = [
            .join(v: roomProtocolVersion, code: "123456", name: "小明", token: nil, lastSeq: 0),
            .spectate,
            .ready(true),
            .say(channel: .action, text: "推门", secret: false),
            .check(skill: "潜行", extra: CheckExtra(advantage: 1, luck: 0)),
        ]
        for m in msgs {
            let enc = try JsonCodec.encodeString(m)
            let dec = try JsonCodec.decode(GuestMsg.self, from: enc)
            XCTAssertEqual(dec, m)
        }

        let hostMsgs: [HostMsg] = [
            .welcome(title: "测试局", seatId: "p1", token: "tok", seats: [Seat(id: "p1", name: "陈屿", character: ch)], from: 0, events: [], busy: false, system: .coc7, check: nil, ready: ["p1"]),
            .ready(["p1"]),
            .draft(Draft(seatId: Seat.kp, text: "正在描写…", isPrivate: false)),
        ]
        for hm in hostMsgs {
            let enc = try JsonCodec.encodeString(hm)
            let dec = try JsonCodec.decode(HostMsg.self, from: enc)
            XCTAssertEqual(dec, hm)
        }

        // 隐私过滤：非 KP 看不到敌人精确 HP/护甲，队友看不到 ammo/items/skills
        let combat = Combat(round: 1, turn: 0, order: [
            Combatant(id: "npc0", name: "深潜者", dex: 50, seatId: nil, hp: 6, hpMax: 12, armor: 2, injury: "轻伤"),
        ])
        let rawLog: [GameEvent] = [
            GameLog.stamp(lastSeq: 0, body: .combat(combat), by: Seat.kp, vis: .public, ts: 1, id: "e1"),
            GameLog.stamp(lastSeq: 1, body: .status(seatId: "p2", set: StatusPatch(hp: 8, ammo: ["左轮": 4], ticked: ["侦查"], items: ["密钥"]), note: "变化"), by: Seat.kp, vis: .public, ts: 2, id: "e2"),
            GameLog.stamp(lastSeq: 2, body: .summary(upToSeq: 2, text: "秘密摘要"), by: Seat.kp, vis: .kp, ts: 3, id: "e3"),
        ]
        let filtered = Privacy.logForDevice(rawLog, viewer: "p1")
        XCTAssertEqual(filtered.count, 2)
        if case .combat(let cb) = filtered[0].kind, let npc = cb.combat?.order.first {
            XCTAssertNil(npc.hp)
            XCTAssertNil(npc.armor)
            XCTAssertEqual(npc.injury, "重伤")
        } else {
            XCTFail("缺少战斗事件")
        }
        if case .status(let st) = filtered[1].kind {
            XCTAssertNil(st.set.ammo)
            XCTAssertNil(st.set.ticked)
            XCTAssertNil(st.set.items)
        } else {
            XCTFail("缺少状态事件")
        }

        // RoomLink 往返
        let link = RoomLink(host: "192.168.1.10", port: 38917, code: "654321")
        XCTAssertEqual(RoomLink.parse(link.urlString), link)
    }

    @MainActor
    func testHostTableMockTurnRewriteAndSettle() async throws {
        final class MockTransport: LlmTransport, @unchecked Sendable {
            private let lock = NSLock()
            var responses: [String]
            init(_ responses: [String]) { self.responses = responses }

            func stream(url: String, headers: [String: String], body: String?, onChunk: @escaping (Int, String) -> Void) async throws {
                let next: String = lock.withLock {
                    responses.isEmpty ? "data: {\"choices\":[{\"delta\":{\"content\":\"完毕\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n" : responses.removeFirst()
                }
                onChunk(200, next)
            }
        }

        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }

        let secrets = MemorySecretStore()
        secrets.set("llm-m1", value: "sk-mock")
        try store.save(LlmProfile(id: "m1", name: "模拟模型", kind: .openai, baseUrl: "https://mock.local/v1", model: "mock-1", hasKey: true))

        let ch = Character.create(name: "周明", attrs: Attrs(STR: 50, CON: 60, SIZ: 60, DEX: 50, APP: 50, INT: 70, POW: 60, EDU: 70), age: 30, skills: ["侦查": 60])
        try store.save(ch)
        let game = Game(id: "g-mock", title: "模拟团", seats: [
            Seat(id: Seat.kp, name: "KP", control: .ai),
            Seat(id: "p1", name: "周明", control: .local, character: ch),
        ])
        try store.save(game)

        let transport = MockTransport([
            // 第一步调用 set_scene
            "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"c1\",\"function\":{\"name\":\"set_scene\",\"arguments\":\"{\\\"title\\\":\\\"钟楼\\\",\\\"description\\\":\\\"雾气弥漫\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\n",
            // 第二步叙述
            "data: {\"choices\":[{\"delta\":{\"content\":\"你站在古老的钟楼前。\"},\"finish_reason\":\"stop\"}],\"usage\":{\"prompt_tokens\":100,\"completion_tokens\":20}}\n\ndata: [DONE]\n\n",
            // 换个说法
            "data: {\"choices\":[{\"delta\":{\"content\":\"寒风卷过石阶，钟楼就在眼前。\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
        ])
        let services = Services(store: store, secrets: secrets, llm: LlmClient(transport: transport, secrets: secrets, retries: 0))
        let table = try HostTable.open(services: services, gameId: "g-mock")
        try await table.say(seatId: "p1", channel: .action, text: "抬头观察钟楼", secret: false)

        XCTAssertEqual(table.view.state.scene?.title, "钟楼")
        XCTAssertEqual(table.usage.totalTokens.input, 100)
        XCTAssertTrue(table.canRewrite)

        try await table.rewrite()
        XCTAssertEqual(table.view.state.scene?.title, "钟楼") // 保留场景事件
        let texts = table.view.state.events.compactMap { e -> String? in
            if case .message(let m) = e.kind, e.by == Seat.kp { return m.text }
            return nil
        }
        XCTAssertEqual(texts.last, "寒风卷过石阶，钟楼就在眼前。")
    }
}
