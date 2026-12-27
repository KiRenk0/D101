import Combine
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
            .ready(.done),
            .ready(nil),
            .hold(on: true),
            .invite(seatId: "p2"),
            .ruling(rulingId: "r1", choice: .help, helper: "p2"),
            .ponder(off: true),
            .say(channel: .say, text: "别告诉别人", secret: false, to: ["p2"]),
            .share(eventId: "e1"),
            .memory(MemoryMsg(action: "add", kind: .goal, text: "查清推车", present: ["p1"], due: "周五天亮前")),
            .memory(MemoryMsg(action: "close", id: "m1")),
            .talk(seatId: "p2", text: "在想什么？"),
            .memory(MemoryMsg(action: "add", kind: .goal, text: "赶到诊所", dueDays: 3)),
            .base(BaseMsg(action: "store", base: "b1", item: "账本", count: 2)),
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
            .welcome(title: "测试局", seatId: "p1", token: "tok", seats: [Seat(id: "p1", name: "陈屿", character: ch)], from: 0, events: [], busy: false, system: .coc7, check: nil, ready: ["p1": .done]),
            .ready(["p1": .pass, "p2": .more]),
            .held(seatId: "p1"),
            .held(seatId: nil),
            .ideas(IdeasInfo(items: ["推门"], pondering: false, left: 3)),
            .draft(Draft(seatId: Seat.kp, text: "正在描写…", isPrivate: false)),
        ]
        for hm in hostMsgs {
            let enc = try JsonCodec.encodeString(hm)
            let dec = try JsonCodec.decode(HostMsg.self, from: enc)
            XCTAssertEqual(dec, hm)
        }

        // 字段名要与 Windows、Android 一致；另外两端可能把空值写成 null
        let wire: [(GuestMsg, String)] = [
            (.ready(.more), "{\"as\":\"more\",\"t\":\"ready\"}"),
            (.ready(nil), "{\"t\":\"ready\"}"),
            (.hold(on: false), "{\"on\":false,\"t\":\"hold\"}"),
            (.ruling(rulingId: "r1", choice: .`do`, helper: nil), "{\"choice\":\"do\",\"rulingId\":\"r1\",\"t\":\"ruling\"}"),
            (.share(eventId: "e1"), "{\"eventId\":\"e1\",\"t\":\"share\"}"),
            (.say(channel: .say, text: "嗨", secret: false, to: ["p2"]), "{\"channel\":\"say\",\"secret\":false,\"t\":\"say\",\"text\":\"嗨\",\"to\":[\"p2\"]}"),
            (.ponder(off: false), "{\"off\":false,\"t\":\"ponder\"}"),
            (.invite(seatId: "p2"), "{\"seatId\":\"p2\",\"t\":\"invite\"}"),
            (.memory(MemoryMsg(action: "close", id: "m1")), "{\"action\":\"close\",\"id\":\"m1\",\"t\":\"memory\"}"),
            (.base(BaseMsg(action: "take", base: "b1", item: "账本")), "{\"action\":\"take\",\"base\":\"b1\",\"item\":\"账本\",\"t\":\"base\"}"),
            (.talk(seatId: "p2", text: "嗨"), "{\"seatId\":\"p2\",\"t\":\"talk\",\"text\":\"嗨\"}"),
        ]
        for (m, text) in wire { XCTAssertEqual(try JsonCodec.encodeString(m, sortedKeys: true), text) }
        XCTAssertEqual(try JsonCodec.decode(GuestMsg.self, from: "{\"t\":\"ready\",\"as\":null}"), .ready(nil))
        XCTAssertEqual(try JsonCodec.encodeString(HostMsg.ready(["p1": .pass]), sortedKeys: true), "{\"ready\":{\"p1\":\"pass\"},\"t\":\"ready\"}")
        XCTAssertEqual(try JsonCodec.encodeString(HostMsg.held(seatId: "p1"), sortedKeys: true), "{\"seatId\":\"p1\",\"t\":\"held\"}")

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
        try guest.setStance(.done)
        let syncedReady = await waitUntil { table.readySeats.contains("p1") && guest.ready["p1"] == .done }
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

    // MARK: - 0.14：点名、沉默、插话、让过和开桌约定

    /// 按请求内容作答的模拟模型，并记下全部请求。
    private final class TalkTransport: LlmTransport, @unchecked Sendable {
        struct Reply {
            var text: String
            var tools: [(name: String, args: String)] = []
            /// 不为空时先逐段慢慢输出
            var slow: [String] = []
            /// 不是 200 时只返回一条错误
            var status = 200
        }

        private let lock = NSLock()
        private var seen: [JsonValue] = []
        /// 请求内容，以及这是第几次请求主持人
        private let reply: (JsonValue, Int) -> Reply
        private var kpCount = 0

        init(_ reply: @escaping (JsonValue, Int) -> Reply) { self.reply = reply }

        var requests: [JsonValue] { lock.withLock { seen } }
        var mateRequests: [JsonValue] { requests.filter { Self.isMate($0) } }
        var kpCalls: Int { lock.withLock { kpCount } }
        func forget() { lock.withLock { seen.removeAll() } }

        static func system(_ r: JsonValue) -> String { r["messages"]?.arrayValue?.first?["content"]?.stringValue ?? "" }
        static func last(_ r: JsonValue?) -> String { r?["messages"]?.arrayValue?.last?["content"]?.stringValue ?? "" }
        static func isMate(_ r: JsonValue) -> Bool { system(r).contains("跑团里扮演调查员") }

        private func line(_ delta: [String: JsonValue], finish: String?) throws -> String {
            var choice: [String: JsonValue] = ["delta": .object(delta)]
            if let finish { choice["finish_reason"] = .string(finish) }
            let body = try JsonCodec.encodeString(JsonValue.object(["choices": .array([.object(choice)])]))
            return "data: \(body)\n\n"
        }

        func stream(url: String, headers: [String: String], body: String?, onChunk: @escaping (Int, String) -> Void) async throws {
            let request = try JsonValue.parse(body ?? "{}")
            let r: Reply = lock.withLock {
                seen.append(request)
                if !Self.isMate(request) { kpCount += 1 }
                return reply(request, kpCount)
            }
            if r.status != 200 {
                onChunk(r.status, "{\"error\":{\"message\":\"bad\"}}")
                return
            }
            for piece in r.slow {
                onChunk(200, try line(["content": .string(piece)], finish: nil))
                try await Task.sleep(nanoseconds: 15_000_000)
            }
            var delta: [String: JsonValue] = ["content": .string(r.text)]
            if !r.tools.isEmpty {
                delta["tool_calls"] = .array(r.tools.enumerated().map { i, t -> JsonValue in
                    let function: JsonValue = .object(["name": .string(t.name), "arguments": .string(t.args)])
                    return .object(["index": .number(Double(i)), "id": .string("c\(i)"), "function": function])
                })
            }
            onChunk(200, try line(delta, finish: r.tools.isEmpty ? "stop" : "tool_calls") + "data: [DONE]\n\n")
        }
    }

    private func at(_ id: String, _ name: String, _ control: Control = .ai) -> Seat {
        Seat(id: id, name: id, control: control, character: Character.create(name: name))
    }

    @MainActor
    private func openTalk(_ store: Store, _ transport: TalkTransport, pace: Pace? = nil, manual: Bool = false, kp: Control = .ai, ideas: Int? = nil, _ seats: [Seat]) throws -> HostTable {
        let secrets = MemorySecretStore()
        let services = Services(store: store, secrets: secrets, llm: LlmClient(transport: transport, secrets: secrets, retries: 0))
        services.setPrefs(Prefs(manualRoll: manual))
        try store.save(LlmProfile(id: "x", name: "模拟模型", baseUrl: "https://mock.local/v1", model: "m"))
        try store.save(Game(id: "g", title: "雨夜诊所", seats: [Seat(id: Seat.kp, name: "KP", control: kp)] + seats, pace: pace, guestIdeas: ideas))
        return try HostTable.open(services: services, gameId: "g")
    }

    @MainActor
    private func said(_ table: HostTable) -> [String] {
        table.session.state.events.compactMap { e -> String? in
            if case .message(let m) = e.kind { return m.text }
            return nil
        }
    }

    @MainActor
    func testOnlyTheCalledMateAnswers() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { r, _ in
            guard TalkTransport.isMate(r) else { return .init(text: "雨还在下。") }
            return .init(text: TalkTransport.system(r).contains("扮演调查员 周岚") ? "周岚应声。" : "长风应声。")
        }
        let table = try openTalk(store, transport, [at("p1", "林默", .local), at("p2", "周岚"), at("p3", "顾长风")])
        try await table.advance()
        try await table.say(seatId: "p1", channel: .say, text: "长风，你去看后门。", secret: false)
        XCTAssertEqual(said(table), ["雨还在下。", "长风，你去看后门。", "长风应声。", "雨还在下。"])
        let called = try XCTUnwrap(transport.mateRequests.last)
        XCTAssertFalse(TalkTransport.system(called).contains("可以不说话"))

        // 私下告诉主持人的话，队友听不到，不算点名
        transport.forget()
        try await table.say(seatId: "p1", channel: .action, text: "我怀疑周岚拿了账本", secret: true)
        XCTAssertEqual(transport.mateRequests.count, 1)
        let asked = try XCTUnwrap(transport.mateRequests.first)
        XCTAssertTrue(TalkTransport.system(asked).contains("可以不说话"))
    }

    @MainActor
    func testMatesMayStaySilentAndPaceDecidesHowMany() async throws {
        let cases: [(PaceMates, Int, String)] = [
            (.quiet, 0, "{\"length\":\"short\",\"mates\":\"quiet\"}"),
            (.normal, 1, "{\"length\":\"short\"}"),
            (.lively, 2, "{\"length\":\"short\",\"mates\":\"lively\"}"),
        ]
        for (mates, asked, json) in cases {
            let (store, dir) = try makeStore()
            defer { store.close(); try? FileManager.default.removeItem(at: dir) }
            let transport = TalkTransport { r, _ in .init(text: TalkTransport.isMate(r) ? "【沉默】" : "医生摇了摇头。") }
            let table = try openTalk(store, transport, pace: Pace(length: .short, mates: mates), [at("p1", "林默", .local), at("p2", "周岚"), at("p3", "顾长风")])
            var drafts: [String] = []
            let watch = table.$draft.sink { d in
                if let d { drafts.append(d.text) }
            }
            defer { watch.cancel() }
            try await table.advance()
            try await table.say(seatId: "p1", channel: .say, text: "沈医生，账本在哪里？", secret: false)
            XCTAssertEqual(transport.mateRequests.count, asked)
            XCTAssertEqual(said(table), ["医生摇了摇头。", "沈医生，账本在哪里？", "医生摇了摇头。"])
            XCTAssertFalse(drafts.isEmpty)
            XCTAssertFalse(drafts.contains { $0.contains("沉") || $0.contains("【") })
            let first = try XCTUnwrap(transport.requests.first)
            XCTAssertTrue(TalkTransport.system(first).contains("每次大约 50–120 字"))

            // 默认值不写出，读回来不变
            let saved = try XCTUnwrap(store.game("g"))
            XCTAssertEqual(saved.pace, Pace(length: .short, mates: mates))
            XCTAssertEqual(try JsonCodec.encodeString(XCTUnwrap(saved.pace), sortedKeys: true), json)

            // 改回默认后不再保存，也不再写进提示词
            var plain = table.game
            plain.pace = Pace()
            try table.updateGame(plain)
            XCTAssertNil(store.game("g")?.pace)
            transport.forget()
            try await table.advance()
            let next = try XCTUnwrap(transport.requests.last)
            XCTAssertFalse(TalkTransport.system(next).contains("# 节奏"))
        }
    }

    @MainActor
    func testHoldStopsBeforeTheNextActionAndKeepsRolledDice() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, n in
            if n > 1 { return .init(text: "门仍然关着。") }
            return .init(text: "你贴着墙。", tools: [
                (name: "request_check", args: "{\"investigator\":\"林默\",\"skill\":\"潜行\"}"),
                (name: "set_scene", args: "{\"title\":\"药房\",\"description\":\"门开了\"}"),
            ])
        }
        let table = try openTalk(store, transport, manual: true, [at("p1", "林默", .local)])
        let turn = Task { @MainActor in try await table.advance() }
        let asked = await waitUntil { !table.gates.isEmpty }
        XCTAssertTrue(asked, "没有等待掷骰")

        // 正在等掷骰时喊停：这一骰照常掷完，后面的开门不再发生
        try await table.hold(seatId: "p1", on: true)
        XCTAssertTrue(table.busy)
        try await table.say(seatId: "p1", channel: .say, text: "先别开门！", secret: false)
        XCTAssertEqual(transport.kpCalls, 1)
        let finished = await waitUntil {
            if let g = table.gates.first { table.answer(gateId: g.id, ok: g.kind == .roll) }
            return !table.busy
        }
        XCTAssertTrue(finished, "没有停下")
        try await turn.value
        XCTAssertEqual(said(table), ["你贴着墙。", "先别开门！", "门仍然关着。"])
        let checks = Set(table.session.state.events.compactMap { e -> String? in
            if case .check(let c) = e.kind { return c.checkId }
            return nil
        })
        XCTAssertEqual(checks.count, 1)
        XCTAssertNil(table.session.state.scene)
        XCTAssertTrue(TalkTransport.last(transport.requests.last).contains("林默插话了"))
        XCTAssertNil(table.holder)
    }

    @MainActor
    func testHoldCutsNarrationThenResumes() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, n in
            if n > 1 { return .init(text: "接着讲。") }
            var pieces = ["你走向后门，"]
            for _ in 0..<300 { pieces.append("雨声很大。") }
            return .init(text: "讲完了。", slow: pieces)
        }
        let table = try openTalk(store, transport, [at("p1", "林默", .local), at("p2", "周岚", .local)])
        let turn = Task { @MainActor in try await table.advance() }
        let started = await waitUntil { (table.draft?.text.count ?? 0) > 20 }
        XCTAssertTrue(started, "没有开始叙述")
        try await table.hold(seatId: "p1", on: true)
        try await turn.value
        XCTAssertFalse(table.busy)
        XCTAssertNil(table.lastError)
        XCTAssertEqual(table.holder, "p1")
        XCTAssertEqual(said(table).count, 1)
        let cut = try XCTUnwrap(said(table).first)
        XCTAssertTrue(cut.hasPrefix("你走向后门"))
        XCTAssertLessThan(cut.count, 1400)

        // 同一时间只听一个人说
        do {
            try await table.hold(seatId: "p2", on: true)
            XCTFail("已经有人喊停")
        } catch let e as CocError { XCTAssertTrue(e.message.contains("林默"), e.message) }

        // 收回后从停下的地方接着讲
        try await table.hold(seatId: "p1", on: false)
        XCTAssertEqual(said(table), [cut, "接着讲。"])
        XCTAssertTrue(TalkTransport.last(transport.requests.last).contains("从停下的地方接着讲"))

        // 两名真人时，没喊停就只记录，不自动推进
        try await table.say(seatId: "p2", channel: .say, text: "我看看窗外", secret: false)
        XCTAssertEqual(transport.kpCalls, 2)
    }

    @MainActor
    func testHoldDuringRetryStillResumes() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, n in
            if n == 1 { return .init(text: "", status: 400) }
            if n == 2 { return .init(text: "讲完了。", slow: Array(repeating: "雨声很大。", count: 300)) }
            return .init(text: "接着讲。")
        }
        let table = try openTalk(store, transport, [at("p1", "林默", .local)])
        do {
            try await table.advance()
            XCTFail("第一次请求应当失败")
        } catch is LlmError {}
        let again = Task { @MainActor in try await table.retry() }
        let started = await waitUntil { (table.draft?.text.count ?? 0) > 20 }
        XCTAssertTrue(started, "重试后没有开始叙述")
        try await table.hold(seatId: "p1", on: true)
        try await table.say(seatId: "p1", channel: .say, text: "等一下", secret: false)
        try await again.value
        let done = await waitUntil { !table.busy }
        XCTAssertTrue(done)
        XCTAssertEqual(said(table).last, "接着讲。")
        XCTAssertTrue(TalkTransport.last(transport.requests.last).contains("林默插话了"))
    }

    /// 真正的停止仍会取消模型输出，并照旧抛出“已停止”。
    @MainActor
    func testStopStillCancelsTheWholeTurn() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, _ in .init(text: "讲完了。", slow: Array(repeating: "雨声很大。", count: 300)) }
        let table = try openTalk(store, transport, [at("p1", "林默", .local)])
        let turn = Task { @MainActor in try await table.advance() }
        let started = await waitUntil { table.draft != nil }
        XCTAssertTrue(started, "没有开始叙述")
        table.stop()
        do {
            try await turn.value
            XCTFail("应当中断")
        } catch let e as LlmError { XCTAssertEqual(e.kind, .aborted) }
        XCTAssertFalse(table.busy)
        XCTAssertFalse(table.session.held)
        XCTAssertEqual(said(table).count, 1)
        XCTAssertEqual(transport.kpCalls, 1)
    }

    @MainActor
    func testStancesAndInvitesTravelOverTheNetwork() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, _ in .init(text: "好。") }
        let table = try openTalk(store, transport, [at("p1", "林默", .local), Seat(id: "p2", name: "空位", control: .remote)])
        try table.openRoom(port: 0, discoveryPort: UInt16.random(in: 41000...49000), beaconTargets: ["127.0.0.1"])
        defer { table.closeRoom() }
        let guest = RoomGuest(info: JoinInfo(host: "127.0.0.1", port: table.roomPort, code: table.roomCode, name: "小李"), retryMs: 500)
        defer { guest.close() }
        let knocked = await waitUntil { !table.joins.isEmpty }
        XCTAssertTrue(knocked, "没有加入请求")
        table.joins.first?.reply(true)
        let lobby = await waitUntil { guest.status == .lobby }
        XCTAssertTrue(lobby)
        guest.sit(seatId: "p2", character: Character.create(name: "周岚"))
        let playing = await waitUntil { guest.status == .playing }
        XCTAssertTrue(playing)

        // 还要补充的人没说完之前，不会自动推进
        try await table.setStance(seatId: "p1", stance: .done)
        try guest.setStance(.more)
        let more = await waitUntil { table.stances["p2"] == .more }
        XCTAssertTrue(more)
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertEqual(table.readySeats, ["p1"])
        try guest.setStance(.pass)
        let advanced = await waitUntil { transport.requests.count == 1 && !table.busy }
        XCTAssertTrue(advanced, "全员表态后应当推进")
        XCTAssertTrue(TalkTransport.last(transport.requests.first).contains("周岚这轮选择让过"))
        let cleared = await waitUntil { guest.ready.isEmpty }
        XCTAssertTrue(cleared)

        // 加入者请主持人问问别人；记录里没有这件事
        let before = table.session.log.count
        try guest.act(.invite(seatId: "p1"))
        try guest.act(.hold(on: true))
        let held = await waitUntil { table.holder == "p2" && guest.holder == "p2" }
        XCTAssertTrue(held)
        XCTAssertEqual(table.session.log.count, before)
        try guest.act(.say(channel: .say, text: "我有个想法", secret: false))
        let released = await waitUntil { table.holder == nil && guest.holder == nil }
        XCTAssertTrue(released, "说完后应当放下")
        try await table.advance()
        XCTAssertTrue(TalkTransport.last(transport.requests.last).contains("让林默参与进来"))
        try await table.advance()
        XCTAssertFalse(TalkTransport.last(transport.requests.last).contains("参与进来"))

        // 喊停的人掉线后不再等他
        try guest.act(.hold(on: true))
        let again = await waitUntil { table.holder == "p2" }
        XCTAssertTrue(again)
        guest.close()
        let gone = await waitUntil { table.holder == nil }
        XCTAssertTrue(gone, "掉线后应当放下")
        XCTAssertEqual(table.readyTargets, ["p1"])
    }

    @MainActor
    func testCombatOrderIgnoresCalledNames() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { r, _ in .init(text: TalkTransport.isMate(r) ? "应声。" : "刀光一闪。") }
        let table = try openTalk(store, transport, [at("p1", "林默", .local), at("p2", "周岚")])
        try await table.session.act(name: "combat", args: ["action": .string("start"), "npcs": .array([
            .object(["name": .string("护工"), "dex": .number(99), "hp": .number(9)])
        ])])
        try await table.say(seatId: "p1", channel: .say, text: "周岚，快躲开！", secret: false)
        XCTAssertEqual(transport.kpCalls, 1)
        XCTAssertTrue(transport.mateRequests.isEmpty)
    }

    // MARK: - 0.15：先问清再掷骰、桌规、加入者的行动灵感

    private static let offer = "{\"investigator\":\"林默\",\"skill\":\"潜行\",\"difficulty\":\"hard\",\"goal\":\"躲进送药推车混进去\",\"risk\":\"被护工撞见会挨盘问\",\"fail\":\"SECRET_BOILER\"}"

    @MainActor
    @discardableResult
    private func act(_ table: HostTable, _ name: String, _ json: String) async throws -> String {
        guard case .object(let args) = try JsonValue.parse(json) else { throw CocError("参数不是对象") }
        return try await table.session.act(name: name, args: args)
    }

    @MainActor
    private func refused(_ what: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("应当报错：\(what)")
        } catch {
            XCTAssertTrue(error is CocError, "\(what)：\(error)")
        }
    }

    private func checks(_ events: [GameEvent]) -> [CheckBody] {
        events.compactMap { e -> CheckBody? in
            if case .check(let c) = e.kind { return c }
            return nil
        }
    }

    /// 让一名加入者入座，还没开房间时先打开。seat 为空表示旁观。
    @MainActor
    private func seatGuest(_ table: HostTable, seat: String? = "p2", name: String = "周岚", character: Character? = nil) async throws -> RoomGuest {
        if !table.roomOpen { try table.openRoom(port: 0, discoveryPort: UInt16.random(in: 41000...49000), beaconTargets: ["127.0.0.1"]) }
        let guest = RoomGuest(info: JoinInfo(host: "127.0.0.1", port: table.roomPort, code: table.roomCode, name: "小李"), retryMs: 500)
        let knocked = await waitUntil { !table.joins.isEmpty }
        XCTAssertTrue(knocked, "没有加入请求")
        table.joins.first?.reply(true)
        let lobby = await waitUntil { guest.status == .lobby }
        XCTAssertTrue(lobby, "没有进入大厅")
        if let seat { guest.sit(seatId: seat, character: character ?? Character.create(name: name)) } else { guest.spectate() }
        let playing = await waitUntil { guest.status == .playing }
        XCTAssertTrue(playing, "没有入座")
        return guest
    }

    @MainActor
    func testOfferStopsTheTurnThenRollsOnlyWhenAccepted() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, n in
            if n > 1 { return .init(text: "雨声盖住了轮子的响动。") }
            return .init(text: "推车就停在后门。", tools: [(name: "offer_ruling", args: Self.offer), (name: "set_scene", args: "{\"title\":\"诊所内\"}")])
        }
        let table = try openTalk(store, transport, [at("p1", "林默", .local)])
        try await table.say(seatId: "p1", channel: .action, text: "我躲进送药推车混进去", secret: false)

        // 问完就停：没有掷骰，也没有先把人写进诊所
        XCTAssertEqual(transport.kpCalls, 1)
        XCTAssertFalse(table.busy)
        XCTAssertEqual(table.view.state.rulings.count, 1)
        let r = try XCTUnwrap(table.view.state.rulings.first).body
        XCTAssertEqual([r.goal, r.check, r.risk], ["躲进送药推车混进去", "潜行（困难）", "被护工撞见会挨盘问"])
        XCTAssertNil(table.session.state.scene)
        XCTAssertTrue(checks(table.session.state.events).isEmpty)

        // 失败的后果只有 KP 知道
        XCTAssertFalse(try JsonCodec.encodeString(table.view.log).contains("SECRET_BOILER"))
        XCTAssertFalse(try JsonCodec.encodeString(Privacy.logForDevice(table.session.log, viewer: "p1")).contains("SECRET_BOILER"))
        XCTAssertFalse(Transcript.toMarkdown(title: "t", system: .coc7, seats: table.session.state.seats, log: table.session.log).contains("SECRET_BOILER"))
        // 存盘后读回来不变
        XCTAssertEqual(store.log("g"), table.session.log)

        await refused("别人不能替他决定") { try await table.answerRuling(seatId: "p9", rulingId: r.rulingId, choice: .`do`, helper: nil) }
        try await table.answerRuling(seatId: "p1", rulingId: r.rulingId, choice: .`do`, helper: nil)
        let rolled = checks(table.session.state.events)
        XCTAssertEqual(Set(rolled.map(\.checkId)).count, 1)
        let check = try XCTUnwrap(rolled.first)
        XCTAssertEqual(check.skillName, "潜行")
        XCTAssertEqual(check.result.difficulty, .hard)
        XCTAssertEqual(check.reason, "躲进送药推车混进去")
        let last = TalkTransport.last(transport.requests.last)
        XCTAssertTrue(last.contains("林默决定照做"))
        XCTAssertTrue(last.contains("SECRET_BOILER"))
        XCTAssertTrue(table.view.state.rulings.isEmpty)
        await refused("已经决定过了") { try await table.answerRuling(seatId: "p1", rulingId: r.rulingId, choice: .`do`, helper: nil) }
    }

    @MainActor
    func testRetryAfterAnErrorDoesNotRollAgain() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, n in n == 1 ? .init(text: "", status: 400) : .init(text: "好。") }
        let table = try openTalk(store, transport, [at("p1", "林默", .local)])
        try await act(table, "offer_ruling", Self.offer)
        let id = try XCTUnwrap(table.view.state.rulings.first).id
        do {
            try await table.answerRuling(seatId: "p1", rulingId: id, choice: .`do`, helper: nil)
            XCTFail("第一次请求应当失败")
        } catch is LlmError {}
        let rolled = checks(table.session.log).count
        XCTAssertGreaterThan(rolled, 0)
        try await table.retry()
        XCTAssertEqual(checks(table.session.log).count, rolled)
        XCTAssertTrue(TalkTransport.last(transport.requests.last).contains("林默决定照做"))
    }

    /// 照做后正在等掷骰时，安全牌也要立刻停得下来。
    @MainActor
    func testSafetyStopsWhileWaitingForTheRulingRoll() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, _ in .init(text: "好。") }
        let table = try openTalk(store, transport, manual: true, [at("p1", "林默", .local)])
        try await act(table, "offer_ruling", Self.offer)
        let id = try XCTUnwrap(table.view.state.rulings.first).id
        let turn = Task { @MainActor in try await table.answerRuling(seatId: "p1", rulingId: id, choice: .`do`, helper: nil) }
        let asked = await waitUntil { !table.gates.isEmpty }
        XCTAssertTrue(asked, "没有等待掷骰")
        try await table.safety(.pause)
        do {
            try await turn.value
            XCTFail("应当中断")
        } catch let e as LlmError { XCTAssertEqual(e.kind, .aborted) }
        XCTAssertFalse(table.busy)
        XCTAssertTrue(table.session.state.paused)
        XCTAssertTrue(checks(table.session.log).isEmpty)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    @MainActor
    func testChangingMindHelpAndDrop() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, _ in .init(text: "好。") }
        let table = try openTalk(store, transport, [at("p1", "林默", .local), at("p2", "周岚")])
        func open() throws -> String { try XCTUnwrap(table.view.state.rulings.first).id }

        // AI 队友不用征求同意；既不掷骰也没有代价时马上报错
        await refused("AI 队友") { try await act(table, "offer_ruling", Self.offer.replacingOccurrences(of: "林默", with: "周岚")) }
        await refused("没有代价") { try await act(table, "offer_ruling", "{\"investigator\":\"林默\",\"goal\":\"敲门\",\"fail\":\"\"}") }
        try await act(table, "offer_ruling", Self.offer)
        try await table.answerRuling(seatId: "p1", rulingId: try open(), choice: .drop, helper: nil)
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertTrue(table.view.state.rulings.isEmpty)

        try await act(table, "offer_ruling", Self.offer)
        try await table.answerRuling(seatId: "p1", rulingId: try open(), choice: .help, helper: "p2")
        XCTAssertTrue(TalkTransport.last(transport.requests.last).contains("林默想请周岚帮忙"))
        XCTAssertTrue(checks(table.session.log).isEmpty)

        // 直接改口：重新写行动就算
        try await act(table, "offer_ruling", Self.offer)
        try await table.say(seatId: "p1", channel: .action, text: "算了，我去敲门", secret: false)
        XCTAssertTrue(table.view.state.rulings.isEmpty)

        // 只有代价、不用掷骰
        try await act(table, "offer_ruling", "{\"investigator\":\"林默\",\"goal\":\"翻过后墙\",\"risk\":\"衣服会湿透\",\"fail\":\"\"}")
        try await table.answerRuling(seatId: "p1", rulingId: try open(), choice: .`do`, helper: nil)
        XCTAssertTrue(TalkTransport.last(transport.requests.last).contains("不用掷骰，直接叙述结果"))
    }

    @MainActor
    func testHumanKpRulesOnceAndKeepsTheHouseRule() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, _ in .init(text: "好。") }
        let table = try openTalk(store, transport, kp: .local, [at("p1", "林默", .local), Seat(id: "p2", name: "空位", control: .remote)])
        defer { table.closeRoom() }
        let guest = try await seatGuest(table)
        defer { guest.close() }
        try await act(table, "offer_ruling", Self.offer.replacingOccurrences(of: "林默", with: "周岚"))
        func offered() -> RulingBody? {
            guest.log.compactMap { e -> RulingBody? in
                if case .ruling(let b) = e.kind { return b }
                return nil
            }.first
        }
        let seen = await waitUntil { offered() != nil }
        XCTAssertTrue(seen, "加入者应当看到裁定")
        XCTAssertFalse(guest.log.contains { $0.isRulingNote })
        let ruling = try XCTUnwrap(offered())
        try guest.act(.ruling(rulingId: ruling.rulingId, choice: .`do`, helper: nil))
        func answerGates() {
            if let g = guest.gates.first { try? guest.answer(id: g.id, ok: g.kind == .roll) }
        }
        let rolled = await waitUntil {
            answerGates()
            return !self.checks(table.session.state.events).isEmpty
        }
        XCTAssertTrue(rolled, "照做后应当掷骰")
        // 失败时还会问要不要花幸运，一并回答掉
        _ = await waitUntil(400) {
            answerGates()
            return false
        }
        XCTAssertTrue(transport.requests.isEmpty)

        let rule = "{\"text\":\"推车里只能藏一个人\"}"
        try await act(table, "house_rule", rule)
        await refused("重复的规矩") { try await act(table, "house_rule", rule) }
        // 撤回剧情不会丢掉桌规，之后换 AI 主持也照此处理
        try await table.session.retractFrom(seq: 1)
        XCTAssertEqual(table.session.state.houseRules.count, 1)
        let kept = try XCTUnwrap(table.session.state.houseRules.first)
        let synced = await waitUntil { GameLog.replay(base: [], log: guest.log).houseRules.count == 1 }
        XCTAssertTrue(synced, "加入者应当看到桌规")
        try await table.setKpControl(.ai)
        try await table.advance()
        let request = try XCTUnwrap(transport.requests.last)
        XCTAssertTrue(TalkTransport.system(request).contains("推车里只能藏一个人"))
        try await table.session.act(name: "house_rule", args: ["id": .string(kept.ruleId), "remove": .bool(true)])
        XCTAssertTrue(table.session.state.houseRules.isEmpty)
    }

    @MainActor
    func testGuestsGetTheirOwnIdeasWithinTheHostsLimit() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, n in n == 1 ? .init(text: "", status: 400) : .init(text: "- 翻看登记簿\n- 向沈医生搭话") }
        let table = try openTalk(store, transport, ideas: 1, [at("p1", "林默", .local), Seat(id: "p2", name: "空位", control: .remote)])
        defer { table.closeRoom() }
        try await act(table, "whisper", "{\"to\":[\"林默\"],\"text\":\"WHISPER_LIN\"}")
        let guest = try await seatGuest(table)
        defer { guest.close() }
        var errors: [String] = []
        guest.onFailed = { errors.append($0) }
        let ready = await waitUntil { guest.ideas.left == 1 }
        XCTAssertTrue(ready, "还能用一次")

        // 请求失败不算次数
        try guest.act(.ponder(off: false))
        let failed = await waitUntil { errors.count == 1 && !guest.ideas.pondering && guest.ideas.left == 1 }
        XCTAssertTrue(failed, "失败不应计入次数")

        try guest.act(.ponder(off: false))
        let got = await waitUntil { !guest.ideas.pondering && guest.ideas.items.count == 2 }
        XCTAssertTrue(got, "没有收到灵感")
        XCTAssertEqual(guest.ideas.items, ["翻看登记簿", "向沈医生搭话"])
        XCTAssertEqual(guest.ideas.left, 0)
        // 只用本人看得到的内容；房主自己的灵感互不影响
        XCTAssertFalse(try JsonCodec.encodeString(transport.requests).contains("WHISPER_LIN"))
        XCTAssertTrue(table.ideasFor("p1").isEmpty)

        try guest.act(.ponder(off: false))
        let limited = await waitUntil { errors.count == 2 }
        XCTAssertTrue(limited)
        XCTAssertTrue(errors.last?.contains("次数用完") == true, errors.last ?? "")
        XCTAssertEqual(transport.requests.count, 2)

        var next = table.game
        next.guestIdeas = 5
        try table.updateGame(next)
        let widened = await waitUntil { guest.ideas.left == 4 }
        XCTAssertTrue(widened, "放宽后可以再用")
        next.guestIdeas = 0
        try table.updateGame(next)
        let closed = await waitUntil { guest.ideas.left == 0 }
        XCTAssertTrue(closed)
        next.guestIdeas = Game.defaultGuestIdeas
        try table.updateGame(next)
        XCTAssertNil(store.game("g")?.guestIdeas)
    }

    func testEveryRuleSystemHasItsOwnRulingTool() throws {
        let keys: [RuleSystem: String] = [.coc7: "difficulty", .dnd5e: "dc", .cpred: "dv", .custom: "dice"]
        for s in RuleSystem.allCases {
            let found = Actions.toolsFor(s).filter { $0.name == "offer_ruling" }
            XCTAssertEqual(found.count, 1, s.rawValue)
            let tool = try XCTUnwrap(found.first)
            let key = try XCTUnwrap(keys[s])
            XCTAssertTrue("\(tool.parameters)".contains("\"\(key)\""), s.rawValue)
        }
    }

    // MARK: - 0.16：递纸条、分头行动、转述和公共桌面。重点是谁都不能看到不该看的

    private static let splitUp = "{\"action\":\"split\",\"groups\":[{\"title\":\"诊所组\",\"members\":[\"林默\",\"周岚\"]},{\"title\":\"后门组\",\"members\":[\"顾长风\"]}]}"

    @MainActor
    private func wire(_ table: HostTable, _ viewer: String) throws -> String {
        try JsonCodec.encodeString(Privacy.logForDevice(table.session.log, viewer: viewer))
    }

    @MainActor
    private func fails(_ part: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("应当报错：\(part)")
        } catch {
            let text = (error as? CocError)?.message ?? "\(error)"
            XCTAssertTrue(text.contains(part), text)
        }
    }

    @MainActor
    func testNotesReachOnlyTheirReaders() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { r, _ in .init(text: TalkTransport.isMate(r) ? "REPLY_ZHOU" : "好。") }
        let table = try openTalk(store, transport, [at("p1", "林默", .local), at("p2", "周岚"), at("p3", "顾长风")])
        try await table.say(seatId: "p1", channel: .say, text: "NOTE_LIN", secret: false, to: ["p2"])

        // 只有收到纸条的 AI 队友私下回答，主持人不推进
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(transport.kpCalls, 0)
        XCTAssertTrue(TalkTransport.last(transport.requests.first).contains("林默私下对周岚说了话"))
        for viewer in ["p3", Seat.spectator] {
            let seen = try wire(table, viewer)
            XCTAssertFalse(seen.contains("NOTE_LIN") || seen.contains("REPLY_ZHOU"), viewer)
        }
        let mine = try wire(table, "p1")
        XCTAssertTrue(mine.contains("NOTE_LIN") && mine.contains("REPLY_ZHOU"))
        XCTAssertEqual(said(table), ["NOTE_LIN", "REPLY_ZHOU"])
        await fails("找不到要告诉的人") { try await table.say(seatId: "p1", channel: .say, text: "x", secret: false, to: ["p9"]) }

        // 导出、公共桌面和别的队友的提示词里都没有
        XCTAssertFalse(Transcript.toMarkdown(title: "t", system: .coc7, seats: table.session.state.seats, log: table.session.log).contains("NOTE_LIN"))
        XCTAssertFalse(try JsonCodec.encodeString(table.publicView().log).contains("NOTE_LIN"))
        let limits = Limits(context: 32000, output: 1000)
        XCTAssertFalse("\(Prompts.player(seats: table.game.seats, log: table.session.log, seatId: "p3", limits: limits).messages)".contains("NOTE_LIN"))
        XCTAssertTrue("\(Prompts.kp(table.session.state, lib: table.library, house: "", limits: limits).messages)".contains("NOTE_LIN"))
    }

    @MainActor
    func testSplitGroupsNeverSeeEachOther() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, n in
            switch n {
            case 1: return .init(text: "你们分头走。", tools: [(name: "split_party", args: Self.splitUp), (name: "set_scene", args: "{\"title\":\"SECRET_PHARMACY\"}")])
            case 2: return .init(text: "SECRET_LEDGER 就在柜子里。", tools: [
                (name: "apply_damage", args: "{\"investigator\":\"林默\",\"damage\":\"2\"}"),
                (name: "split_party", args: "{\"action\":\"focus\",\"to\":\"顾长风\"}"),
            ])
            case 3: return .init(text: "SECRET_ALLEY 里有人抽烟。")
            default: return .init(text: "好。")
            }
        }
        let table = try openTalk(store, transport, [
            at("p1", "林默", .local), Seat(id: "p2", name: "空位", control: .remote), Seat(id: "p3", name: "空位", control: .remote),
        ])
        defer { table.closeRoom() }
        let zhou = try await seatGuest(table)
        defer { zhou.close() }
        let gu = try await seatGuest(table, seat: "p3", name: "顾长风")
        defer { gu.close() }
        let watcher = try await seatGuest(table, seat: nil)
        defer { watcher.close() }
        var drafts: [String] = []
        let watch = gu.$draft.sink { d in
            if let d { drafts.append(d.text) }
        }
        defer { watch.cancel() }
        func seen(_ g: RoomGuest) throws -> String { try JsonCodec.encodeString(g.log) }

        try await table.advance()
        let switched = await waitUntil {
            if case .message(let m)? = gu.log.last?.kind { return m.text == "SECRET_ALLEY 里有人抽烟。" }
            return false
        }
        XCTAssertTrue(switched, "镜头没有切到后门组")
        let behind = try seen(gu)
        XCTAssertFalse(behind.contains("SECRET_PHARMACY") || behind.contains("SECRET_LEDGER"))
        XCTAssertFalse(drafts.contains { $0.contains("LEDGER") })
        let inside = try seen(zhou)
        XCTAssertTrue(inside.contains("SECRET_LEDGER"))
        XCTAssertFalse(inside.contains("SECRET_ALLEY"))
        XCTAssertFalse(try seen(watcher).contains("SECRET"))
        XCTAssertFalse(try JsonCodec.encodeString(table.view.log).contains("SECRET_ALLEY"))
        XCTAssertFalse(try JsonCodec.encodeString(table.publicView().log).contains("SECRET"))
        // 受伤也不会让另一组知道
        func hurt(_ log: [GameEvent]) -> Bool {
            log.contains { e in
                if case .status(let b) = e.kind { return b.seatId == "p1" }
                return false
            }
        }
        XCTAssertTrue(hurt(table.session.log))
        XCTAssertFalse(hurt(gu.log))

        // 只等镜头所在那组；只有一个人时，说完就推进
        XCTAssertEqual(table.readyTargets, ["p3"])
        try await table.say(seatId: "p1", channel: .action, text: "SECRET_LIN_WAITS", secret: false)
        XCTAssertEqual(transport.kpCalls, 3)
        try gu.act(.say(channel: .action, text: "我躲到垃圾桶后面", secret: false))
        let advanced = await waitUntil { transport.kpCalls == 4 && !table.busy }
        XCTAssertTrue(advanced, "后门组应当推进")
        XCTAssertTrue(TalkTransport.last(transport.requests.last).contains("镜头在“后门组”"))

        // 投票仍算全体
        try await table.startVote(title: "往哪走", options: ["左", "右"])
        XCTAssertEqual(table.ballots?.total, 3)
        try await table.endVote(cancel: true)

        // 共用地图不能动，也不能隔着两处转交东西
        await fails("分头行动") { try await act(table, "draw_map", "{\"title\":\"x\",\"width\":5,\"height\":5}") }
        await fails("分头行动") { try table.point(at: "A1") }
        try await act(table, "update_status", "{\"investigator\":\"林默\",\"add_items\":[\"账本\"]}")
        await fails("不在这里") { try await act(table, "move_item", "{\"investigator\":\"林默\",\"action\":\"give\",\"item\":\"账本\",\"to\":\"顾长风\"}") }
        // 公共物品的清单人人看得到，分头时改动会让另一组知道这边的事
        await fails("公共物品") { try await act(table, "move_item", "{\"investigator\":\"林默\",\"action\":\"stash\",\"item\":\"账本\"}") }

        // 断线重连后仍然只有该看的
        let again = RoomGuest(info: JoinInfo(host: "127.0.0.1", port: table.roomPort, code: table.roomCode, name: "p3", token: gu.token), retryMs: 500)
        defer { again.close() }
        let back = await waitUntil { again.status == .playing }
        XCTAssertTrue(back, "重连失败")
        let hidden = ["SECRET_PHARMACY", "SECRET_LEDGER", "SECRET_LIN", "账本"]
        for word in hidden { XCTAssertFalse(try seen(again).contains(word), word) }

        // 会合：伤势补上，经历不补
        try await act(table, "split_party", "{\"action\":\"join\"}")
        let joined = await waitUntil { hurt(again.log) && GameLog.replay(base: again.seats, log: again.log).split == nil }
        XCTAssertTrue(joined, "没有会合")
        XCTAssertEqual(GameLog.replay(base: again.seats, log: again.log).status["p1"]?.hp, table.session.state.status["p1"]?.hp)
        for word in hidden { XCTAssertFalse(try seen(again).contains(word), word) }

        // 由玩家决定告诉大家什么；没看到的人不能转述
        let ledger = try XCTUnwrap(table.session.state.events.first { e in
            if case .message(let m) = e.kind { return m.text.hasPrefix("SECRET_LEDGER") }
            return false
        })
        let before = table.session.log.count
        try again.act(.share(eventId: ledger.id))
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(table.session.log.count, before)
        try zhou.act(.share(eventId: ledger.id))
        let told = await waitUntil {
            again.log.contains { e in
                if case .message(let m) = e.kind { return e.by == "p2" && m.text.contains("告诉了大家") && m.text.contains("SECRET_LEDGER") }
                return false
            }
        }
        XCTAssertTrue(told, "周岚的转述没有送到")
    }

    /// 写入只有一个出口：各种动作写出的内容，另一组都看不到。
    @MainActor
    func testEveryWriteIsScopedWhileSplit() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let table = try openTalk(store, TalkTransport { _, _ in .init(text: "好。") }, kp: .local, [at("p1", "林默", .local), at("p2", "周岚", .local), at("p3", "顾长风", .local)])
        try await act(table, "split_party", Self.splitUp)
        try await table.session.narrate("SECRET_A")
        try await table.session.npc(name: "SECRET_B", text: "嘘")
        try await table.session.say(seatId: "p1", channel: .action, text: "SECRET_C")
        try await act(table, "roll_dice", "{\"expr\":\"1D6\",\"label\":\"SECRET_D\"}")
        try await act(table, "give_clue", "{\"title\":\"SECRET_E\",\"text\":\"x\"}")
        try await act(table, "set_scene", "{\"title\":\"SECRET_F\"}")
        try await act(table, "request_check", "{\"investigator\":\"周岚\",\"skill\":\"侦查\",\"reason\":\"SECRET_G\"}")
        try await act(table, "npc_check", "{\"npc\":\"SECRET_H\",\"skill\":\"潜行\",\"value\":50,\"hidden\":false}")
        try await act(table, "san_check", "{\"investigator\":\"林默\",\"loss\":\"0/1\",\"reason\":\"SECRET_I\"}")
        try await table.manualPatch(seatId: "p1", patch: StatusPatch(luck: 1), note: "SECRET_J")
        try await table.session.sendHandout(title: "SECRET_K", caption: "", image: "data:image/png;base64,AAAA")
        try await act(table, "offer_ruling", "{\"investigator\":\"林默\",\"goal\":\"SECRET_L\",\"risk\":\"x\",\"fail\":\"\"}")
        let ruling = try XCTUnwrap(table.session.state.rulings.first).body
        await fails("会合后才能帮忙") {
            try await table.answerRuling(seatId: "p1", rulingId: ruling.rulingId, choice: .help, helper: "p3")
        }
        XCTAssertEqual(table.session.state.rulings.first?.body, ruling)
        try await act(table, "prop", "{\"name\":\"配电箱\",\"state\":\"SECRET_M\"}")
        try await act(table, "assist", "{\"helper\":\"周岚\",\"target\":\"林默\",\"how\":\"SECRET_N\"}")
        for viewer in ["p3", Seat.spectator] {
            let seen = try wire(table, viewer)
            for letter in "ABCDEFGHIJKLMN" { XCTAssertFalse(seen.contains("SECRET_\(letter)"), "\(viewer) 看到了 \(letter)") }
        }
        let near = try wire(table, "p2")
        for letter in "ABCDEFGHIJKLMN" { XCTAssertTrue(near.contains("SECRET_\(letter)"), "同组看不到 \(letter)") }
        // 场外发言所有人都能看到
        try await table.session.say(seatId: "p1", channel: .ooc, text: "OPEN_TALK")
        XCTAssertTrue(try wire(table, "p3").contains("OPEN_TALK"))
        // 另一组自己说的话，镜头这边也看不到
        try await table.session.say(seatId: "p3", channel: .action, text: "SECRET_ALLEY")
        XCTAssertFalse(try wire(table, "p1").contains("SECRET_ALLEY"))
    }

    /// 几个人共用屏幕、又分在两组时，写到一半的内容不能闪出来。
    @MainActor
    func testSharedScreenNeverShowsAnotherGroupsDraft() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, n in
            n == 1 ? .init(text: "你们分头走。", tools: [(name: "split_party", args: Self.splitUp)]) : .init(text: "SECRET_LEDGER 就在柜子里。")
        }
        let table = try openTalk(store, transport, [at("p1", "林默", .local), at("p2", "周岚", .local), at("p3", "顾长风", .local)])
        var drafts: [String] = []
        let watch = table.$draft.sink { d in
            if let d { drafts.append(d.text) }
        }
        defer { watch.cancel() }
        try await table.advance()
        XCTAssertTrue(table.shared)
        XCTAssertEqual(table.recapViewer, Seat.spectator)
        XCTAssertEqual(drafts, ["你们分头走。"])
        XCTAssertEqual(said(table), ["你们分头走。", "SECRET_LEDGER 就在柜子里。"])
    }

    @MainActor
    func testSharedCluesKeepTheirCard() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let table = try openTalk(store, TalkTransport { _, _ in .init(text: "好。") }, kp: .local, [at("p1", "林默", .local), at("p2", "周岚", .local), at("p3", "顾长风", .local)])
        try await act(table, "give_clue", "{\"title\":\"药瓶\",\"text\":\"标签被撕掉了\",\"to\":[\"林默\"]}")
        try await act(table, "split_party", Self.splitUp)
        let clue = try XCTUnwrap(table.session.state.clues.first)
        let cardId = try XCTUnwrap(table.session.state.clueList.first).clueId
        try await table.share(seatId: "p1", eventId: clue.id)
        // 分头时只告诉身边的人
        XCTAssertEqual(table.session.state.clues.count, 1)
        let now = try XCTUnwrap(table.session.state.clues.first)
        XCTAssertEqual(table.session.state.clueList.first?.clueId, cardId)
        XCTAssertEqual(now.vis, .seats(["p1", "p2"]))
        await fails("找不到这条内容") { try await table.share(seatId: "p3", eventId: now.id) }
        try await act(table, "split_party", "{\"action\":\"join\"}")
        try await table.share(seatId: "p2", eventId: now.id)
        XCTAssertEqual(table.session.state.clues.count, 1)
        XCTAssertEqual(table.session.state.clues.first?.vis, .public)
    }

    @MainActor
    func testSplitRulesAreChecked() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let table = try openTalk(store, TalkTransport { _, _ in .init(text: "好。") }, kp: .local, [at("p1", "林默", .local), at("p2", "周岚", .local), at("p3", "顾长风")])
        await fails("没有分头行动") { try await act(table, "split_party", "{\"action\":\"join\"}") }
        await fails("顾长风") { try await act(table, "split_party", "{\"action\":\"split\",\"groups\":[{\"title\":\"甲\",\"members\":[\"林默\"]},{\"title\":\"乙\",\"members\":[\"周岚\"]}]}") }
        await fails("同时在两组") { try await act(table, "split_party", "{\"action\":\"split\",\"groups\":[{\"title\":\"甲\",\"members\":[\"林默\",\"周岚\"]},{\"title\":\"乙\",\"members\":[\"林默\",\"顾长风\"]}]}") }
        try await act(table, "split_party", Self.splitUp)

        // 战斗只有在场的人参加，打完才能会合或切换
        try await act(table, "combat", "{\"action\":\"start\",\"npcs\":[{\"name\":\"护工\",\"dex\":1,\"hp\":9}]}")
        XCTAssertEqual(table.session.state.combat?.order.compactMap(\.seatId).sorted(), ["p1", "p2"])
        await fails("结束") { try await act(table, "split_party", "{\"action\":\"join\"}") }
        await fails("结束") { try await act(table, "split_party", "{\"action\":\"focus\",\"to\":\"后门组\"}") }
        XCTAssertFalse(try wire(table, "p3").contains("护工"))
        try await act(table, "combat", "{\"action\":\"end\"}")
        try await act(table, "split_party", "{\"action\":\"focus\",\"to\":\"后门组\"}")
        XCTAssertEqual(table.session.state.focusGroup?.title, "后门组")
    }
    // MARK: - 0.17：共同回忆、立场、谈心和跨局延续

    @MainActor
    private func serve(_ store: Store, _ transport: TalkTransport) throws -> Services {
        let secrets = MemorySecretStore()
        let services = Services(store: store, secrets: secrets, llm: LlmClient(transport: transport, secrets: secrets, retries: 0))
        services.setPrefs(Prefs(manualRoll: false))
        try store.save(LlmProfile(id: "x", name: "模拟模型", baseUrl: "https://mock.local/v1", model: "m"))
        return services
    }

    /// 关联战役 c 新开一局。同一张角色卡要能带到下一局，所以座位由调用处给出。
    @MainActor
    private func start(_ services: Services, _ id: String, campaign: String? = "c", system: RuleSystem = .coc7, _ seats: [Seat]) throws -> HostTable {
        try services.store.save(Game(id: id, title: id, seats: [Seat(id: Seat.kp, name: "KP", control: .ai)] + seats, system: system, campaignId: campaign))
        return try HostTable.open(services: services, gameId: id)
    }

    /// 一次请求里主持人或队友看到的全部文字
    private func body(_ r: JsonValue?) -> String {
        guard let r else { return "" }
        return "\(TalkTransport.system(r))\n\(TalkTransport.last(r))"
    }

    /// 这名队友开口前会读到什么
    @MainActor
    private func mateReads(_ table: HostTable, _ seatId: String) -> String {
        let r = Prompts.player(seats: table.game.seats, log: table.session.log, seatId: seatId, limits: Limits(context: 32000, output: 1000))
        return "\(r.system)\n\(r.messages)"
    }

    private var zhouWithPersona: Seat {
        var seat = at("p2", "周岚")
        seat.character?.persona = Persona(cares: "SECRET_妹妹", line: "不伤害病人", want: "找回父亲的怀表")
        return seat
    }

    @MainActor
    func testOnlyWitnessesRememberAcrossGames() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, n in
            if n > 1 { return .init(text: "好。") }
            return .init(text: "沈医生压低声音。", tools: [(name: "remember", args: "{\"kind\":\"promise\",\"text\":\"PROMISE_替沈医生保密\",\"present\":[\"林默\",\"周岚\"]}")])
        }
        let services = try serve(store, transport)
        try store.save(Campaign(id: "c", title: "诊所"))
        let seats = [at("p1", "林默", .local), at("p2", "周岚"), at("p3", "顾长风")]

        let one = try start(services, "one", seats)
        try await one.advance()
        XCTAssertEqual(one.session.state.memories.count, 1)
        let made = try XCTUnwrap(one.session.state.memories.first).value
        XCTAssertEqual(made.kind, .promise)
        XCTAssertEqual(made.names, ["林默", "周岚"])
        XCTAssertEqual(made.eventId, one.session.state.events.first?.id)
        XCTAssertTrue(mateReads(one, "p2").contains("PROMISE_"))
        let exported = Transcript.toMarkdown(title: "t", system: .coc7, seats: one.session.state.seats, log: one.session.log, includePrivate: true)
        for text in [mateReads(one, "p3"), try wire(one, "p3"), try wire(one, Seat.spectator), exported] { XCTAssertFalse(text.contains("PROMISE_"), text) }
        // 存盘后读回来不变
        XCTAssertEqual(store.log("one"), one.session.log)
        try store.save(Ledger.save(try XCTUnwrap(store.campaign("c")), one.session.state))

        // 下一局：主持人开场就知道，在场的人记得，别人仍不知道
        let two = try start(services, "two", seats)
        try await two.advance()
        XCTAssertTrue(body(transport.requests.last).contains("PROMISE_"))
        XCTAssertEqual(two.session.log.first?.vis, .public)
        XCTAssertTrue(mateReads(two, "p2").contains("PROMISE_"))
        XCTAssertFalse(mateReads(two, "p3").contains("PROMISE_"))

        // 兑现之后写明已了结；玩家删掉记错的，撤回剧情、重开、存回战役都不会再冒出来
        let id = try XCTUnwrap(two.session.state.memories.first).value.id
        try await act(two, "remember", "{\"action\":\"close\",\"id\":\"\(id.prefix(8))\"}")
        XCTAssertTrue(mateReads(two, "p2").contains("已了结"))
        await refused("没在场的人不能删") { try await two.memory(seatId: "p3", MemoryMsg(action: "remove", id: id)) }
        try await two.memory(seatId: "p1", MemoryMsg(action: "remove", id: id))
        try await two.session.retractFrom(seq: 1)
        try await two.session.recall()
        XCTAssertTrue(two.session.state.memories.isEmpty)
        XCTAssertTrue(Memories.merge(store.campaign("c")?.memories, two.session.state).isEmpty)
        let again = try HostTable.open(services: services, gameId: "two")
        XCTAssertTrue(again.session.state.memories.isEmpty)
    }

    @MainActor
    func testRetractedRecallComesBack() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let services = try serve(store, TalkTransport { _, _ in .init(text: "好。") })
        let lin = at("p1", "林默", .local)
        let linId = try XCTUnwrap(lin.character).id
        try store.save(Campaign(id: "c", memories: [Memory(id: "m1", kind: .joke, text: "推车会自己走", who: [linId], names: ["林默"])]))
        let table = try start(services, "g", [lin, at("p2", "周岚")])
        // 还没有第一条记录时先不写
        XCTAssertTrue(table.session.log.isEmpty)
        try await table.advance()
        XCTAssertEqual(table.session.state.memories.count, 1)
        try await table.session.retractFrom(seq: 1)
        XCTAssertTrue(table.session.state.memories.isEmpty)
        try await table.advance()
        XCTAssertEqual(table.session.state.memories.count, 1)
    }

    @MainActor
    func testOneQuestAtATimeAndModelsCannotRewrite() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let table = try openTalk(store, TalkTransport { _, _ in .init(text: "好。") }, [at("p1", "林默", .local), at("p2", "周岚"), at("p3", "顾长风")])
        try await act(table, "remember", "{\"kind\":\"quest\",\"text\":\"找回怀表\",\"present\":[\"周岚\"]}")
        await fails("还有一件心事") { try await act(table, "remember", "{\"kind\":\"quest\",\"text\":\"寄出那封信\",\"present\":[\"顾长风\"]}") }
        // 没在场的人不能替别人记
        await fails("自己在场") { try await table.memory(seatId: "p1", MemoryMsg(action: "add", kind: .joke, text: "x", present: ["p2"])) }
        try await table.memory(seatId: "p1", MemoryMsg(action: "add", kind: .joke, text: "推车会自己走", present: ["p1", "p2"]))
        let joke = try XCTUnwrap(table.session.state.memories.last).value
        XCTAssertEqual(joke.kind, .joke)
        XCTAssertTrue(mateReads(table, "p2").contains("推车"))
        // 改成只有自己在场后，周岚那边随之消失
        try await table.memory(seatId: "p1", MemoryMsg(action: "edit", id: joke.id, text: "推车自己滚下坡", present: ["p1"]))
        XCTAssertFalse(mateReads(table, "p2").contains("推车"))
        let mine = GameLog.replay(base: table.game.seats, log: Privacy.logForDevice(table.session.log, viewer: "p1")).memories
        XCTAssertEqual(mine.map(\.value.text), ["推车自己滚下坡"])
        // 模型只能记下和了结
        let tools = Actions.toolsFor(.coc7).filter { $0.name == "remember" }
        XCTAssertEqual(tools.count, 1)
        XCTAssertFalse(try JsonCodec.encodeString(tools).contains("remove"))
    }

    @MainActor
    func testTalkStaysInCharacterAndDoesNotMoveThePlot() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, _ in .init(text: "“怀表是父亲留下的。”") }
        let zhou = zhouWithPersona
        let table = try openTalk(store, transport, [at("p1", "林默", .local), zhou, Seat(id: "p3", name: "空位", control: .remote)])
        try await table.talk(seatId: "p1", mateId: "p2", text: "你一直在摸口袋，丢了什么？")
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(transport.kpCalls, 0)
        let asked = body(transport.requests.first)
        for part in ["林默来找周岚聊天", "找回父亲的怀表", "最后怎么做由真人玩家决定"] { XCTAssertTrue(asked.contains(part), part) }
        XCTAssertEqual(table.session.log.map(\.by), ["p1", "p2"])
        await fails("只能找") { try await table.talk(seatId: "p1", mateId: "p3", text: "在吗") }
        try await act(table, "combat", "{\"action\":\"start\",\"npcs\":[{\"name\":\"护工\",\"dex\":1,\"hp\":9}]}")
        await fails("战斗中") { try await table.talk(seatId: "p1", mateId: "p2", text: "在吗") }

        // 立场只有本人和 KP 知道
        XCTAssertFalse(try JsonCodec.encodeString(table.game.seats.map { $0.publicFor("p1") }).contains("SECRET_妹妹"))
        let kp = Prompts.kp(table.session.state, lib: table.library, house: "", limits: Limits(context: 32000, output: 1000))
        XCTAssertTrue("\(kp.system)\n\(kp.messages)".contains("SECRET_妹妹"))
        // 存盘后还在，太长的不收
        XCTAssertEqual(store.game("g")?.seats.first { $0.id == "p2" }?.character?.persona, zhou.character?.persona)
        var long = try XCTUnwrap(zhou.character)
        long.persona = Persona(want: String(repeating: "长", count: Persona.max + 1))
        XCTAssertThrowsError(try long.validated())
    }

    @MainActor
    func testLateSeatsRecallTheirOwnPast() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let services = try serve(store, TalkTransport { _, _ in .init(text: "好。") })
        let lin = at("p1", "林默", .local)
        let linId = try XCTUnwrap(lin.character).id
        let gu = Character.create(name: "顾长风")
        try store.save(Campaign(id: "c", memories: [Memory(id: "m1", kind: .favor, text: "FAVOR_顾长风救过林默", who: [linId, gu.id], names: ["林默", "顾长风"])]))
        let table = try start(services, "g", [lin, at("p2", "周岚"), Seat(id: "p3", name: "空位", control: .remote)])
        defer { table.closeRoom() }
        try await table.advance()
        XCTAssertFalse(try wire(table, "p3").contains("FAVOR_"))
        let guest = try await seatGuest(table, seat: "p3", character: gu)
        defer { guest.close() }
        let recalled = await waitUntil {
            guest.log.contains { e in
                if case .memory(let b) = e.kind { return b.memory.text.hasPrefix("FAVOR_") }
                return false
            }
        }
        XCTAssertTrue(recalled, "入座后没有想起往事")
        XCTAssertFalse(try wire(table, "p2").contains("FAVOR_"))
    }

    // MARK: - 0.18：后果、口碑、没人管的事、结局回访，以及分支互不影响

    @MainActor
    func testChoicesChangeLaterTreatmentButStaySecret() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, _ in .init(text: "好。") }
        let services = try serve(store, transport)
        try store.save(Campaign(id: "c", title: "诊所"))
        let seats = [at("p1", "林默", .local), at("p2", "周岚")]

        let one = try start(services, "one", seats)
        try await act(one, "set_scene", "{\"title\":\"街口\"}")
        try await act(one, "consequence", "{\"cause\":\"烧掉账本\",\"effect\":\"SECRET_沈医生拒绝看诊\",\"knows\":\"沈医生\",\"when\":\"scene\",\"at\":\"诊所\"}")
        try await act(one, "consequence", "{\"cause\":\"放走护工\",\"effect\":\"SECRET_护工回来报信\",\"when\":\"next_game\"}")
        // 不知道的人不会改变态度
        await fails("怎么知道") { try await act(one, "standing", "{\"who\":\"镇长\",\"change\":-1,\"reason\":\"账本烧了\",\"heard\":\"\"}") }
        try await act(one, "standing", "{\"who\":\"沈医生\",\"place\":\"诊所\",\"change\":-2,\"reason\":\"SECRET_账本烧了\",\"heard\":\"闻到烟味\"}")
        try await act(one, "standing", "{\"who\":\"沈医生\",\"place\":\"诊所\",\"change\":-2,\"reason\":\"又来打听\",\"heard\":\"当面\"}")
        XCTAssertEqual(one.session.state.standings.map(\.value.level), [-3])
        let moved = try await act(one, "set_scene", "{\"title\":\"诊所大厅\"}")
        XCTAssertTrue(moved.contains("可以兑现"), moved)
        try await one.advance()
        let told = body(transport.requests.last)
        XCTAssertTrue(told.contains("【可以兑现】烧掉账本"))
        XCTAssertTrue(told.contains("沈医生（诊所）：势不两立"))
        for viewer in ["p1", "p2", Seat.spectator] { XCTAssertFalse(try wire(one, viewer).contains("SECRET"), viewer) }
        XCTAssertFalse(Transcript.toMarkdown(title: "t", system: .coc7, seats: one.session.state.seats, log: one.session.log).contains("SECRET"))
        XCTAssertEqual(store.log("one"), one.session.log)
        let burnt = try XCTUnwrap(one.session.state.consequences.first).value.id
        try await act(one, "consequence", "{\"action\":\"done\",\"id\":\"\(burnt.prefix(8))\"}")
        try store.save(Ledger.save(try XCTUnwrap(store.campaign("c")), one.session.state))

        let two = try start(services, "two", seats)
        try await two.advance()
        let opening = body(transport.requests.last)
        XCTAssertTrue(opening.contains("【可以兑现】放走护工"))
        XCTAssertFalse(opening.contains("烧掉账本 →"))
        XCTAssertEqual(two.session.state.standings.map(\.value.level), [-3])
        XCTAssertFalse(try wire(two, "p1").contains("SECRET"))
    }

    @MainActor
    func testBranchesDoNotAffectEachOther() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let services = try serve(store, TalkTransport { _, _ in .init(text: "好。") })
        try store.save(Campaign(id: "c", title: "诊所"))
        func keep(_ table: HostTable) throws { try store.save(Ledger.save(try XCTUnwrap(store.campaign("c")), table.session.state)) }

        let a = try start(services, "a", [at("p1", "林默", .local), at("p2", "周岚")])
        try await a.say(seatId: "p1", channel: .action, text: "我拿着账本", secret: false)
        try await a.memory(seatId: "p1", MemoryMsg(action: "add", kind: .promise, text: "分开前的承诺", present: ["p1", "p2"]))
        let copy = try a.branch(upToSeq: a.session.state.lastSeq, title: "另一条路")
        try await act(a, "consequence", "{\"cause\":\"交出账本\",\"effect\":\"沈医生欠你们一次\"}")
        try await a.memory(seatId: "p1", MemoryMsg(action: "add", kind: .joke, text: "只在甲分支的笑话", present: ["p1"]))
        try keep(a)

        let b = try HostTable.open(services: services, gameId: copy.id)
        try await b.advance()
        XCTAssertNotNil(a.session.state.story)
        XCTAssertEqual(a.session.state.story, b.session.state.story)
        XCTAssertTrue(b.session.state.consequences.isEmpty)
        XCTAssertEqual(b.session.state.memories.map(\.value.text), ["分开前的承诺"])
        // “看原文”指向新存档里的那一条
        let source = try XCTUnwrap(b.session.state.memories.first?.value.eventId)
        XCTAssertTrue(b.session.state.events.contains { $0.id == source })
        XCTAssertFalse(a.session.state.events.contains { $0.id == source })
        try await act(b, "consequence", "{\"cause\":\"烧掉账本\",\"effect\":\"再也没人看诊\"}")
        try keep(b)

        // 以最后保存的那条分支为准，不会混在一起
        let camp = try XCTUnwrap(store.campaign("c"))
        XCTAssertEqual(camp.consequences?.map(\.cause), ["烧掉账本"])
        XCTAssertEqual(camp.memories?.map(\.text), ["分开前的承诺"])
        XCTAssertEqual(a.session.state.consequences.map(\.value.cause), ["交出账本"])
    }

    @MainActor
    func testIgnoredTroubleGrowsWithEveryScene() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let table = try openTalk(store, TalkTransport { _, _ in .init(text: "好。") }, [at("p1", "林默", .local)])
        try await act(table, "clock", "{\"action\":\"start\",\"title\":\"SECRET_病人转移\",\"size\":3,\"each_scene\":2,\"hidden\":true}")
        // 开场不算换场景
        try await act(table, "set_scene", "{\"title\":\"旅店\"}")
        XCTAssertEqual(table.session.state.clocks.first?.value.filled, 0)
        try await act(table, "set_scene", "{\"title\":\"码头\"}")
        let last = try await act(table, "set_scene", "{\"title\":\"酒馆\"}")
        XCTAssertTrue(last.contains("已满"), last)
        XCTAssertEqual(table.session.state.clocks.first?.value.filled, 3)
        XCTAssertFalse(try wire(table, "p1").contains("SECRET"))
    }

    @MainActor
    func testEndingUsesOnlyWhatPlayersLived() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, _ in .init(text: "你们烧掉了账本，诊所从此闭门。") }
        let table = try openTalk(store, transport, [at("p1", "林默", .local), at("p2", "周岚")])
        try await table.session.narrate("账本在炉子里卷曲。")
        try await act(table, "whisper", "{\"to\":[\"周岚\"],\"text\":\"SECRET_只有周岚知道\"}")
        try await act(table, "consequence", "{\"cause\":\"偷听\",\"effect\":\"SECRET_还没发生\"}")
        try await act(table, "remember", "{\"kind\":\"goal\",\"text\":\"查清送药推车\",\"due\":\"周五天亮前\"}")
        try await act(table, "consequence", "{\"cause\":\"偷听\",\"effect\":\"SECRET_只有一组见过\"}")
        let shown = try XCTUnwrap(table.session.state.consequences.last).value.id
        try await act(table, "consequence", "{\"action\":\"done\",\"id\":\"\(shown)\"}")
        let text = try await table.writeEnding()
        XCTAssertEqual(text, "你们烧掉了账本，诊所从此闭门。")
        let asked = body(transport.requests.last)
        XCTAssertTrue(asked.contains("账本在炉子里卷曲"))
        XCTAssertFalse(asked.contains("SECRET"))
        XCTAssertTrue(Campaign(id: "c", title: "诊所", endings: [CampaignEnding(game: "g", title: "雨夜诊所", text: text)]).toContext().contains("之前几局的结局"))
        let goal = try XCTUnwrap(table.session.state.memories.first).value
        XCTAssertTrue(Memories.line(goal).contains("（期限：周五天亮前）"))
    }

    /// 照做后等掷骰时喊“等等”：骰子照旧算数，结果留到接着讲时告诉主持人。
    @MainActor
    func testHoldWhileRollingKeepsTheResultForLater() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, _ in .init(text: "好。") }
        let table = try openTalk(store, transport, manual: true, [at("p1", "林默", .local)])
        try await act(table, "offer_ruling", Self.offer)
        let id = try XCTUnwrap(table.view.state.rulings.first).id
        let turn = Task { @MainActor in try await table.answerRuling(seatId: "p1", rulingId: id, choice: .`do`, helper: nil) }
        let asked = await waitUntil { !table.gates.isEmpty }
        XCTAssertTrue(asked, "没有等待掷骰")
        try await table.hold(seatId: "p1", on: true)
        let finished = await waitUntil {
            if let g = table.gates.first { table.answer(gateId: g.id, ok: g.kind == .roll) }
            return !table.busy
        }
        XCTAssertTrue(finished, "没有停下")
        try await turn.value
        let rolled = checks(table.session.log).count
        XCTAssertGreaterThan(rolled, 0)
        XCTAssertTrue(transport.requests.isEmpty)

        try await table.hold(seatId: "p1", on: false)
        XCTAssertEqual(checks(table.session.log).count, rolled)
        XCTAssertEqual(transport.kpCalls, 1)
        XCTAssertTrue(TalkTransport.last(transport.requests.last).contains("结果如下，请直接叙述"))
        // 说过一次就不再重复
        try await table.advance()
        XCTAssertFalse(TalkTransport.last(transport.requests.last).contains("结果如下，请直接叙述"))
    }
    /// 导入时换了编号的角色，回忆里新旧编号都要留着。
    func testImportedCampaignStillKnowsRenumberedCards() throws {
        let (store, dir) = try makeStore()
        let (other, otherDir) = try makeStore()
        defer {
            store.close(); other.close()
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: otherDir)
        }
        let lin = Character.create(name: "林默")
        try store.save(lin)
        try store.save(Campaign(id: "c", title: "诊所", memories: [Memory(id: "m", kind: .joke, text: "推车会自己走", who: [lin.id], names: ["林默"])]))
        var changed = lin
        changed.occupation = "另一个版本"
        try other.save(changed)
        _ = try Backup.import(other, file: try Backup.export(store))
        let copy = try XCTUnwrap(other.characters().first { $0.id != lin.id })
        XCTAssertEqual(other.campaign("c")?.memories?.first?.who, [lin.id, copy.id])
    }

    // MARK: - 0.19：物件、光与声、配合，以及不打也能过

    private static let clinic = "{\"title\":\"诊所\",\"width\":9,\"height\":3,\"tokens\":[{\"name\":\"林默\",\"at\":\"A2\"},{\"name\":\"周岚\",\"at\":\"A1\"},{\"name\":\"护工\",\"at\":\"H2\"},{\"name\":\"SECRET_GUARD\",\"at\":\"I3\",\"hidden\":true}]}"

    @MainActor
    private func openScene(_ store: Store) throws -> HostTable {
        try openTalk(store, TalkTransport { _, _ in .init(text: "好。") }, kp: .local, [at("p1", "林默", .local), at("p2", "周岚", .local)])
    }

    /// 玩家眼里的地图
    @MainActor
    private func board(_ table: HostTable) throws -> MapState {
        try XCTUnwrap(GameLog.replay(base: table.game.seats, log: Privacy.logForDevice(table.session.log, viewer: "p1")).board)
    }

    @MainActor
    func testCartBlocksTheDoorAndDarknessHidesTheEscape() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let table = try openScene(store)
        func seesNurse() throws -> Bool { try board(table).tokens.contains { $0.name == "护工" } }
        try await act(table, "draw_map", Self.clinic)
        XCTAssertTrue(try seesNurse())
        // 拉闸：远处看不清了
        try await act(table, "prop", "{\"name\":\"配电箱\",\"at\":\"B1\",\"state\":\"拉下\"}")
        try await act(table, "set_light", "{\"dark\":true}")
        XCTAssertFalse(try seesNurse())
        XCTAssertTrue(try board(table).map.dark)
        // 点起提灯又看得见；放下就看不见
        try await act(table, "prop", "{\"name\":\"林默\",\"light\":9}")
        XCTAssertTrue(try seesNurse())
        try await act(table, "prop", "{\"name\":\"林默\",\"light\":0}")
        XCTAssertFalse(try seesNurse())
        // 三辆推车把走廊堵死：挡路，也挡视线
        for spot in ["E1", "E2", "E3"] {
            try await act(table, "prop", "{\"name\":\"推车\(spot)\",\"at\":\"\(spot)\",\"blocks\":\"sight\",\"state\":\"横过来\"}")
        }
        XCTAssertTrue(MapRules.describe(try XCTUnwrap(table.session.state.board), kp: true).contains("视线被挡"))
        XCTAssertFalse(try wire(table, "p1").contains("SECRET_GUARD"))
        // 存盘后读回来不变
        XCTAssertEqual(store.log("g"), table.session.log)
        // 玩家不知道有推车，也一样走不过去
        await fails("有东西挡着") { try await table.stepToken(seatId: "p1", to: "G2") }
        try await act(table, "combat", "{\"action\":\"start\",\"npcs\":[{\"name\":\"护工\",\"dex\":1,\"hp\":9}]}")
        await fails("走不到") { try await act(table, "move_token", "{\"token\":\"护工\",\"to\":\"B2\"}") }
        // 挪开一辆就能过；不挡路的东西可以直接走过去
        try await act(table, "prop", "{\"name\":\"推车E2\",\"at\":\"E2\",\"blocks\":\"none\",\"state\":\"翻倒\"}")
        try await act(table, "move_token", "{\"token\":\"护工\",\"to\":\"D2\",\"force\":false,\"speed\":99}")
        XCTAssertEqual(table.session.state.board?.tokens.first { $0.name == "护工" }?.at.description, "D2")
        try await act(table, "prop", "{\"name\":\"推车E1\",\"remove\":true}")
        XCTAssertEqual(table.session.state.board?.tokens.contains { $0.name == "推车E1" }, false)
        let over = try await act(table, "combat", "{\"action\":\"end\",\"outcome\":\"fled\"}")
        XCTAssertEqual(over, "战斗结束：成功撤离")
        XCTAssertNil(table.session.state.combat)
    }

    @MainActor
    func testNoiseReachesOnlyThoseNearbyAndRaisesTheAlarm() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let table = try openScene(store)
        try await act(table, "draw_map", Self.clinic)
        try await act(table, "clock", "{\"action\":\"start\",\"title\":\"警戒\",\"size\":4,\"hidden\":true}")
        await fails("超出了地图") {
            try await act(table, "noise", #"{"what":"推车撞上铁门","at":"Z99","alarm":"警戒","by":2}"#)
        }
        XCTAssertEqual(table.session.state.clocks.first?.value.filled, 0)
        let low = try await act(table, "noise", "{\"what\":\"低语\",\"at\":\"A2\",\"loud\":\"quiet\"}")
        XCTAssertTrue(low.contains("附近没有人"), low)
        let heard = try await act(table, "noise", "{\"what\":\"推车撞上铁门\",\"at\":\"C2\",\"alarm\":\"警戒\",\"by\":2}")
        XCTAssertTrue(heard.contains("护工") && heard.contains("SECRET_GUARD（隐藏）"), heard)
        XCTAssertEqual(table.session.state.clocks.first?.value.filled, 2)
        XCTAssertFalse(try wire(table, "p1").contains("SECRET_GUARD"))

        // 没有地图也能用
        try await act(table, "switch_map", "{}")
        let far = try await act(table, "noise", "{\"what\":\"枪声\",\"loud\":\"loud\"}")
        XCTAssertTrue(far.contains("请按距离和遮挡判断"), far)
        try await act(table, "set_scene", "{\"title\":\"药房\"}")
        try await act(table, "prop", "{\"name\":\"药柜\",\"state\":\"锁被撬开\"}")
        try await act(table, "prop", "{\"name\":\"夹层\",\"state\":\"SECRET_账本在里面\",\"hidden\":true}")
        let kp = Prompts.kp(table.session.state, lib: table.library, house: "", limits: Limits(context: 32000, output: 1000))
        XCTAssertTrue("\(kp.messages)".contains("药柜（锁被撬开）"))
        XCTAssertFalse(try wire(table, "p1").contains("SECRET_账本"))
        // 玩家找到之后，样子没变也要能公开
        try await act(table, "prop", "{\"name\":\"夹层\",\"hidden\":false}")
        XCTAssertTrue(try wire(table, "p1").contains("SECRET_账本"))
        // 重新藏起来时，玩家那边随之消失，新样子不说出去
        func known() -> [String] {
            GameLog.replay(base: [], log: Privacy.logForDevice(table.session.log, viewer: "p1")).props.map(\.value.name)
        }
        XCTAssertTrue(known().contains("夹层"))
        try await act(table, "prop", "{\"name\":\"夹层\",\"state\":\"SECRET_换了锁\",\"hidden\":true}")
        XCTAssertFalse(known().contains("夹层"))
        XCTAssertFalse(try wire(table, "p1").contains("SECRET_换了锁"))
        try await act(table, "switch_map", "{\"title\":\"诊所\"}")
        try await act(table, "prop", "{\"name\":\"药瓶\",\"at\":\"B2\",\"state\":\"满的\"}")
        try await act(table, "prop", "{\"name\":\"药瓶\",\"state\":\"SECRET_被掉包\",\"hidden\":true}")
        XCTAssertFalse(try wire(table, "p1").contains("SECRET_被掉包"))
        await refused("没有这件东西") { try await act(table, "prop", "{\"name\":\"不存在\",\"at\":\"B2\",\"remove\":true}") }
    }

    @MainActor
    func testHelpFollowsEachRuleSystemAndIsSpentOnce() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let table = try openScene(store)
        try await act(table, "assist", "{\"helper\":\"周岚\",\"target\":\"林默\",\"how\":\"托着梯子\"}")
        await fails("已经有人帮忙") { try await act(table, "assist", "{\"helper\":\"周岚\",\"target\":\"林默\",\"how\":\"再托一次\"}") }
        try await act(table, "assist", "{\"helper\":\"周岚\",\"target\":\"林默\",\"kind\":\"cover\",\"how\":\"推车挡着\"}")
        try await table.check(seatId: "p1", skill: "攀爬", extra: nil)
        try await table.check(seatId: "p1", skill: "攀爬", extra: nil)
        XCTAssertEqual(checks(table.session.log).map(\.result.roll.bonus), [1, 0])
        XCTAssertEqual(table.session.state.boosts.map(\.value.kind), [.cover])
        try await act(table, "set_scene", "{\"title\":\"屋顶\"}")
        XCTAssertTrue(table.session.state.boosts.isEmpty)
        await fails("自己帮自己") { try await act(table, "assist", "{\"helper\":\"林默\",\"target\":\"林默\",\"how\":\"自己来\"}") }
    }
    @MainActor
    func testRedoingTheOpeningKeepsTheSameStory() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let services = try serve(store, TalkTransport { _, _ in .init(text: "好。") })
        try store.save(Campaign(id: "c", title: "诊所"))
        let table = try start(services, "g", [at("p1", "林默", .local), at("p2", "周岚")])
        try await table.advance()
        try await act(table, "consequence", "{\"cause\":\"交出账本\",\"effect\":\"沈医生欠你们一次\"}")
        let story = try XCTUnwrap(table.session.state.story)
        try store.save(Ledger.save(try XCTUnwrap(store.campaign("c")), table.session.state))
        try await table.session.retractFrom(seq: 1)
        try await table.advance()
        XCTAssertEqual(table.session.state.story, story)
        XCTAssertTrue(table.session.state.consequences.isEmpty)
    }

    // MARK: - 0.20：时间、赶路、休整、据点，以及跨局延续

    @MainActor
    private func drawRegion(_ table: HostTable, risk: Int = 0) async throws {
        for name in ["旅店", "码头", "诊所"] { try await act(table, "region", "{\"action\":\"place\",\"name\":\"\(name)\"}") }
        try await act(table, "region", "{\"action\":\"place\",\"name\":\"SECRET_地下室\",\"hidden\":true}")
        try await act(table, "region", "{\"action\":\"route\",\"name\":\"旅店\",\"to\":\"码头\",\"hours\":10}")
        try await act(table, "region", "{\"action\":\"route\",\"name\":\"码头\",\"to\":\"诊所\",\"hours\":20,\"risk\":\(risk)}")
        try await act(table, "region", "{\"action\":\"route\",\"name\":\"诊所\",\"to\":\"SECRET_地下室\",\"hours\":1}")
    }

    @MainActor
    private func whereabouts(_ table: HostTable) -> String? {
        let s = table.session.state
        return s.places.first { $0.value.id == s.hereId }?.value.name
    }

    @MainActor
    private func journeyTable(_ store: Store) throws -> HostTable {
        try openTalk(store, TalkTransport { _, _ in .init(text: "好。") }, kp: .local, [at("p1", "林默", .local), at("p2", "周岚", .local)])
    }

    @MainActor
    func testDetoursCostTimeAndTheWorldMovesOn() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let table = try journeyTable(store)
        func player() -> GameState { GameLog.replay(base: [], log: Privacy.logForDevice(table.session.log, viewer: "p1")) }
        try await act(table, "clock", "{\"action\":\"start\",\"title\":\"转移病人\",\"size\":3,\"each_day\":1}")
        try await act(table, "consequence", "{\"cause\":\"绕路救人\",\"effect\":\"沈医生先走了\",\"when\":\"day\",\"after_days\":1}")
        try await act(table, "remember", "{\"kind\":\"goal\",\"text\":\"赶在天亮前到诊所\",\"due_days\":1}")
        XCTAssertEqual(table.session.state.memories.first?.value.due, "第 2 天")
        try await drawRegion(table)
        XCTAssertEqual(whereabouts(table), "旅店")
        let text = try await act(table, "travel", "{\"to\":\"诊所\"}")
        XCTAssertEqual(table.session.state.hours, 30)
        for part in ["到了诊所", "可以兑现的后果", "已经过了期限"] { XCTAssertTrue(text.contains(part), text) }
        XCTAssertEqual(table.session.state.clocks.first?.value.filled, 1)
        let kp = Prompts.kp(table.session.state, lib: table.library, house: "", limits: Limits(context: 32000, output: 1000))
        XCTAssertTrue("\(kp.messages)".contains("时间：第 2 天上午"))
        // 玩家不知道的地点和通往那里的路都不露出来
        XCTAssertFalse(try wire(table, "p1").contains("SECRET"))
        XCTAssertEqual(player().routes.map(\.value.hours).sorted(), [10, 20])
        await fails("已经在诊所") { try await act(table, "travel", "{\"to\":\"诊所\"}") }
        // 存盘后读回来不变
        XCTAssertEqual(store.log("g"), table.session.log)

        // 改成玩家不知道时，地点和路在玩家那边随之消失
        try await act(table, "region", "{\"action\":\"place\",\"name\":\"码头\",\"note\":\"SECRET_暗道\",\"hidden\":true}")
        XCTAssertEqual(player().places.map(\.value.name), ["旅店", "诊所"])
        XCTAssertTrue(player().routes.isEmpty)
        XCTAssertFalse(try wire(table, "p1").contains("SECRET"))
        XCTAssertEqual(table.session.state.routes.count, 3)
    }

    @MainActor
    func testHidingAndFindingPlaces() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let table = try journeyTable(store)
        try await drawRegion(table)
        func known() -> GameState {
            GameLog.replay(base: [], log: Privacy.logForDevice(table.session.log, viewer: "p1"))
        }
        try await act(table, "region", #"{"action":"place","name":"码头","hidden":true}"#)
        XCTAssertEqual(known().places.count, 2)
        XCTAssertTrue(known().routes.isEmpty)
        await fails("不能藏起来") { try await act(table, "region", #"{"action":"place","name":"旅店","hidden":true}"#) }
        try await act(table, "travel", #"{"to":"SECRET_地下室"}"#)
        XCTAssertTrue(known().places.contains { $0.value.name == "SECRET_地下室" && !$0.value.hidden })
        XCTAssertEqual(known().routes.count, 3)
        XCTAssertTrue(known().routes.allSatisfy { !$0.value.hidden })
        try await act(table, "region", #"{"action":"route","name":"码头","to":"诊所","hidden":true}"#)
        XCTAssertEqual(known().routes.count, 2)
        try await act(table, "region", #"{"action":"place","name":"密室","hidden":true}"#)
        try await act(table, "region", #"{"action":"here","name":"密室"}"#)
        XCTAssertEqual(known().places.first { $0.value.name == "密室" }?.value.id, known().hereId)
        XCTAssertEqual(known().routes.count, 2)

        try await act(table, "remember", #"{"kind":"goal","text":"救人","due_days":1}"#)
        let m = try XCTUnwrap(table.session.state.memories.first).value
        try await table.memory(seatId: "p1", MemoryMsg(action: "edit", id: m.id, due: m.due, dueDays: 5))
        let due = table.session.state.hours + 120
        XCTAssertEqual(table.session.state.memories.first?.value.due, "第 \(Journey.day(due)) 天")
        XCTAssertEqual(table.session.state.memories.first?.value.dueAt, due)
        try await table.memory(seatId: "p1", MemoryMsg(action: "edit", id: m.id, due: "天亮前", dueDays: 2))
        XCTAssertEqual(table.session.state.memories.first?.value.due, "天亮前")
        try await table.memory(seatId: "p1", MemoryMsg(action: "edit", id: m.id, due: ""))
        XCTAssertNil(table.session.state.memories.first?.value.dueAt)

        try await act(table, "base", #"{"action":"set","name":"阁楼","place":"旅店"}"#)
        try await act(table, "base", #"{"action":"set","name":"阁楼","note":"二楼"}"#)
        XCTAssertEqual(table.session.state.bases.first?.value.place, known().places.first { $0.value.name == "旅店" }?.value.id)
        try await act(table, "base", #"{"action":"set","name":"阁楼","place":""}"#)
        XCTAssertEqual(table.session.state.bases.first?.value.place, "")
    }

    @MainActor
    func testEncountersInterruptTheRoad() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let services = try serve(store, TalkTransport { _, _ in .init(text: "好。") })
        // 风险 3 时，1D6 掷出 1–3 就有遭遇：多走几趟，两种结果都会出现，时间始终对得上
        var met = 0, clear = 0, i = 0
        while i < 40 && (met == 0 || clear == 0) {
            let table = try start(services, "g\(i)", campaign: nil, [at("p1", "林默", .local)])
            try await drawRegion(table, risk: 3)
            let text = try await act(table, "travel", "{\"to\":\"诊所\"}")
            XCTAssertEqual(table.session.state.hours, 30)
            if text.contains("有遭遇") {
                met += 1
                XCTAssertEqual(whereabouts(table), "码头")
                XCTAssertTrue(Journey.encounters.contains { text.contains($0) }, text)
            } else {
                clear += 1
                XCTAssertEqual(whereabouts(table), "诊所")
            }
            i += 1
        }
        XCTAssertTrue(met > 0 && clear > 0)
    }

    @MainActor
    func testRestCannotBeTakenTwice() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let table = try journeyTable(store)
        try await act(table, "apply_damage", "{\"investigator\":\"林默\",\"damage\":\"4\"}")
        let hurt = try XCTUnwrap(table.session.state.status["p1"]).hp
        await fails("只有 0 天空闲") { try await act(table, "downtime", "{\"character\":\"林默\",\"days\":1}") }
        try await act(table, "pass_time", "{\"days\":3}")
        try await act(table, "downtime", "{\"character\":\"林默\",\"days\":2}")
        XCTAssertEqual(table.session.state.status["p1"]?.hp, hurt + 2)
        await fails("只有 1 天空闲") { try await act(table, "downtime", "{\"character\":\"林默\",\"days\":2}") }
        // 训练攒够天数后，结团时多一次成长检定，再练也不会重复
        try await act(table, "downtime", "{\"character\":\"周岚\",\"action\":\"work\",\"project\":\"练习摄影\",\"need\":3,\"days\":3,\"skill\":\"技艺:摄影\"}")
        XCTAssertEqual(table.session.state.status["p2"]?.ticked.contains("技艺:摄影"), true)
        try await act(table, "pass_time", "{\"days\":3}")
        await fails("已经完成") { try await act(table, "downtime", "{\"character\":\"周岚\",\"action\":\"work\",\"project\":\"练习摄影\",\"days\":3}") }
        // 中途加入的人不能拿走之前的空闲
        try await table.addSeat(control: .local, name: "丙", character: Character.create(name: "顾长风"))
        XCTAssertEqual(Journey.freeDays(table.session.state, "p3"), 0)
    }

    @MainActor
    func testEverythingCarriesOverAndSettlesOnce() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let services = try serve(store, TalkTransport { _, _ in .init(text: "好。") })
        try store.save(Campaign(id: "c", title: "诊所"))
        let empty = at("p1", "林默", .local)
        var lin = empty
        lin.character?.items = ["账本"]
        let zhou = at("p2", "周岚", .local)

        let one = try start(services, "one", [lin, zhou])
        try await drawRegion(one)
        try await act(one, "pass_time", "{\"days\":5}")
        try await act(one, "base", "{\"action\":\"set\",\"name\":\"阁楼\",\"place\":\"旅店\"}")
        try await act(one, "base", "{\"action\":\"guest\",\"who\":\"沈医生\"}")
        let attic = try XCTUnwrap(one.session.state.bases.first).value.id
        try await one.baseItem(seatId: "p1", BaseMsg(action: "store", base: attic, item: "账本"))
        XCTAssertEqual(one.session.state.status["p1"]?.items, [])
        try await act(one, "downtime", "{\"character\":\"周岚\",\"action\":\"work\",\"project\":\"打听消息\",\"need\":9,\"days\":4}")
        for _ in 0..<2 { try store.save(Ledger.save(try XCTUnwrap(store.campaign("c")), one.session.state)) }

        // 真人主持没有 AI 开场，也要在第一次操作前接上时间和地点。未说明当前位置时不能取物。
        try store.save(Game(id: "manual", title: "手动", seats: [Seat(id: Seat.kp, name: "KP", control: .local), empty, zhou], campaignId: "c"))
        let manual = try HostTable.open(services: services, gameId: "manual")
        XCTAssertEqual(manual.session.state.hours, 120)
        XCTAssertEqual(manual.session.state.places.count, 4)
        XCTAssertNil(manual.session.state.hereId)
        await fails("大家不在阁楼") {
            try await manual.baseItem(seatId: "p1", BaseMsg(action: "take", base: attic, item: "账本"))
        }

        let two = try start(services, "two", [empty, zhou])
        try await two.session.narrate("几天后。")
        try await two.session.recall()
        try await two.session.recall()
        let now = two.session.state
        XCTAssertEqual(now.hours, 120)
        XCTAssertEqual(["p1", "p2"].map { Journey.freeDays(now, $0) }, [0, 0])
        XCTAssertEqual(now.projects.map { [$0.done, $0.need] }, [[4, 9]])
        XCTAssertEqual(now.bases.count, 1)
        let home = try XCTUnwrap(now.bases.first).value
        XCTAssertEqual([home.name] + home.people + home.items.map(\.name), ["阁楼", "沈医生", "账本"])
        // 人不在那里就取不到
        try await act(two, "region", "{\"action\":\"here\",\"name\":\"诊所\"}")
        await fails("大家不在阁楼") { try await two.baseItem(seatId: "p1", BaseMsg(action: "take", base: home.id, item: "账本")) }
        try await act(two, "region", "{\"action\":\"here\",\"name\":\"旅店\"}")
        try await two.baseItem(seatId: "p1", BaseMsg(action: "take", base: home.id, item: "账本"))
        XCTAssertEqual(two.session.state.status["p1"]?.items, ["账本"])
        XCTAssertEqual(two.session.state.bases.first?.value.items.isEmpty, true)
    }

    @MainActor
    func testOtherSystemsRecoverByTheirOwnRules() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let services = try serve(store, TalkTransport { _, _ in .init(text: "好。") })
        var card = RpgChargen.blank(.cpred, name: "阿迅")
        card.hpMax = 40
        card.hp = 40
        card.rpg?.stats["体格"] = 6
        let table = try start(services, "g", campaign: nil, system: .cpred, [Seat(id: "p1", name: "玩家", control: .local, character: card)])
        try await act(table, "update_status", "{\"character\":\"阿迅\",\"hp\":-15}")
        try await act(table, "pass_time", "{\"days\":2}")
        try await act(table, "downtime", "{\"character\":\"阿迅\",\"days\":2}")
        XCTAssertEqual(table.session.state.status["p1"]?.hp, 37)
        try await act(table, "pass_time", "{\"days\":1}")
        await fails("只有 COC7") { try await act(table, "downtime", "{\"character\":\"阿迅\",\"action\":\"work\",\"project\":\"练枪\",\"need\":1,\"days\":1,\"skill\":\"手枪\"}") }
    }
    // MARK: - 0.21：单独请一位队友行动、分头行动的防线、设置

    @MainActor
    func testPlayersCanStillAskOneMateToAct() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { r, _ in .init(text: TalkTransport.isMate(r) ? "周岚推了推门。" : "好。") }
        let table = try openTalk(store, transport, pace: Pace(mates: .quiet), [at("p1", "林默", .local), at("p2", "周岚")])
        try await table.advance()
        try await table.mateTurn(seatId: "p2")
        // 只有这一位行动，主持人等玩家说话再继续
        XCTAssertEqual(said(table), ["好。", "周岚推了推门。"])
        XCTAssertEqual(transport.requests.count, 2)
    }

    /// 每种事件在分头行动时算在谁那里。Party.place 没有 default，漏掉新类型时编译不过；这里核对归类。
    func testEveryEventTypeDecidesWhoSeesItWhileSplit() throws {
        let scoped: [GameEventKind] = [
            .message(MessageBody(channel: .narration, speaker: "KP", text: "x")),
            .roll(RollBody(label: "x", result: try Dice.roll("1D6"))),
            .check(CheckBody(checkId: "c", seatId: "p1", name: "x", skillName: "x", result: Rules.check(skill: 50))),
            .status(StatusBody(seatId: "p1", set: StatusPatch(), note: "")),
            .clue(ClueBody(clueId: "c", title: "x", text: "x")),
            .handout(HandoutBody(handoutId: "h", title: "x", image: "")),
            .scene(Scene(title: "x", description: "", time: nil)),
            .combat(CombatBody()),
            .rulingAnswer(RulingAnswerBody(rulingId: "r", seatId: "p1", choice: .drop)),
            .standing(StandingBody(item: Standing(id: "s", name: "x", level: 0))),
            .prop(PropBody(prop: SceneProp(id: "p", name: "x", place: "", state: ""))),
            .boost(BoostBody(seatId: "p1", from: "p3", kind: .help, how: "x")),
            .downtime(DowntimeBody(seatId: "p1", until: 0)),
        ]
        // 有意保持公开，或另有办法处理：地图、公共物品、据点和赶路在分头时锁住；回忆自带在场者
        let open: [GameEventKind] = [
            .message(MessageBody(channel: .ooc, speaker: "x", text: "x")),
            .stash(StashBody(items: [])),
            .clock(ClockBody(clock: GameClock(id: "c", title: "钟", size: 4, filled: 0))),
            .safety(.pause),
            .split(SplitBody(groups: [], focus: "")),
            .memory(MemoryBody(memory: Memory(id: "m", kind: .joke, text: "x"))),
            .time(TimeBody(hours: 1)),
            .place(PlaceBody(item: RegionPlace(id: "a", name: "x"))),
            .route(RouteBody(item: RegionRoute(id: "r", from: "a", to: "b", hours: 1, risk: 0))),
            .travel(TravelBody(placeId: "a")),
            .base(BaseBody(item: HomeBase(id: "b", name: "x"))),
            .seat(SeatBody(seat: at("p1", "林默"))),
            .retract(fromSeq: 1),
        ]
        let groups = [PartyGroup(id: "g1", title: "诊所组", seats: ["p1"]), PartyGroup(id: "g2", title: "后门组", seats: ["p3"])]
        let split = GameEvent(.split(SplitBody(groups: groups, focus: "g1")), id: "e1", seq: 1)
        let state = GameLog.replay(base: [at("p1", "林默"), at("p3", "顾长风")], log: [split])
        for kind in scoped { XCTAssertEqual(Party.scoped(state, GameEvent(kind), by: Seat.kp).vis, .seats(["p1"]), "\(kind)") }
        for kind in open { XCTAssertEqual(Party.scoped(state, GameEvent(kind), by: Seat.kp).vis, .public, "\(kind)") }
    }

    func testOldPrefsStillLoad() throws {
        let old = try JsonCodec.decode(Prefs.self, from: "{\"manualRoll\":false}")
        XCTAssertEqual(old, Prefs(manualRoll: false))
        XCTAssertFalse(old.read || old.calm)
        XCTAssertEqual([old.readRate, old.readVolume, old.soundVolume], [0, 80, 40])
        let next = Prefs(read: true, readRate: -2, readVolume: 50, soundVolume: 10, readVoice: "x", calm: true)
        XCTAssertEqual(try JsonCodec.decode(Prefs.self, from: try JsonCodec.encodeString(next)), next)
    }

    // MARK: - 0.22：工具、上下文预算和公开范围

    private func toolCost(_ system: RuleSystem) throws -> Int {
        let all = Actions.toolsFor(system, rules: true, picture: true, tables: true)
        return Retrieval.estimateTokens(try JsonCodec.encodeString(all))
    }

    func testReserveCoversEveryTool() throws {
        let two = GameLog.replay(base: [at("p1", "林默"), at("p2", "周岚")], log: [])
        let one = GameLog.replay(base: [at("p1", "林默")], log: [])
        let absent: Set<String> = ["set_light", "noise", "travel", "downtime", "base"]
        for system in RuleSystem.allCases {
            XCTAssertEqual(Prompts.toolReserve(system), 10_000)
            XCTAssertLessThanOrEqual(try toolCost(system), Prompts.toolReserve(system), system.rawValue)
            let full = Actions.toolsFor(system).map(\.name)
            XCTAssertTrue(absent.isSubset(of: Set(full)), system.rawValue)
            XCTAssertEqual(Actions.toolsFor(system, now: two).map(\.name), full.filter { !absent.contains($0) })
            XCTAssertFalse(Actions.toolsFor(system, now: one).contains { $0.name == "split_party" })
        }
    }

    func testWholeRequestFitsTheWindow() throws {
        func long(_ text: String) -> String {
            (0..<6000).map { "第\($0)段。\(text)\n\n" }.joined()
        }
        let module = Book(id: "m", title: "长模组", text: long("诊所的走廊尽头有一间上锁的药房，护工每晚十点换班。"))
        let rules = Book(id: "r", role: .rules, title: "长规则", text: long("检定失败时由主持人决定后果。"))
        let lib = Library(module: module, books: [rules])
        let log = (1...3000).map { i -> GameEvent in
            let msg = MessageBody(channel: .narration, speaker: "KP", text: "雨声盖住了轮子的响动，远处的灯一盏一盏地灭了。")
            return GameEvent(.message(msg), by: i % 2 == 0 ? Seat.kp : "p1", id: "e\(i)", seq: i)
        }
        let s = GameLog.replay(base: [Seat(id: Seat.kp, name: "KP", control: .ai), at("p1", "林默", .local)], log: log)
        for (context, output) in [(32000, 4000), (64000, 8000), (200000, 16000)] {
            let r = Prompts.kp(s, lib: lib, house: "", limits: Limits(context: context, output: output))
            var used = try toolCost(.coc7) + Retrieval.estimateTokens(r.system)
            for message in r.messages {
                switch message {
                case .user(let text, _), .assistant(let text, _, _): used += Retrieval.estimateTokens(text) + 4
                case .tool: XCTFail("首轮还没有工具结果")
                }
            }
            XCTAssertLessThanOrEqual(used + output, context * 102 / 100, "约用 \(used) + 输出 \(output)，超过 \(context)")
        }
    }

    @MainActor
    func testOnlyOfferedToolsRunAndNextStepUsesNewState() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, n in
            if n == 1 {
                return .init(text: "", tools: [
                    ("house_rule", #"{"text":"不允许写入"}"#),
                    ("pass_time", #"{"days":1}"#),
                    ("base", #"{"name":"本步未提供"}"#),
                    ("region", #"{"name":"旅店"}"#),
                    ("region", #"{"name":"码头"}"#),
                    ("draw_map", Self.clinic),
                ])
            }
            if n == 2 { return .init(text: "", tools: [("base", #"{"name":"阁楼"}"#)]) }
            return .init(text: "你们在旅店过了一夜。")
        }
        let table = try openTalk(store, transport, [at("p1", "林默", .local), at("p2", "周岚")])
        try await table.session.kpTurn()
        let requests = transport.requests
        guard requests.count == 3 else { return XCTFail("请求次数为 \(requests.count)") }
        func names(_ r: JsonValue) -> [String] {
            (r["tools"]?.arrayValue ?? []).compactMap { $0["function"]?["name"]?.stringValue }
        }
        let all = Actions.toolsFor(.coc7).map(\.name)
        XCTAssertEqual(names(requests[0]), all.filter { !["set_light", "noise", "travel", "downtime", "base"].contains($0) })
        XCTAssertEqual(names(requests[1]), all)
        XCTAssertEqual(table.session.state.bases.map(\.value.name), ["阁楼"])
        XCTAssertTrue(table.session.state.houseRules.isEmpty)
        let s = table.session.state
        let ctx = ActionContext(state: { s }, emit: { _ in XCTFail("不得写入真人动作") })
        for tool in ["answer_ruling", "house_rule"] {
            await fails("只有真人") { _ = try await Actions.run(ctx, name: tool, args: [:], fromModel: true) }
        }
    }

    @MainActor
    func testCampaignFactsUseOnlyPublicEvents() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let transport = TalkTransport { _, _ in .init(text: "## 已知事实\n- 灯亮了") }
        let table = try openTalk(store, transport, kp: .local, [at("p1", "林默", .local)])
        try await table.session.narrate("PUBLIC_LIGHT")
        try await table.session.say(seatId: "p1", channel: .say, text: "SECRET_NOTE", secret: true)
        _ = try await table.extractCampaignFacts(existing: nil)
        let sent = body(transport.requests.last)
        XCTAssertTrue(sent.contains("PUBLIC_LIGHT"))
        XCTAssertFalse(sent.contains("SECRET_NOTE"))
    }

    @MainActor
    func testHiddenStandingBecomingPublicDropsSecretReasons() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let table = try openTalk(store, TalkTransport { _, _ in .init(text: "好。") }, kp: .local, [at("p1", "林默", .local)])
        _ = try await table.session.act(name: "standing", args: [
            "who": .string("沈医生"), "place": .string("诊所"), "change": .number(-1),
            "reason": .string("SECRET_暗中举报"), "heard": .string("线人"),
        ])
        _ = try await table.session.act(name: "standing", args: [
            "who": .string("沈医生"), "place": .string("诊所"), "change": .number(-1),
            "reason": .string("当面质问"), "heard": .string("争吵"), "shown": .bool(true),
        ])
        let p1 = GameLog.replay(base: [], log: Privacy.logForDevice(table.session.log, viewer: "p1"))
        let standing = try XCTUnwrap(p1.standings.first?.value)
        XCTAssertTrue(standing.shown)
        XCTAssertEqual(standing.reasons, ["当面质问（争吵）"])
        let wire = try JsonCodec.encodeString(Privacy.logForDevice(table.session.log, viewer: "p1"))
        XCTAssertFalse(wire.contains("SECRET_"))
    }

    @MainActor
    func testDowntimeGuardsCombatOwnerAndRemainderHealing() async throws {
        let (store, dir) = try makeStore()
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let table = try openTalk(store, TalkTransport { _, _ in .init(text: "好。") }, kp: .local, [at("p1", "林默", .local), at("p2", "周岚", .local)])
        _ = try await table.session.act(name: "pass_time", args: ["days": .number(5)])
        _ = try await table.session.act(name: "downtime", args: [
            "character": .string("周岚"), "action": .string("work"), "project": .string("打听消息"),
            "need": .number(10), "days": .number(2),
        ])
        let pid = try XCTUnwrap(table.session.state.projects.first?.id)
        await fails("没有这件事") {
            _ = try await table.session.act(name: "downtime", args: [
                "character": .string("林默"), "action": .string("drop"), "project": .string(pid),
            ])
        }
        _ = try await table.session.act(name: "downtime", args: [
            "character": .string("林默"), "action": .string("work"), "project": .string(pid),
            "need": .number(5), "days": .number(1),
        ])
        XCTAssertEqual(table.session.state.projects.count, 2)
        XCTAssertEqual(table.session.state.projects.first(where: { $0.id == pid })?.done, 2)
        _ = try await table.session.act(name: "combat", args: [
            "action": .string("start"),
            "npcs": .array([.object(["name": .string("护工"), "dex": .number(40), "hp": .number(10)])]),
        ])
        await fails("先结束战斗") {
            _ = try await table.session.act(name: "downtime", args: ["character": .string("林默"), "days": .number(1)])
        }
        var card = Character.create(name: "林默")
        card.attrs = Attrs(STR: 50, CON: 60, SIZ: 60, DEX: 50, APP: 50, INT: 50, POW: 50, EDU: 50)
        card.hp = 11; card.mp = 10; card.san = 50
        var st = Status.initial(card)
        st.hp = 2; st.majorWound = true
        var q = [8, 10, 3, 2]
        let made = try Journey.heal(card, st, days: 10, rng: { _ in q.removeFirst() })
        XCTAssertEqual(made.set.hp, 10)
        XCTAssertEqual(made.set.majorWound, false)
        XCTAssertTrue(made.note.contains("重伤痊愈"))
    }
}
