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
            .item(ItemMsg(action: "give", item: "绷带", count: 2, to: "p2", secret: true)),
            .item(ItemMsg(action: "edit", item: "怀表", detail: BagItem(id: "怀表", name: "怀表", note: "停了", weight: 0.5))),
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
            // 行动灵感
            "data: {\"choices\":[{\"delta\":{\"content\":\"- 推开钟楼的门\\n- 绕到后墙看看\"},\"finish_reason\":\"stop\"}],\"usage\":{\"prompt_tokens\":50,\"completion_tokens\":10}}\n\ndata: [DONE]\n\n",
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

        // 行动灵感：不进记录，计入用量，局面变化后作废
        let count = table.session.log.count
        try await table.ponder(seatId: "p1")
        XCTAssertEqual(table.ideasFor("p1"), ["推开钟楼的门", "绕到后墙看看"])
        XCTAssertEqual(table.session.log.count, count)
        XCTAssertEqual(table.usage.totalTokens.input, 150)
        XCTAssertFalse(table.pondering)
        do {
            try await table.ponder(seatId: Seat.kp)
            XCTFail("不能替 KP 想点子")
        } catch {}
        try await table.session.narrate("SECRET_KP_NOTE", vis: .kp)
        XCTAssertTrue(table.ideasFor("p1").isEmpty)

        // 只用该座位可见的内容；共用屏幕时只用公开内容
        try await table.session.narrate("ONLY_P1", vis: .seats(["p1"]))
        func prompt(shared: Bool) -> String {
            let r = Prompts.ideas(seats: table.game.seats, log: table.session.log, seatId: "p1", limits: Limits(context: 32000, output: 4000), shared: shared, avoid: ["推开钟楼的门"])
            return r.system + "\(r.messages)"
        }
        XCTAssertTrue(prompt(shared: false).contains("ONLY_P1"))
        XCTAssertTrue(prompt(shared: false).contains("推开钟楼的门"))
        XCTAssertFalse(prompt(shared: false).contains("SECRET_KP_NOTE"))
        XCTAssertFalse(prompt(shared: true).contains("ONLY_P1"))
    }

    private func waitUntil(_ timeoutMs: Int = 5000, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return await condition()
    }

    @MainActor
    func testRoomServerHostGuestEndToEnd() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }

        let secrets = MemorySecretStore()
        let services = Services(store: store, secrets: secrets, llm: LlmClient(secrets: secrets))
        let ch = Character.create(name: "沈岚", attrs: Attrs(STR: 50, CON: 60, SIZ: 55, DEX: 60, APP: 55, INT: 70, POW: 65, EDU: 65), age: 26, skills: ["侦查": 60])
        try store.save(ch)
        let game = Game(id: "g-room", title: "联机测试团", seats: [
            Seat(id: Seat.kp, name: "KP", control: .local),
            Seat(id: "p1", name: "空位1", control: .remote, character: nil),
        ])
        try store.save(game)

        let table = try HostTable.open(services: services, gameId: "g-room")
        let discPort = UInt16.random(in: 41000...49000)
        try table.openRoom(port: 0, discoveryPort: discPort, beaconTargets: ["127.0.0.1"])
        defer { table.closeRoom() }
        let port = table.roomPort
        let code = table.roomCode
        XCTAssertGreaterThan(port, 0)
        XCTAssertEqual(code.count, 6)

        // 1. 错误房间码被拒绝
        let badGuest = RoomGuest(info: JoinInfo(host: "127.0.0.1", port: port, code: "000000", name: "错码客"), retryMs: 5000)
        defer { badGuest.close() }
        let denied = await waitUntil { badGuest.status == .denied }
        XCTAssertTrue(denied, "错误房间码应被拒绝，实际状态：\(badGuest.status)")

        // 2. 正确房间码申请 -> 同意 -> 入座
        let guest = RoomGuest(info: JoinInfo(host: "127.0.0.1", port: port, code: code, name: "小王"), retryMs: 500)
        defer { guest.close() }
        let gotReq = await waitUntil { table.joins.count == 1 }
        XCTAssertTrue(gotReq, "房主应收到入房申请")
        table.joins.first?.reply(true)
        let inLobby = await waitUntil { guest.status == .lobby }
        XCTAssertTrue(inLobby, "同意后客端应进入大厅")
        XCTAssertEqual(guest.openSeats.count, 1)

        guest.sit(seatId: "p1", character: ch)
        let playing = await waitUntil { guest.status == .playing }
        XCTAssertTrue(playing, "入座后客端应进入 playing")
        XCTAssertEqual(table.seatedCount, 1)

        // 3. 房主发送公开事件与 KP 私密事件，验证可见范围隔离
        try await table.session.narrate("走廊里传来低沉的钟声。", vis: .public)
        try await table.session.narrate("（KP 暗记：门后藏着潜伏者）", vis: .kp)
        let gotPublic = await waitUntil {
            guest.log.contains {
                if case .message(let m) = $0.kind { return m.text.contains("钟声") }
                return false
            }
        }
        XCTAssertTrue(gotPublic, "客端应收到公开叙述")
        let leakedKp = guest.log.contains {
            if case .message(let m) = $0.kind { return m.text.contains("潜伏者") }
            return false
        }
        XCTAssertFalse(leakedKp, "客端绝不应收到 KP 私密内容")

        // 4. 旁观者模式
        let spec = RoomGuest(info: JoinInfo(host: "127.0.0.1", port: port, code: code, name: "旁观者"), retryMs: 500)
        defer { spec.close() }
        let specReq = await waitUntil { table.joins.count == 1 }
        XCTAssertTrue(specReq)
        table.joins.first?.reply(true)
        let specLobby = await waitUntil { spec.status == .lobby }
        XCTAssertTrue(specLobby)
        spec.spectate()
        let specPlaying = await waitUntil { spec.status == .playing && spec.seatId == Seat.spectator }
        XCTAssertTrue(specPlaying)
        XCTAssertEqual(table.spectatorCount, 1)
        var specErr: String?
        spec.onFailed = { specErr = $0 }
        try spec.act(.say(channel: .say, text: "偷偷插话", secret: false))
        let gotSpecErr = await waitUntil { specErr != nil }
        XCTAssertTrue(gotSpecErr, "旁观者发言应被房主拒绝")

        // 5. 我说完了 ready 同步
        try guest.setReady(true)
        let syncedReady = await waitUntil { table.readySeats.contains("p1") && guest.ready.contains("p1") }
        XCTAssertTrue(syncedReady, "ready 状态应双向同步")

        // 6. 远程 Gate 确认往返
        let gateTask = Task { () -> Bool in
            try await table.offerLuck(seat: table.view.state.seat("p1")!, result: Rules.check(skill: 50, difficulty: .regular, bonus: 0, rng: { _ in 5 }), cost: 3)
        }
        let gotGate = await waitUntil { guest.gates.count == 1 }
        XCTAssertTrue(gotGate, "远程玩家应收到幸运确认请求")
        try guest.answer(id: guest.gates[0].id, ok: true)
        let accepted = try await gateTask.value
        XCTAssertTrue(accepted)
    }

    @MainActor
    func testRoomBeaconAndScannerLoopback() async throws {
        let udpPort = UInt16.random(in: 42000...49000)
        var found: [DiscoveredRoom] = []
        let scanner = RoomScanner(port: udpPort, timeoutMs: 4000) { list in
            found = list
        }
        scanner.start()
        defer { scanner.stop() }

        let beacon = RoomBeacon(port: udpPort, interval: 0.2, extraTargets: ["127.0.0.1"]) {
            BeaconInfo(title: "雾港夜航", system: .coc7, port: 38917, seated: 2, open: 1)
        }
        beacon.start()
        defer { beacon.stop() }

        let discovered = await waitUntil(4000) { found.contains(where: { $0.title == "雾港夜航" && $0.port == 38917 }) }
        XCTAssertTrue(discovered, "应通过 UDP 信标发现局域网房间")
    }

    @MainActor
    func testBackpackNeverLosesItemsOrLeaksSecrets() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let secrets = MemorySecretStore()
        let services = Services(store: store, secrets: secrets, llm: LlmClient(secrets: secrets))
        var a = Character.create(name: "甲一")
        a.items = ["绷带×50", "怀表", "背包"]
        var b = Character.create(name: "乙二")
        b.items = ["绷带×50"]
        try store.save(Game(id: "g-bag", title: "背包", seats: [
            Seat(id: Seat.kp, name: "KP", control: .local),
            Seat(id: "p1", name: "甲", control: .local, character: a),
            Seat(id: "p2", name: "乙", control: .local, character: b),
        ]))
        let table = try HostTable.open(services: services, gameId: "g-bag")
        func held(_ id: String) -> [BagItem] { table.view.state.status[id]?.held ?? [] }
        func total(_ name: String) -> Int {
            (held("p1") + held("p2") + table.view.state.stash).filter { $0.name == name }.reduce(0) { $0 + $1.count }
        }

        // 同时转交和存放，总数不变
        var jobs: [Task<Void, Error>] = []
        for _ in 0..<15 {
            jobs.append(Task { @MainActor in try await table.item(seatId: "p1", ItemMsg(action: "give", item: "绷带", count: 2, to: "p2")) })
            jobs.append(Task { @MainActor in try await table.item(seatId: "p2", ItemMsg(action: "give", item: "绷带", count: 1, to: "p1")) })
            jobs.append(Task { @MainActor in try await table.item(seatId: "p1", ItemMsg(action: "stash", item: "绷带", count: 1)) })
        }
        for j in jobs { try await j.value }
        XCTAssertEqual(total("绷带"), 100)
        XCTAssertEqual(table.view.state.stash.first?.count, 15)

        // 说明和私下转交不能传给第三个人
        try await table.item(seatId: "p1", ItemMsg(action: "edit", item: "怀表", detail: BagItem(id: "怀表", name: "怀表", note: "SECRET_NOTE")))
        try await table.item(seatId: "p1", ItemMsg(action: "give", item: "怀表", to: "p2", secret: true))
        XCTAssertEqual(held("p2").last?.note, "SECRET_NOTE")
        let third = try JsonCodec.encodeString(Privacy.logForDevice(table.session.log, viewer: "p3"))
        XCTAssertFalse(third.contains("SECRET_NOTE"))
        XCTAssertFalse(third.contains("怀表"))

        // 物品名写错时不能先把伤害写进去
        let hp = table.view.state.status["p1"]!.hp
        do {
            try await table.session.act(name: "update_status", args: ["investigator": .string("p1"), "hp": .number(-3), "remove_items": .array([.string("飞船")])])
            XCTFail("应当报错")
        } catch is CocError {}
        XCTAssertEqual(table.view.state.status["p1"]?.hp, hp)

        // 角色卡上整理物品
        let packed = try await Actions.moveOnCard(a, ItemMsg(action: "edit", item: "背包", detail: BagItem(id: "背包", name: "背包", container: true)))
        XCTAssertEqual(packed.held.first(where: { $0.container })?.name, "背包")
        XCTAssertEqual(packed.items, a.items)
    }

    @MainActor
    func testMapsHideWhatPlayersHaveNotSeen() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let secrets = MemorySecretStore()
        let services = Services(store: store, secrets: secrets, llm: LlmClient(secrets: secrets))
        try store.save(Game(id: "g-map", title: "地图", seats: [
            Seat(id: Seat.kp, name: "KP", control: .local),
            Seat(id: "p1", name: "甲", control: .local, character: Character.create(name: "林默")),
        ]))
        let table = try HostTable.open(services: services, gameId: "g-map")
        func run(_ name: String, _ json: String, by: String = Seat.kp) async throws -> String {
            guard case .object(let args) = try JsonValue.parse(json) else { return "" }
            return try await table.session.act(name: name, args: args, by: by)
        }
        func sent(_ after: Int = 0) -> [GameEvent] { Privacy.logForDevice(table.session.log, viewer: "p1", after: after) }
        func player() -> MapState? { GameLog.replay(base: [], log: sent()).board }

        _ = try await run("draw_map", """
        {"title":"地窖","width":"8","height":4,"rooms":[{"name":"前厅","from":"A1","to":"D4"},{"name":"SECRET_ROOM","from":"E1","to":"H4"}],
         "doors":[{"at":"D2","side":"e"}],"labels":[{"at":"G3","text":"SECRET_LABEL","secret":true}],
         "tokens":[{"name":"林默","at":"A2"},{"name":"食尸鬼","at":"F2"}]}
        """)
        let first = try JsonCodec.encodeString(sent())
        for word in ["SECRET_ROOM", "SECRET_LABEL", "食尸鬼"] { XCTAssertFalse(first.contains(word), word) }
        XCTAssertEqual(player()?.map.rows[0], "....????")

        // 底图只给已探索的格子；撤回后再揭开会重新发送
        var tiles: [String: JsonValue] = [:]
        for y in 0..<4 {
            for x in 0..<8 { tiles[Cell(x, y).description] = .string("T\(x)_\(y)") }
        }
        let map = try XCTUnwrap(table.session.state.board?.map)
        _ = try await table.session.act(name: "edit_map", args: ["map": try JsonValue.from(map), "tiles": .object(tiles), "tile_head": .string("HEAD")])
        XCTAssertEqual(player()?.tiles["A1"], "T0_0")
        XCTAssertNil(player()?.tiles["F2"])
        let seq = table.session.state.lastSeq
        let open = "{\"at\":\"D2\",\"side\":\"e\",\"open\":true}"
        _ = try await run("map_door", open)
        XCTAssertEqual(player()?.tokens.contains { $0.name == "食尸鬼" }, true)
        try await table.session.retractFrom(seq: seq + 1)
        XCTAssertNil(player()?.tiles["F2"])
        _ = try await run("map_door", open)
        XCTAssertEqual(player()?.tiles["F2"], "T5_1")

        // 战斗中按移动力走：MOV 8 每轮 40 码，每格 2 码，共 20 格
        _ = try await run("combat", "{\"action\":\"start\",\"npcs\":[{\"name\":\"食尸鬼\",\"dex\":1,\"hp\":8}]}")
        try await table.stepToken(seatId: "p1", to: "C2")
        let token = try XCTUnwrap(table.session.state.board?.token("p1"))
        XCTAssertEqual(token.at, Cell(2, 1))
        XCTAssertEqual(token.moved, 2)
        do {
            try await table.stepToken(seatId: "p1", to: "F2")
            XCTFail("不能走到敌人所在的格子")
        } catch is CocError {}

        let msgs: [GuestMsg] = [.token(to: "C5"), .point(at: "A1")]
        for m in msgs { XCTAssertEqual(try JsonCodec.decode(GuestMsg.self, from: try JsonCodec.encodeString(m)), m) }
        let (draft, notes) = try Prompts.parseMap("好的：{\"rooms\":[{\"name\":\"厅\",\"from\":\"A1\",\"to\":\"C3\"}],\"doors\":[{\"at\":\"C2\",\"side\":\"e\"}],\"labels\":[{\"at\":\"Z9\",\"text\":\"x\"}]}", width: 6, height: 4)
        XCTAssertEqual(draft.areas.map(\.name), ["厅"])
        XCTAssertEqual(notes.count, 1)
    }

    /// 0.13 桌面：抽牌不重复、进度钟按轮推进、线索墙不泄露、选票保密、随备份迁移。
    @MainActor
    func testDeskToolsKeepSecretsAndSurviveRetract() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let secrets = MemorySecretStore()
        let services = Services(store: store, secrets: secrets, llm: LlmClient(secrets: secrets))
        try store.installTables()
        try store.save(Game(id: "g-desk", title: "桌", seats: [
            Seat(id: Seat.kp, name: "KP", control: .local),
            Seat(id: "p1", name: "甲", control: .local, character: Character.create(name: "林默")),
            Seat(id: "p2", name: "乙", control: .local, character: Character.create(name: "周岚")),
        ], tableIds: ["sample-poker", "sample-night"], lines: "虐待动物", veils: "血腥"))
        let table = try HostTable.open(services: services, gameId: "g-desk")
        func run(_ name: String, _ json: String) async throws -> String {
            guard case .object(let args) = try JsonValue.parse(json) else { return "" }
            return try await table.session.act(name: name, args: args)
        }
        func sent(_ viewer: String) throws -> String { try JsonCodec.encodeString(Privacy.logForDevice(table.session.log, viewer: viewer)) }
        func fails(_ part: String, _ body: () async throws -> Void) async {
            do {
                try await body()
                XCTFail("应当失败：\(part)")
            } catch {
                let text = (error as? CocError)?.message ?? "\(error)"
                XCTAssertTrue(text.contains(part), text)
            }
        }

        // 牌堆抽完之前不重复，暗抽玩家看不到
        for _ in 0..<6 { _ = try await run("draw_table", "{\"table\":\"扑克牌\",\"count\":9,\"hidden\":true}") }
        let drawn = Desk.drawn(table.session.state.events, "sample-poker")
        XCTAssertEqual(Set(drawn).count, 54)
        XCTAssertFalse(try sent("p1").contains("\"draw\""))
        let next = try await run("draw_table", "{\"table\":\"扑克牌\",\"text\":\"大王\"}")
        XCTAssertTrue(next.contains("重新洗牌") && next.contains("还剩 53 张"), next)

        // 进度钟随战斗的轮数推进，只给 KP 的不外传
        _ = try await run("clock", "{\"action\":\"start\",\"title\":\"SECRET_RITUAL\",\"size\":3,\"each_round\":1,\"hidden\":true}")
        _ = try await run("combat", "{\"action\":\"start\",\"npcs\":[{\"name\":\"食尸鬼\",\"dex\":1}]}")
        for _ in 0..<3 { _ = try await run("combat", "{\"action\":\"next\"}") }
        XCTAssertEqual(table.session.state.clocks.first?.value.filled, 1)
        XCTAssertFalse(try sent("p1").contains("SECRET_RITUAL"))
        let kp = Prompts.kp(table.session.state, lib: table.library, house: "", limits: Limits(context: 32000, output: 1000), safety: table.game.limits)
        XCTAssertTrue(kp.system.contains("绝不出现，也不要暗示：虐待动物"))
        XCTAssertTrue("\(kp.messages)".contains("SECRET_RITUAL 1/3（仅KP）"))

        // 线索墙：私密线索不能连到别人的私密线索，推理也不外传
        _ = try await run("give_clue", "{\"title\":\"CLUE_A\",\"text\":\"TEXT_A\",\"to\":[\"林默\"]}")
        _ = try await run("give_clue", "{\"title\":\"CLUE_B\",\"text\":\"TEXT_B\",\"to\":[\"周岚\"]}")
        try await table.session.narrate("一段叙述")
        let clues = table.session.state.clueList.map(\.clueId)
        try await table.wall(seatId: "p1", WallMsg(action: "pin", kind: .clue, ref: clues[0], x: 10, y: 20))
        try await table.wall(seatId: "p2", WallMsg(action: "pin", kind: .clue, ref: clues[1], x: 10, y: 20))
        try await table.wall(seatId: "p1", WallMsg(action: "pin", kind: .note, text: "管家在说谎"))
        func id(_ title: String) -> String { table.session.state.pins.first { $0.value.title == title }?.value.id ?? "" }
        await fails("找不到") { try await table.wall(seatId: "p1", WallMsg(action: "pin", kind: .clue, ref: clues[1])) }
        await fails("泄露") { try await table.wall(seatId: Seat.kp, WallMsg(action: "link", from: id("CLUE_A"), to: id("CLUE_B"))) }
        try await table.wall(seatId: "p1", WallMsg(action: "link", text: "LINK_A", from: id("CLUE_A"), to: id("")))
        let other = try sent("p2")
        for word in ["CLUE_A", "TEXT_A", "LINK_A"] { XCTAssertFalse(other.contains(word), word) }
        XCTAssertTrue(other.contains("管家在说谎"))
        // 撤回叙述后，墙上的东西和钉它的人都不变
        let said = try XCTUnwrap(table.session.state.events.last { if case .message = $0.kind { return true }; return false })
        try await table.session.retractFrom(seq: said.seq)
        XCTAssertEqual(table.session.state.pins.count, 3)
        XCTAssertEqual(table.session.state.links.count, 1)
        XCTAssertTrue(table.session.state.pins.contains { $0.by == "p2" })

        // 选票结束前只有人数，人到齐自动公布
        try await table.startVote(title: "往哪走", options: ["左", "右", "右"])
        let vote = try XCTUnwrap(table.session.state.vote)
        try await table.cast(seatId: "p1", voteId: vote.voteId, option: 0)
        try await table.cast(seatId: "p1", voteId: vote.voteId, option: 1)
        XCTAssertEqual(table.ballots, Ballots(voteId: vote.voteId, count: 1, total: 2))
        XCTAssertFalse(try sent("p2").contains("counts"))
        try await table.cast(seatId: "p2", voteId: vote.voteId, option: 1)
        XCTAssertNil(table.session.state.vote)
        XCTAssertTrue(try sent("p2").contains("\"counts\":[0,2]"))

        // 消息往返
        let guests: [GuestMsg] = [.wall(WallMsg(action: "move", id: "a", x: 1, y: 2)), .safety(.skip), .ballot(voteId: "v", option: 1)]
        for m in guests { XCTAssertEqual(try JsonCodec.decode(GuestMsg.self, from: try JsonCodec.encodeString(m)), m) }
        let hosts: [HostMsg] = [.timer(title: "沙漏", seconds: 90), .ballots(Ballots(voteId: "v", count: 1, total: 2))]
        for m in hosts { XCTAssertEqual(try JsonCodec.decode(HostMsg.self, from: try JsonCodec.encodeString(m)), m) }

        // 随机表跟着备份走，重名的另存一份
        let (store2, dir2) = try makeStore()
        defer { store2.close(); try? FileManager.default.removeItem(at: dir2) }
        try store2.save(try RandomTable.parse("晴\n雨", deck: false, id: "sample-night", title: "别的表"))
        _ = try Backup.import(store2, file: try Backup.export(store, gameId: "g-desk"))
        let moved = try XCTUnwrap(store2.game("g-desk"))
        XCTAssertEqual(store2.table(moved.tableIds?.last ?? "")?.title, "雨夜的小插曲（导入）")
        XCTAssertEqual(moved.lines, "虐待动物")
    }

    @MainActor
    func testCombatStepLimitPreservesCompletedActions() async throws {
        var calls = 0
        var seq = 0
        let session = Session(options: SessionOptions(
            seats: [Seat(id: "p1", name: "甲", character: Character.create(name: "甲"))],
            log: [], library: Library(module: nil, books: []), house: "",
            append: { items, by in
                items.map { e in
                    defer { seq += 1 }
                    return GameLog.stamp(lastSeq: seq, body: e, by: by)
                }
            },
            chat: { _, _, _ in
                calls += 1
                if calls > 12 { return ChatResult(text: "战斗继续。") }
                let next = ToolCall(id: String(calls), name: "combat", args: ["action": .string("next")])
                return ChatResult(text: "", toolCalls: [next], stop: .tool)
            },
            limits: { _ in Limits(context: 32000, output: 1000) }
        ))
        try await session.act(name: "combat", args: ["action": .string("start"), "npcs": .array([
            .object(["name": .string("守卫"), "dex": .number(99), "hp": .number(9)])
        ])])
        try await session.kpTurn()
        XCTAssertEqual(calls, 12)
        XCTAssertTrue(session.hitCombatStepLimit)
        let before = try XCTUnwrap(session.state.combat)
        XCTAssertEqual(before.round, 7)
        XCTAssertNil(before.order[before.turn].seatId)
        try await session.kpTurn()
        XCTAssertEqual(calls, 13)
        XCTAssertFalse(session.hitCombatStepLimit)
        XCTAssertEqual(session.state.combat, before)
    }

    @MainActor
    func testAiAttackWaitsForRegisteredHpBeforeRolling() async throws {
        let hit = ToolCall(id: "hit", name: "attack", args: ["investigator": .string("p1"), "target": .string("守卫"), "weapon": .string("徒手")])
        func start(_ hp: Int?) -> ToolCall {
            var npc: [String: JsonValue] = ["name": .string("守卫"), "dex": .number(10)]
            if let hp { npc["hp"] = .number(Double(hp)) }
            return ToolCall(id: "start", name: "combat", args: ["action": .string("start"), "npcs": .array([.object(npc)])])
        }
        let card = Character.create(name: "甲", attrs: Attrs(STR: 50, CON: 60, SIZ: 60, DEX: 55, APP: 45, INT: 70, POW: 60, EDU: 75))
        var rolls = [5, 1, 2]
        var seq = 0
        var replies = [[hit], [start(nil)], [start(9), hit]]
        var errors: [String] = []
        let session = Session(options: SessionOptions(
            seats: [Seat(id: "p1", name: "甲", character: card)], log: [], library: Library(module: nil, books: []), house: "",
            append: { items, by in items.map { e in
                defer { seq += 1 }
                return GameLog.stamp(lastSeq: seq, body: e, by: by)
            } },
            chat: { _, req, _ in
                if let last = req.messages.last, case .tool(_, _, let text, true) = last { errors.append(text) }
                if replies.isEmpty { return ChatResult(text: "守卫踉跄了一下。") }
                return ChatResult(text: "", toolCalls: replies.removeFirst(), stop: .tool)
            },
            limits: { _ in Limits(context: 32000, output: 1000) },
            rng: { _ in
                guard !rolls.isEmpty else { XCTFail("重复掷骰"); return 1 }
                return rolls.removeFirst()
            }
        ))
        try await session.kpTurn()
        XCTAssertEqual(errors.count, 2)
        XCTAssertTrue(errors.first?.contains("先用 combat start") == true)
        XCTAssertTrue(errors.last?.contains("填写 hp") == true)
        XCTAssertTrue(rolls.isEmpty)
        XCTAssertEqual(Actions.findEnemy(session.state, name: "守卫")?.hp, 7)
    }

    /// KP 在这一轮里开战并停在 AI 队友的回合时，队友接着行动，直到轮到真人。
    @MainActor
    func testCombatStartedMidTurnDoesNotStallOnAiMate() async throws {
        final class FightTransport: LlmTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var mateCount = 0
            private var kpCount = 0
            var mates: Int { lock.withLock { mateCount } }

            func stream(url: String, headers: [String: String], body: String?, onChunk: @escaping (Int, String) -> Void) async throws {
                let messages = (try? JsonValue.parse(body ?? ""))?["messages"]?.arrayValue ?? []
                let system = messages.first?["content"]?.stringValue ?? ""
                let last = messages.last?["role"]?.stringValue ?? ""
                let (text, args): (String, String?) = lock.withLock {
                    if system.contains("跑团里扮演调查员") {
                        mateCount += 1
                        return ("队友行动\(mateCount)。", nil)
                    }
                    if last == "tool" { return ("接着讲。", nil) }
                    kpCount += 1
                    if kpCount == 1 { return ("开场。", nil) }
                    if kpCount == 2 { return ("怪物扑来。", "{\"action\":\"start\",\"npcs\":[{\"name\":\"食尸鬼\",\"dex\":10,\"hp\":9}]}") }
                    return ("轮到下一位。", "{\"action\":\"next\"}")
                }
                var delta: [String: JsonValue] = ["content": .string(text)]
                if let args {
                    let function: JsonValue = .object(["name": .string("combat"), "arguments": .string(args)])
                    delta["tool_calls"] = .array([.object(["index": .number(0), "id": .string("c1"), "function": function])])
                }
                let choice: JsonValue = .object(["delta": .object(delta), "finish_reason": .string(args == nil ? "stop" : "tool_calls")])
                let line = try JsonCodec.encodeString(JsonValue.object(["choices": .array([choice])]))
                onChunk(200, "data: \(line)\n\ndata: [DONE]\n\n")
            }
        }

        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let secrets = MemorySecretStore()
        secrets.set("llm-m1", value: "sk-mock")
        try store.save(LlmProfile(id: "m1", name: "模拟模型", kind: .openai, baseUrl: "https://mock.local/v1", model: "mock-1", hasKey: true))
        func card(_ name: String, _ dex: Int) -> D101Core.Character {
            Character.create(name: name, attrs: Attrs(STR: 50, CON: 50, SIZ: 50, DEX: dex, APP: 50, INT: 50, POW: 50, EDU: 50))
        }
        try store.save(Game(id: "g-fight", title: "开战", seats: [
            Seat(id: Seat.kp, name: "KP", control: .ai),
            Seat(id: "p1", name: "我", control: .local, character: card("甲", 50)),
            Seat(id: "p2", name: "AI", control: .ai, character: card("乙", 90)),
        ]))
        let transport = FightTransport()
        let services = Services(store: store, secrets: secrets, llm: LlmClient(transport: transport, secrets: secrets, retries: 0))
        let table = try HostTable.open(services: services, gameId: "g-fight")
        try await table.advance()
        try await table.say(seatId: "p1", channel: .action, text: "我冲上去", secret: false)
        XCTAssertEqual(transport.mates, 2)
        let fight = try XCTUnwrap(table.session.state.combat)
        XCTAssertEqual(fight.order[fight.turn].seatId, "p1")
    }

    /// 安全牌：立刻停下正在进行的生成，记录里没有是谁；暂停后不能推进。
    @MainActor
    func testSafetyStopsGenerationAndNeverSaysWho() async throws {
        final class SlowTransport: LlmTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            private var last = ""
            var calls: Int { lock.withLock { count } }
            var body: String { lock.withLock { last } }

            private func piece(_ text: String, end: Bool) -> String {
                let tail = end ? ",\"finish_reason\":\"stop\"" : ""
                return "data: {\"choices\":[{\"delta\":{\"content\":\"\(text)\"}\(tail)}]}\n\n"
            }

            func stream(url: String, headers: [String: String], body: String?, onChunk: @escaping (Int, String) -> Void) async throws {
                let n: Int = lock.withLock {
                    count += 1
                    last = body ?? ""
                    return count
                }
                if n == 1 {
                    for _ in 0..<500 {
                        onChunk(200, piece("长长的叙述。", end: false))
                        try await Task.sleep(nanoseconds: 20_000_000)
                    }
                }
                onChunk(200, piece("画面一转，天亮了。", end: true) + "data: [DONE]\n\n")
            }
        }

        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let secrets = MemorySecretStore()
        secrets.set("llm-m1", value: "sk-mock")
        try store.save(LlmProfile(id: "m1", name: "模拟模型", kind: .openai, baseUrl: "https://mock.local/v1", model: "mock-1", hasKey: true))
        try store.save(Game(id: "g-safe", title: "安全", seats: [
            Seat(id: Seat.kp, name: "KP", control: .ai),
            Seat(id: "p1", name: "甲", control: .local, character: Character.create(name: "林默")),
        ]))
        let transport = SlowTransport()
        let services = Services(store: store, secrets: secrets, llm: LlmClient(transport: transport, secrets: secrets, retries: 0))
        let table = try HostTable.open(services: services, gameId: "g-safe")
        let turn = Task { @MainActor in try await table.advance() }
        let started = await waitUntil { table.draft != nil }
        XCTAssertTrue(started, "没有开始输出")
        try await table.safety(.skip)
        do {
            try await turn.value
            XCTFail("第一段生成应当被中断")
        } catch {}
        XCTAssertEqual(transport.calls, 2)
        XCTAssertTrue(transport.body.contains("有人按了“跳过”"))
        // 写到一半的内容正是不想看的，一并清掉
        XCTAssertFalse(transport.body.contains("长长的叙述"))
        let said = table.session.log.compactMap { e -> String? in
            if case .message(let m) = e.kind { return m.text }
            return nil
        }
        XCTAssertEqual(said, ["画面一转，天亮了。"])
        let raw = try JsonCodec.encodeString(table.session.log)
        XCTAssertTrue(raw.contains("\"by\":\"\(Desk.anyone)\""))
        XCTAssertTrue(Transcript.toMarkdown(title: "t", system: .coc7, seats: table.game.seats, log: table.session.log).contains("安全牌：跳过"))

        try await table.safety(.pause)
        XCTAssertTrue(table.session.state.paused)
        do {
            try await table.advance()
            XCTFail("暂停时不能推进")
        } catch let e as CocError { XCTAssertTrue(e.message.contains("暂停")) }
        XCTAssertEqual(transport.calls, 2)
        try await table.safety(.resume)
        XCTAssertFalse(table.session.state.paused)
        for e in table.session.log {
            if case .safety = e.kind { XCTAssertEqual(e.by, Desk.anyone) }
        }
    }

    @MainActor
    func testSeatManagementManualPatchAndCampaignDraft() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }

        let secrets = MemorySecretStore()
        let services = Services(store: store, secrets: secrets, llm: LlmClient(secrets: secrets))
        let ch1 = Character.create(name: "陈一", attrs: Attrs(STR: 50, CON: 60, SIZ: 60, DEX: 50, APP: 50, INT: 70, POW: 60, EDU: 65), age: 28, skills: ["侦查": 55])
        let ch2 = Character.create(name: "林二", attrs: Attrs(STR: 55, CON: 55, SIZ: 55, DEX: 60, APP: 50, INT: 65, POW: 60, EDU: 65), age: 24, skills: ["聆听": 60])
        try store.save(ch1)
        try store.save(ch2)

        let game = Game(id: "g-mgmt", title: "管理测试", seats: [
            Seat(id: Seat.kp, name: "KP", control: .local),
            Seat(id: "p1", name: "陈一", control: .local, character: ch1),
        ])
        try store.save(game)
        let table = try HostTable.open(services: services, gameId: "g-mgmt")

        // 添加/更新/移除座位
        try await table.addSeat(control: .ai, name: "林二", character: ch2)
        XCTAssertEqual(table.view.state.investigators.count, 2)
        try await table.updateSeat(seatId: "p2", control: .local, name: "林二本人", character: ch2)
        XCTAssertEqual(table.view.state.seat("p2")?.control, .local)
        XCTAssertEqual(table.view.state.seat("p2")?.name, "林二本人")
        try await table.removeSeat("p2")
        XCTAssertEqual(table.view.state.investigators.count, 1)

        // 手动修正数值
        let beforeHp = table.view.state.status["p1"]!.hp
        try await table.manualPatch(seatId: "p1", patch: StatusPatch(hp: beforeHp - 3), note: "摔下楼梯")
        XCTAssertEqual(table.view.state.status["p1"]?.hp, beforeHp - 3)

        // 撤回本人发言并取回原文
        try await table.say(seatId: "p1", channel: .action, text: "仔细检查门锁", secret: false)
        let retracted = try await table.retractLastMessage(by: "p1")
        XCTAssertEqual(retracted, "仔细检查门锁")

        // 离线回顾与战役草稿解析
        try await table.session.narrate("暴雨拍打着灯塔的玻璃。", vis: .public)
        let recap = try await table.generateRecap()
        XCTAssertTrue(recap.contains("灯塔"))

        let draft = Campaign.parseDraft("""
        ## 已知事实
        - 灯塔看守已失踪三天
        - 灯塔看守已失踪三天
        ## 人物关系
        - 港务长怀疑外来者
        ## 遗留线索
        - 锈蚀的黄铜钥匙
        """)
        XCTAssertEqual(draft.facts, ["灯塔看守已失踪三天"])
        XCTAssertEqual(draft.relations, ["港务长怀疑外来者"])
        XCTAssertEqual(draft.openClues, ["锈蚀的黄铜钥匙"])
    }

    @MainActor
    func testUpdateCheckerAutoCheckThrottleAndSkip() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }

        final class Clock: @unchecked Sendable {
            var now: Int64 = 100_000_000
            var calls: Int = 0
        }
        let clock = Clock()
        let latest = Release(
            version: "9.9.9",
            notes: "• 新增自动更新弹窗",
            files: [ReleaseFile(name: "D101-9.9.9-ios-unsigned.ipa", size: 2_097_152, sha256: "abc", url: "https://github.com/KiRenk0/D101/releases/download/v9.9.9/D101-9.9.9-ios-unsigned.ipa")]
        )
        let checker = UpdateChecker(
            store: store,
            version: "0.9.1",
            fetch: {
                clock.calls += 1
                return latest
            },
            now: { clock.now }
        )

        // 关闭自动检查时不拉取也不提示
        let off = await checker.checkQuietly(autoUpdate: false)
        XCTAssertNil(off)
        XCTAssertEqual(clock.calls, 0)

        // 首次开启检查拉取并持久化
        let first = await checker.checkQuietly(autoUpdate: true)
        XCTAssertEqual(first?.version, "9.9.9")
        XCTAssertEqual(clock.calls, 1)
        XCTAssertEqual(store.setting("update", as: UpdateState.self)?.found?.version, "9.9.9")

        // 24 小时内命中缓存，不重复请求但仍返回未忽略版本供弹窗提示
        clock.now += 3_600_000
        let cached = await checker.checkQuietly(autoUpdate: true)
        XCTAssertEqual(cached?.version, "9.9.9")
        XCTAssertEqual(clock.calls, 1)

        // 忽略后不再提示，但 newest 仍可见
        checker.skip(latest)
        XCTAssertNil(checker.notice)
        XCTAssertNotNil(checker.newest)
        let skipped = await checker.checkQuietly(autoUpdate: true)
        XCTAssertNil(skipped)
        XCTAssertEqual(clock.calls, 1)

        // 超过 24 小时后再次到期拉取
        clock.now += 86_400_000
        XCTAssertTrue(checker.isDue)
        let refreshed = await checker.checkQuietly(autoUpdate: true)
        XCTAssertNil(refreshed)
        XCTAssertEqual(clock.calls, 2)
    }
}
