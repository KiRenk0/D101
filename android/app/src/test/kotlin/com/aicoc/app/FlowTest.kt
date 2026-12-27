package com.aicoc.app

import android.os.Looper
import androidx.activity.compose.setContent
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.lifecycle.ViewModelProvider
import com.aicoc.core.CheckEvent
import com.aicoc.core.Control
import com.aicoc.core.MemorySecrets
import com.aicoc.core.MessageEvent
import com.aicoc.core.MockLlm
import com.aicoc.core.Pace
import com.aicoc.core.PaceLength
import com.aicoc.core.PaceMates
import com.aicoc.core.Reply
import com.aicoc.core.RuleSystem
import com.aicoc.core.Seat
import com.aicoc.core.Seen
import com.aicoc.core.TestEvent
import com.aicoc.core.json
import com.aicoc.core.llm.Effort
import com.aicoc.core.llm.LlmProfile
import com.aicoc.core.llm.ThinkingMode
import com.aicoc.core.memoryStore
import com.aicoc.core.net.BusyMsg
import com.aicoc.core.net.DeniedMsg
import com.aicoc.core.net.EventsMsg
import com.aicoc.core.net.GuestMsg
import com.aicoc.core.net.HostMsg
import com.aicoc.core.net.IdeasMsg
import com.aicoc.core.net.LobbyMsg
import com.aicoc.core.net.OpenSeat
import com.aicoc.core.net.PonderMsg
import com.aicoc.core.net.RulingMsg
import com.aicoc.core.net.SitMsg
import com.aicoc.core.net.WaitMsg
import com.aicoc.core.net.WelcomeMsg
import com.aicoc.core.play.Prefs
import com.aicoc.core.play.Services
import com.aicoc.core.play.ThemeMode
import com.aicoc.core.play.ThemeName
import java.io.File
import java.time.Duration
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import okhttp3.OkHttpClient
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TestName
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

private var kpTurns = 0

/** 模拟的 GitHub 最新版本 */
private var latest = "v0.0.1"
private var broken = false
private var failNext = false
private val apk = "apk-000".repeat(140)

private fun script(r: Seen, n: Int): Reply {
    if ("api.github.com" in r.url) return Reply(raw = """{"tag_name":"$latest","body":"## 更新内容\n- 新增检查更新\n\n## 下载\n略","assets":[{"name":"D101-9.9.9-android.apk","size":${apk.length},"digest":"sha256:${
        java.security.MessageDigest.getInstance("SHA-256").digest(apk.toByteArray()).joinToString("") { "%02x".format(it) }
    }","browser_download_url":"https://github.com/KiRenk0/D101/releases/download/v9.9.9/D101-9.9.9-android.apk"}]}""".replace("\n", "\\n"))
    if ("/releases/download/" in r.url) return Reply(raw = if (broken) apk.replace('0', '1') else apk, delayMs = 5)
    if (r.body.isEmpty()) return Reply(raw = """{"data":[{"id":"mock-1"},{"id":"mock-2"}]}""")
    if (failNext) {
        failNext = false
        return Reply(status = 400, raw = """{"error":{"message":"模拟故障"}}""")
    }
    val system = r.json.getValue("messages").jsonArray[0].jsonObject.getValue("content").jsonPrimitive.content
    if ("你帮跑团玩家想" in system) return Reply("- 向徐老栓打听井绳的来历\n- 举灯照一照渡口的水面\n- 把旧收条和石碑上的字对一对\n- 先退到屋檐下，看看有没有人跟来")
    if ("跑团地图的图片" in system) return Reply("""{"rooms":[{"name":"前厅","from":"A1","to":"H10"},{"name":"书房","from":"I1","to":"T10"}],"doors":[{"at":"H5","side":"e","kind":"door"},{"at":"ZZ9","side":"e"}],"terrain":[{"kind":"obstacle","from":"D4","to":"E5"}],"labels":[{"at":"B2","text":"壁炉"}]}""")
    if ("上次讲到" in system) return Reply("上次大家在青渚渡口遇到了徐老栓。")
    if ("战役档案" in system) return Reply("## 已知事实\n- 水闸下有青石碑\n## 人物关系\n- 徐老栓赠予铜楔\n## 遗留线索\n- 异常水样去向")
    val tool = r.lastRole == "tool"
    if ("你来写“结局回访”" in system) return Reply("你们没有躲进推车，诊所的门还开着。")
    if ("连接测试" in system) return Reply(calls = listOf("roll_dice" to """{"expr":"1D6"}"""))
    if ("的助理" in system) return if (tool) Reply("陈阿四躲在**储油室**。") else Reply(calls = listOf("lookup_module" to """{"query":"陈阿四"}"""))
    if ("规则书的片段里整理要点" in system) return Reply("""{"dice":"2d6","low":false,"target":9,"hp":12,"stats":{"体魄":1,"身手":1},"skills":{"搏斗":0},"resources":[{"name":"灯油","max":3,"rest":"long"}],"summary":"掷 2D6 加属性。"}""")
    if ("# 规则书" in system) return if (tool) Reply("灯芯跳了一下，门闩松开了。") else Reply("门后传来脚步声。", listOf("lookup_rules" to """{"query":"检定"}""", "request_check" to """{"character":"许灯","name":"体魄","reason":"推门"}"""))
    if ("设计一名玩家角色" in system) return Reply("""{"name":"阿树","level":2,"hp":14,"stats":{"体魄":4},"skills":{"射击":2},"weapons":[{"name":"猎枪","skill":"射击","damage":"2D6"}],"resources":[{"name":"法力","max":5,"rest":"long"}]}""")
    if ("地下城主" in system) return if (tool) Reply("灯油的气味从地板缝里渗上来。") else Reply("磨坊的门虚掩着。", listOf("request_check" to """{"character":"布琳·石炉","name":"察觉","dc":10,"reason":"听听屋里的动静"}"""))
    if ("慢慢讲" in r.body && "插话了" !in r.body && "我躲进推车" !in r.body) return Reply("潮水一层一层退下去。".repeat(60), delayMs = 10)
    if ("我躲进推车" in r.body && !tool && "决定照做" !in r.body) return Reply("推车就停在后门。", listOf("offer_ruling" to """{"investigator":"沈砚秋","skill":"侦查","difficulty":"hard","goal":"躲进送药推车混进去","risk":"被护工撞见会挨盘问","fail":"推车被拉去锅炉房"}"""))
    if ("跑团里扮演调查员" in system) return Reply("顾长风按住腰间的枪套，侧身挡在门边。")
    if ("设计一名调查员" in system) return Reply("""{"name":"周岚","age":28,"gender":"女","occupation":"记者","residence":"上海","birthplace":"苏州","backstory":"追查失踪案。","items":["相机"]}""")
    if ("分配技能点" in system) return Reply("""{"occupation":{"侦查":50,"话术":40},"interest":{"聆听":30}}""")
    if (tool) return Reply("木板上的湿脚印从水里一直延伸到灯塔方向，没有返回的痕迹。\n\n*咚。咚。* 远处的闷响又近了一些。")
    return when (++kpTurns) {
        1 -> Reply("渡船靠岸时，雾已经漫过了栈桥。码头上空无一人，只有远处传来缓慢而沉闷的响声，像有人在厚墙后面拍手。", listOf("set_scene" to """{"title":"白礁码头","time":"1925年10月17日 傍晚","description":"浓雾，无人迎接。"}"""))
        2 -> Reply("你蹲下身，提灯凑近木板。", listOf("request_check" to """{"investigator":"沈砚秋","skill":"侦查","reason":"查看码头木板"}""", "san_check" to """{"investigator":"沈砚秋","loss":"1/1D3","reason":"脚印没有脚趾"}""", "give_clue" to """{"title":"湿脚印","text":"从水里上岸，走向灯塔，没有返回。"}"""))
        else -> Reply("雾更浓了。")
    }
}

class TestApp : AicocApp() {
    val mock = MockLlm(::script)
    val secrets = MemorySecrets()
    override fun updateHttp() = mock.http

    /** 系统的 FileProvider 只认“/”，在 Windows 上找不到文件，所以这一步改在模拟器上核对 */
    var toInstall: File? = null
    val serviceEvents = CopyOnWriteArrayList<Boolean>()
    val turnAlerts = CopyOnWriteArrayList<String>()
    override fun installUpdate(apk: File) {
        toInstall = apk
    }
    override fun setGenerating(active: Boolean, title: String, detail: String) {
        serviceEvents += active
    }
    override fun notifyTurn(title: String, body: String) {
        turnAlerts += "$title:$body"
    }
    override fun cancelTurn() {}
    override fun createServices() = Services(memoryStore(), secrets, OkHttpClient(), mock.client(secrets))
}

/** 在本机上运行真实的界面代码，走完整流程并截图。 */
@RunWith(RobolectricTestRunner::class)
@Config(application = TestApp::class, sdk = [35], qualifiers = "w411dp-h891dp-420dpi")
class FlowTest {
    @get:Rule val test = TestName()
    @get:Rule val ui = createAndroidComposeRule<MainActivity>()
    private val app get() = ui.activity.application as TestApp
    private val store get() = app.services.store

    @Before fun reset() {
        kpTurns = 0
        latest = "v0.0.1"
        broken = false
        failNext = false
        app.serviceEvents.clear()
        app.turnAlerts.clear()
        app.inForeground = true
    }

    // ---------- 操作 ----------

    private fun shot(name: String) {
        ui.waitForIdle()
        val dir = File(System.getProperty("shots")!!).apply { mkdirs() }
        val image = ui.onAllNodes(isRoot()).onLast().captureToImage().asAndroidBitmap()
        File(dir, "$name.png").outputStream().use { image.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun wait(what: String, ok: () -> Boolean) = try {
        ui.waitUntil(what, 15_000) { ok() }
    } catch (e: Throwable) {
        runCatching { shot("failure-${test.methodName}") }
        throw e
    }

    private fun count(m: SemanticsMatcher) = ui.onAllNodes(m).fetchSemanticsNodes().size
    private fun see(text: String) = wait("看到“$text”") { count(hasText(text, substring = true)) > 0 }

    /** 需要时先滚动到目标。 */
    private fun find(m: SemanticsMatcher): SemanticsNodeInteraction {
        ui.waitForIdle()
        if (count(m) == 0) {
            val lists = ui.onAllNodes(hasScrollToNodeAction())
            for (i in lists.fetchSemanticsNodes().indices) if (runCatching { lists[i].performScrollToNode(m) }.isSuccess) break
        }
        wait("找到 ${m.description}") { count(m) > 0 }
        return ui.onAllNodes(m).onFirst().also { runCatching { it.performScrollTo() } }
    }

    private fun tap(text: String) = find((hasText(text) or hasContentDescription(text)) and hasClickAction()).performClick().let { ui.waitForIdle() }
    private fun type(label: String, text: String) = find((hasText(label) or hasContentDescription(label)) and hasSetTextAction()).performTextReplacement(text)
    private fun pick(label: String, option: String) {
        find(hasText(label) and hasClickAction()).performClick()
        ui.waitForIdle()
        see(option)
        ui.onAllNodesWithText(option).onLast().also { runCatching { it.performScrollTo() } }.performClick()
        ui.waitForIdle()
    }

    private fun seed() {
        store.installSamples()
        store.save(LlmProfile("m", "模拟模型", baseUrl = "http://mock/v1", model = "mock-1"))
    }

    private fun themes(name: String) {
        for ((label, p) in listOf("archive-dark" to Prefs(ThemeName.Archive, ThemeMode.Dark), "mythos" to Prefs(ThemeName.Mythos), "plain" to Prefs(ThemeName.Plain, ThemeMode.Light), "plain-dark" to Prefs(ThemeName.Plain, ThemeMode.Dark))) {
            app.services.setPrefs(p)
            shot("$name-$label")
        }
        app.services.setPrefs(Prefs(mode = ThemeMode.Light))
    }

    // ---------- 流程 ----------

    @Test fun setup() {
        shot("home-empty")
        tap("载入示例模组和角色")
        see("克苏鲁的呼唤")
        shot("samples")
        tap("载入 COC7 示例")
        see("已载入一份短模组")
        see("角色卡已经有了")
        tap("设置")
        tap("添加")
        pick("服务商", "DeepSeek")
        type("接口地址", "http://mock/v1")
        type("API 密钥", "TESTKEY")
        tap("获取模型列表")
        see("找到 2 个模型")
        pick("从列表选择模型", "mock-2")
        shot("profile")
        tap("测试连接")
        see("可以主持游戏")
        tap("开启")
        pick("思考强度", "高")
        see("取决于服务商")
        shot("thinking")
        tap("保存")
        see("接口已保存")
        val p = store.profiles().single()
        assertEquals("DeepSeek" to "mock-2", p.name to p.model)
        assertEquals(ThinkingMode.On to Effort.High, p.thinking to p.effort)
        assertEquals("TESTKEY", app.secrets.get(p.secretId))
        shot("settings")
        themes("settings")
        find(hasText("话多话少可以在每局的“节奏”里选", substring = true))
        find(hasText("SRD 5.1", substring = true))
        shot("about")
        // 误删后从自动备份找回
        val card = store.characters()[0]
        com.aicoc.core.data.AutoBackup.run(store, app.backups)
        store.deleteCharacter(card.id)
        // 等提示条消失，免得截图只拍到它
        wait("提示消失") {
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(5))
            count(hasText("接口已保存")) == 0
        }
        tap("从自动备份恢复")
        see("用哪一天的备份")
        shot("restore")
        tap("恢复")
        see("恢复完成：找回 1")
        assertEquals(card, store.character(card.id))
    }

    /** 检查更新：启动时自动检查、提醒与忽略、下载校验、交给系统安装。 */
    @Test fun update() {
        val asked = { app.mock.requests.count { "api.github.com" in it.url } }
        wait("启动时自动检查一次") { asked() == 1 && app.updater.state.value.checkedAt > 0 }
        assertEquals(0, count(hasText("可以更新了", substring = true)))
        tap("设置")
        find(hasText("已是最新版本，上次检查", substring = true))
        latest = "v9.9.9"
        tap("检查更新")
        see("• 新增检查更新")
        assertEquals(0, count(hasText("略", substring = true)))
        shot("update")
        broken = true
        tap("下载并安装")
        see("校验不通过")
        assertEquals(null, app.toInstall)
        broken = false
        tap("下载并安装")
        wait("下载完成并打开安装程序") { app.toInstall != null }
        assertEquals("D101-9.9.9-android.apk" to apk, app.toInstall!!.let { it.name to it.readText() })
        tap("返回")
        find(hasText("发现新版本 9.9.9", substring = true))
        find(hasText("自动检查更新"))
        shot("update-settings")
        tap("跑团")
        see("D101 9.9.9 可以更新了")
        shot("update-home")

        // 自动检查更新弹窗：命中 24 小时缓存，不重复请求 GitHub
        val model = androidx.lifecycle.ViewModelProvider(ui.activity)[AppModel::class.java]
        val askedBefore = asked()
        kotlinx.coroutines.runBlocking { model.checkQuietly() }
        see("发现新版本 D101 9.9.9")
        assertEquals(askedBefore, asked())
        shot("update-popup")
        tap("以后再说")
        wait("自动弹窗关闭") { count(hasText("发现新版本 D101 9.9.9")) == 0 }
        kotlinx.coroutines.runBlocking { model.checkQuietly() }
        see("发现新版本 D101 9.9.9")
        ui.onAllNodes(hasText("忽略这个版本") and hasClickAction()).onLast().performClick()
        ui.waitForIdle()
        wait("不再提醒") { count(hasText("可以更新了", substring = true)) == 0 && count(hasText("发现新版本 D101 9.9.9")) == 0 }
        kotlinx.coroutines.runBlocking { model.checkQuietly() }
        assertEquals(0, count(hasText("发现新版本 D101 9.9.9")))

        tap("设置")
        tap("自动检查更新")
        wait("设置已保存") { store.setting<Prefs>("prefs")?.autoUpdate == false }
    }

    @Test fun solo() {
        seed()
        tap("新开一局")
        pick("角色卡", "沈砚秋（记者）")
        tap("添加")
        ui.waitForIdle()
        find(hasText("请选择") and hasClickAction()).performClick()
        ui.onAllNodesWithText("顾长风", substring = true).onLast().performClick()
        pick("模组", "雾钟（示例模组）")
        shot("new-game")
        pick("每次叙述", "短一些")
        shot("v14-pace")
        tap("开始")
        see("一切就绪")
        tap("开始故事")
        see("雾已经漫过了栈桥")
        type("输入内容", "我检查码头的木板")
        tap("发送")
        assertEquals(Pace(length = PaceLength.Short), store.games().single().pace)
        wait("等待掷骰") { count(hasText("掷骰") and hasClickAction()) > 0 }
        shot("gate")
        fun settled() = store.games().single().let { g -> store.log(g.id).filterIsInstance<MessageEvent>().count { "湿脚印从水里" in it.text } == 2 }
        while (!settled()) {
            for (t in listOf("掷骰", "接受失败")) if (count(hasText(t) and hasClickAction()) > 0) tap(t)
            ui.waitForIdle()
            Thread.sleep(20)
        }
        wait("这一轮结束") { count(hasText("停止")) == 0 }
        shot("play")
        themes("play")
        val log = store.log(store.games().single().id)
        assertEquals(1, log.filterIsInstance<CheckEvent>().distinctBy { it.checkId }.count { it.skillName == "侦查" })
        assertTrue(log.filterIsInstance<MessageEvent>().any { "侧身挡在门边" in it.text })
        tap("线索")
        see("走向灯塔")
        shot("clues")
        tap("角色")
        see("查找技能")
        shot("sheet")
        tap("对话")

        tap("换个说法")
        see("雾更浓了")
        find(hasText("我检查码头的木板")).performTouchInput { longClick() }
        tap("撤回到这里之前")
        tap("撤回")
        wait("撤回完成，原文回到输入框") { count(hasText("我检查码头的木板") and hasSetTextAction()) == 1 && count(hasText("我检查码头的木板")) == 1 }
        type("输入内容", "我检查码头的缆绳")
        shot("take-back")
        tap("返回")
        tap("雾钟（示例模组）")
        wait("没发出的文字还在") { count(hasText("我检查码头的缆绳") and hasSetTextAction()) == 1 }
        type("输入内容", "")
        wait("清空后不再保留") {
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(2))
            store.rawSetting("unsent:${store.games().single().id}") == null
        }
        tap("结团")
        see("幕后成长")
        ui.onAllNodesWithText("结算").onFirst().performClick()
        see("已写回角色卡")
        shot("end")
        tap("返回")
        tap("结团")
        see("已写回角色卡")
        wait("只剩队友没有结算") { count(hasText("结算") and hasClickAction()) == 1 }
        tap("返回")
        tap("返回")
        see("AI 主持")
        shot("home")
    }

    @Test fun keeper() {
        seed()
        tap("新开一局")
        tap("我当 KP")
        pick("角色卡", "顾长风（私家侦探）")
        pick("模组", "雾钟（示例模组）")
        tap("开始")
        see("由你开场")
        type("输入内容", "夜里，灯塔忽然熄灭。")
        tap("发送")
        see("灯塔忽然熄灭")
        tap("AI 全体行动")
        see("侧身挡在门边")
        tap("主持")
        shot("keeper-tools")
        tap("要求检定")
        see("结果在“对话”里")
        tap("助理")
        type("向助理提问", "陈阿四在哪里")
        tap("提问")
        see("储油室")
        shot("keeper-helper")
        tap("模组")
        type("在模组和资料里查找", "陈阿四")
        see("陈阿四")
        shot("keeper-module")
        tap("对话")
        see("侦查")
        shot("keeper-talk")
        tap("返回")
        see("我主持")
    }

    /** 用假房主核对每一步的界面都会刷新。规则和隔离由核心测试负责。 */
    @Test fun join() {
        seed()
        lateinit var host: WebSocket
        val got = CopyOnWriteArrayList<GuestMsg>()
        fun send(m: HostMsg) = host.send(json.encodeToString<HostMsg>(m))
        val server = MockWebServer()
        server.enqueue(MockResponse.Builder().webSocketUpgrade(object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                host = webSocket
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                got += json.decodeFromString<GuestMsg>(text)
            }
        }).build())
        server.start()
        tap("加入房间")
        type("房间地址", "127。0.0.1：${server.port}") // 中文键盘常打出全角符号
        type("房间码", "123456")
        type("你的称呼", "小李")
        shot("join")
        tap("加入")
        see("正在连接")
        wait("收到加入请求") { got.isNotEmpty() }
        send(WaitMsg)
        see("等待房主同意")
        send(LobbyMsg("夜班", listOf(OpenSeat("p2", "空位 2")), RuleSystem.Cpred))
        see("还没有赛博朋克 RED的角色卡")
        send(LobbyMsg("海边的灯", listOf(OpenSeat("p2", "空位 2"))))
        see("空位 2")
        send(LobbyMsg("海边的灯", listOf(OpenSeat("p2", "空位 2"), OpenSeat("p3", "空位 3"))))
        see("空位 3")
        val card = store.characters().first()
        pick("自带的角色卡", card.name)
        shot("lobby")
        ui.onAllNodesWithText("坐这里").onFirst().performClick()
        wait("收到选座") { got.any { it is SitMsg && it.character == card } }
        send(WelcomeMsg("海边的灯", "p2", "TOKEN", listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p2", "小李", Control.Remote, card)), 0, emptyList(), false))
        see("尚未开场")
        send(BusyMsg(true))
        see("正在构思")
        send(BusyMsg(false))

        // 行动灵感由房主代想，次数用完就不能再换
        send(EventsMsg(listOf(MessageEvent(com.aicoc.core.Channel.Narration, "KP", "灯塔的门半掩着。").stamped("e1", 1, 1L, Seat.KP, com.aicoc.core.Visibility.Public))))
        see("灯塔的门半掩着")
        assertEquals(0, count(hasText("行动灵感")))
        send(IdeasMsg(emptyList(), false, 1))
        tap("行动灵感")
        wait("请房主想") { got.any { it == PonderMsg() } }
        send(IdeasMsg(emptyList(), true, 0))
        see("正在想几个方向")
        send(IdeasMsg(listOf("推开灯塔的门"), false, 0))
        see("推开灯塔的门")
        assertEquals(0, count(hasText("换一批")))
        shot("v15-guest-ideas")
        tap("收起")

        // 裁定只有本人能回答
        send(EventsMsg(listOf(com.aicoc.core.RulingEvent("r1", "p2", "爬上灯塔外墙", "攀爬（困难）", "失手会摔伤").stamped("e2", 2, 1L, Seat.KP, com.aicoc.core.Visibility.Public))))
        see("可能的代价：失手会摔伤")
        assertEquals(0, count(hasText("记成桌规")))
        tap("照做")
        wait("收到决定") { got.any { it == RulingMsg("r1", com.aicoc.core.RulingChoice.Do) } }
        send(DeniedMsg("房主收回了座位"))
        see("已离开房间")
        shot("room")
        server.close()
    }

    @Test fun cards() {
        seed()
        tap("角色卡")
        shot("cards")
        tap("AI 车卡")
        type("你想要什么样的角色", "不信邪的女记者")
        tap("开始车卡")
        see("核对角色卡")
        shot("review")
        tap("保存")
        wait("新卡已保存") { store.characters().any { it.name == "周岚" } }
        see("周岚")
        assertTrue(store.characters().any { it.name == "周岚" && it.occupation == "记者" })
        tap("手动车卡")
        shot("create")
        tap("购点")
        see("当前合计")
        tap("快速分配")
        tap("确定属性，下一步")
        see("职业与技能")
        type("姓名", "手工")
        type("信用评级职业点", "20")
        type("聆听兴趣点", "30")
        shot("create-skills")
        tap("保存角色卡")
        tap("确定")
        see("基本信息")
        val c = store.characters().single { it.name == "手工" }
        assertEquals(20 to 50, c.skills["信用评级"] to c.skills["聆听"])
        type("职业", "作家")
        tap("返回")
        see("放弃未保存的修改")
        tap("取消")
        tap("保存")
        see("已保存")
        assertEquals("作家", store.character(c.id)!!.occupation)
        shot("character")
        tap("返回")
        tap("资料库")
        tap("雾钟（示例模组）")
        see("会剧透")
        shot("book")
        tap("用 AI 整理索引")
        see("连续 3 次")
        tap("显示内容")
        tap("编辑正文")
        type("正文", "# 新\n改过的正文")
        tap("保存修改")
        wait("正文已保存") { store.books().single().text.startsWith("# 新") }
        see("改过的正文")
        assertFalse(store.books().single().text.contains("陈阿四"))
    }

    // ---------- 其他规则 ----------

    private fun tests() = store.games().first().let { g -> store.log(g.id).filterIsInstance<TestEvent>() }

    private fun roll(total: Int) {
        wait("等待掷骰") { count(hasText("掷骰") and hasClickAction()) > 0 }
        tap("掷骰")
        wait("第 $total 次检定") { tests().size == total }
    }

    @Test fun dnd() {
        store.save(LlmProfile("m", "模拟模型", baseUrl = "http://mock/v1", model = "mock-1"))
        tap("载入示例模组和角色")
        tap("载入 D&D 5e 示例")
        see("角色卡已经有了")
        tap("新开一局")
        see("我当冒险者")
        pick("角色卡", "布琳·石炉（牧师）")
        pick("模组", "磨坊下的灯（D&D 示例模组）")
        shot("dnd-new")
        tap("开始")
        tap("开始故事")
        roll(1)
        see("灯油的气味")
        wait("这一轮结束") { count(hasText("停止")) == 0 }
        shot("dnd-play")
        tap("角色")
        see("护甲等级")
        shot("dnd-sheet")
        tap("敏捷豁免")
        see("敏捷豁免检定")
        tap("优势")
        shot("dnd-ask")
        tap("发起检定")
        tap("对话")
        roll(2)
        assertEquals(listOf("察觉" to 0, "敏捷豁免" to 1), tests().map { it.skillName to it.result.mode })
        see("取高")
        shot("dnd-talk")
        tap("结团")
        see("升一级")
        tap("结算")
        see("已写回角色卡")
        shot("dnd-end")
        tap("返回")
        tap("返回")
        see("D&D 5e · AI 主持")

        tap("角色卡")
        tap("布琳·石炉")
        shot("dnd-card")
        tap("升一级")
        tap("保存")
        see("已保存")
        assertEquals(2, store.character("sample-dnd-cleric")!!.rpg!!.level)
        find(hasText("添加资源"))
        shot("dnd-card-resources")
        tap("返回")

        tap("手动车卡")
        see("手动车卡：D&D 5e")
        type("姓名", "手工")
        pick("职业", "法师")
        tap("购点")
        see("已花 27 点")
        shot("dnd-create")
        type("智力", "14")
        see("已花 25 点")
        tap("掷骰")
        tap("标准数列")
        shot("dnd-create-stats")
        tap("保存角色卡")
        see("基本信息")
        assertEquals("法师" to 1, store.characters().single { it.name == "手工" }.let { it.occupation to it.rpg!!.level })
    }

    @Test fun cyberpunk() {
        store.installSamples()
        store.installSamples(RuleSystem.Cpred)
        app.services.setPrefs(Prefs(manualRoll = false))
        tap("角色卡")
        shot("cards-mixed")
        tap("赛博朋克 RED")
        wait("只剩赛博朋克的卡") { count(hasText("记者", substring = true)) == 0 }
        tap("手动车卡")
        see("手动车卡：属性")
        tap("赛博朋克 RED")
        see("手动车卡：赛博朋克 RED")
        type("姓名", "手工")
        shot("cp-create")
        type("查找技能", "手枪")
        find(hasContentDescription("手枪") and hasSetTextAction()).performTextReplacement("0")
        find(hasText("技能点须正好用完", substring = true))
        shot("cp-create-skills")
        tap("恢复推荐配置")
        tap("保存角色卡")
        see("基本信息")
        val c = store.characters().single { it.name == "手工" }
        assertEquals(RuleSystem.Cpred to 4, c.system to c.rpg!!.level)
        shot("cp-card")
        tap("返回")

        tap("跑团")
        tap("新开一局")
        tap("赛博朋克 RED")
        tap("我当 KP")
        pick("角色卡", "阿迅（独狼）")
        tap("开始")
        tap("主持")
        tap("角色攻击")
        shot("cp-tools")
        type("目标", "安保")
        type("射击难度 DV", "13")
        find(hasText("攻击") and hasClickAction()).performClick()
        wait("攻击已记录") { tests().size == 1 }
        tap("调整状态")
        type("资源增减", "人性 -3")
        type("生命增减", "-4")
        tap("应用")
        see("结果在“对话”里")
        tap("开始战斗")
        type("敌人与先攻加值", "安保 +6\n{{PERSON_o8ne1xnb}}")
        tap("掷先攻")
        see("下一位")
        shot("cp-flow")
        tap("角色")
        see("头部护甲")
        shot("cp-sheet")
        tap("对话")
        see("战斗 第 1 轮")
        shot("cp-talk")
    }

    @Test fun custom() {
        store.save(LlmProfile("m", "模拟模型", baseUrl = "http://mock/v1", model = "mock-1"))
        tap("角色卡")
        tap("手动车卡")
        tap("通用规则")
        see("请按你们的规则填写")
        type("姓名", "手工")
        type("属性名", "力量")
        tap("添加属性")
        type("力量", "-2")
        type("技能名", "潜行")
        tap("添加技能")
        type("潜行", "60")
        shot("custom-create")
        tap("保存")
        wait("新卡已保存") { store.characters().size == 1 }
        val c = store.characters().single()
        assertEquals(mapOf("力量" to -2) to mapOf("潜行" to 60), c.rpg!!.stats to c.rpg!!.skills)
        tap("AI 车卡")
        see("请在设想里写明规则")
        tap("开始车卡")
        see("核对角色卡")
        tap("保存")
        wait("新卡已保存") { store.characters().any { it.name == "阿树" } }

        tap("跑团")
        tap("新开一局")
        see("通用规则可以玩任何掷骰方式")
        tap("我当 KP")
        pick("角色卡", "手工")
        tap("开始")
        tap("角色")
        see("点技能或属性可以检定")
        shot("custom-sheet")
        // 主动检定的对话框带输入框，这个测试环境里无法进入空闲状态，改在模拟器上核对
        tap("主持")
        type("技能或属性", "潜行")
        type("检定骰", "1D100")
        pick("成功条件", "骰子不高于数值")
        tap("要求检定")
        wait("检定已记录") { tests().size == 1 }
        assertEquals("1D100" to 60, tests().single().result.let { it.dice to it.target })
        tap("休息")
        shot("custom-tools")
        tap("全队充分休息")
        see("结果在“对话”里")
    }

    /** 界面与内容分别选字体；文件被删或不是字体时恢复默认。 */
    @Test fun fonts() {
        seed()
        app.services.setPrefs(Prefs(mode = ThemeMode.Light))
        val kai = File("C:/Windows/Fonts/simkai.ttf")
        org.junit.Assume.assumeTrue(kai.isFile)
        val id = Fonts.add(app, "simkai.ttf", kai.readBytes())
        assertTrue(runCatching { Fonts.add(app, "x.ttf", "不是字体".toByteArray()) }.exceptionOrNull() is com.aicoc.core.CocException)
        assertEquals(id, Fonts.add(app, "again.ttf", kai.readBytes()))
        assertEquals(listOf(id), Fonts.imported(app).map { it.first })
        val name = Fonts.imported(app).single().second
        tap("设置")
        see("内容预览")
        pick("界面字体", "系统衬线体（宋体）")
        wait("界面字体已保存") { app.services.prefs.value.uiFont == "serif" }
        pick("内容字体", name)
        wait("内容字体已保存") { app.services.prefs.value.let { it.uiFont == "serif" && it.textFont == id } }
        find(hasText("导入字体文件"))
        shot("fonts-settings")
        val g = com.aicoc.core.data.Game("g", "字体", seats = listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p", "我", Control.Local, store.characters().first())))
        store.save(g)
        store.append("g", listOf(MessageEvent(com.aicoc.core.Channel.Narration, "KP", "雾漫过栈桥。**灯塔**亮了一下。")), Seat.KP)
        tap("跑团")
        tap("字体")
        see("灯塔")
        shot("fonts-play")
        tap("返回")
        app.services.setPrefs(Prefs(mode = ThemeMode.Light, uiFont = id, textFont = "file:没有这个字体.ttf"))
        shot("fonts-home")
        tap("设置")
        wait("读出已导入的字体") { find(hasText("支持 ttf", substring = true)); count(hasText("删除") and hasClickAction()) > 0 }
        ui.onAllNodes(hasText("删除") and hasClickAction()).onLast().performClick()
        see("正在使用它的地方会恢复默认字体")
        ui.onAllNodes(hasText("删除") and hasClickAction()).onLast().performClick()
        // 文件本身在 Windows 上被占用，删不掉；删除结果在模拟器上核对
        wait("不再使用这个字体") { app.services.prefs.value.uiFont.isEmpty() }
        shot("fonts-removed")
    }

    /** 规则书：载入、整理要点、按书建卡、AI 主持与真人主持。 */
    @Test fun rules() {
        val title = "灯火轻规则（示例）"
        store.save(LlmProfile("m", "模拟模型", baseUrl = "http://mock/v1", model = "mock-1"))
        tap("资料库")
        tap("规则书")
        see("还没有规则书")
        shot("rules-empty")
        tap("载入示例")
        tap("载入 通用规则 示例")
        see(title)
        tap(title)
        see("规则要点")
        shot("rules-book")
        tap("用 AI 整理")
        tap("重新整理")
        wait("AI 整理要点") { store.book("sample-rules")!!.sheet?.target == 9 }
        type("固定目标值", "8")
        type("技能与默认值", "搏斗 1，潜行")
        find(hasText("保存要点"))
        shot("rules-sheet")
        tap("保存要点")
        wait("要点已保存") { store.book("sample-rules")!!.sheet!!.let { it.target == 8 && it.dice == "2D6" && it.skills == mapOf("搏斗" to 1, "潜行" to 0) } }
        tap("返回")

        tap("角色卡")
        tap("手动车卡")
        see("按规则书建卡")
        pick("按规则书建卡", title)
        type("姓名", "许灯")
        shot("rules-card")
        tap("保存")
        wait("新卡已保存") { store.characters().size == 1 }
        val c = store.characters().single()
        assertEquals(listOf(12, 1, "灯油"), listOf(c.hpMax, c.rpg!!.stats["体魄"], c.rpg!!.resources.single().name))

        tap("跑团")
        tap("新开一局")
        tap(title)
        shot("rules-new")
        pick("角色卡", "许灯")
        tap("开始")
        tap("开始故事")
        wait("等待掷骰") { count(hasText("掷骰") and hasClickAction()) > 0 }
        tap("掷骰")
        see("灯芯跳了一下")
        assertEquals(Triple("2D6", 8, 1), tests().single().result.let { Triple(it.dice, it.target, it.modifier) })
        shot("rules-play")
        tap("返回")

        tap("新开一局")
        tap("我当 KP")
        tap(title)
        pick("角色卡", "许灯")
        tap("开始")
        tap("主持")
        type("技能或属性", "体魄")
        tap("要求检定")
        wait("检定已记录") { tests().size == 1 }
        assertEquals("2D6" to 8, tests().single().result.let { it.dice to it.target })
        tap("模组")
        pick("显示", "规则书《$title》")
        find(hasText("睡足一夜恢复 1D6 点生命", substring = true))
        shot("rules-module")
    }

    @Test @Config(qualifiers = "w1280dp-h800dp-land-240dpi") fun tablet() {
        seed()
        shot("tablet-home")
        tap("新开一局")
        pick("角色卡", "沈砚秋（记者）")
        tap("开始")
        tap("开始故事")
        see("雾已经漫过了栈桥")
        shot("tablet-play")
    }

    /** 0.5 开局后还能改：复制 .st、修正数值、本局设置、座位管理、前情摘要剧透提示、换个说法、长按复制。 */
    @Test fun v05() {
        seed()
        tap("角色卡")
        tap("沈砚秋")
        tap("更多")
        tap("复制 .st")
        wait("剪贴板有 .st") {
            val cm = ui.activity.getSystemService(android.content.Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
            cm.primaryClip?.getItemAt(0)?.text?.toString()?.startsWith(".st ") == true
        }
        tap("返回")

        tap("跑团")
        tap("新开一局")
        pick("角色卡", "沈砚秋（记者）")
        tap("开始")
        tap("开始故事")
        see("雾已经漫过了栈桥")

        // 长按复制
        ui.onAllNodes(hasText("雾已经漫过了栈桥", substring = true)).onFirst().performTouchInput { longClick() }
        wait("复制菜单") { count(hasText("复制文字")) > 0 }
        tap("复制文字")
        wait("剪贴板已复制叙述") {
            val cm = ui.activity.getSystemService(android.content.Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
            cm.primaryClip?.getItemAt(0)?.text?.toString()?.contains("雾已经漫过了栈桥") == true
        }

        // 换个说法（此时末尾是 KP 叙述；第 2 次脚本回复含工具调用，但换个说法禁用工具所以只输出叙述）
        wait("出现换个说法按钮") { count(hasText("换个说法")) > 0 }
        tap("换个说法")
        see("你蹲下身，提灯凑近木板。")
        assertTrue(store.log(store.games()[0].id).none { it is CheckEvent })

        // 修正数值
        tap("角色")
        tap("修正数值")
        val gid = store.games()[0].id
        type("备注（可选）", "测试修正")
        type("异常状态", "受惊")
        tap("保存")
        wait("手动修正写入") { store.log(gid).any { it is com.aicoc.core.StatusEvent && "（手动修正）" in it.note } }
        shot("v05-correct")

        // 本局设置
        tap("更多")
        tap("本局设置")
        type("存档名称", "改后标题")
        type("给 AI 的额外要求", "多写海风")
        tap("保存")
        wait("本局设置已保存") { store.game(gid)?.let { it.title == "改后标题" && it.house == "多写海风" } == true }

        // 前情摘要剧透确认
        tap("更多")
        tap("前情摘要")
        see("可能包含剧透")
        tap("仍要查看")
        type("摘要内容", "手动记下的前情")
        tap("保存")
        wait("前情摘要已保存") { store.log(gid).any { it is com.aicoc.core.SummaryEvent && it.text == "手动记下的前情" } }

        // 座位管理
        tap("座位")
        tap("真人主持")
        wait("出现主持标签") { count(hasText("主持") and hasClickAction()) > 0 }
        shot("v05-seats")
        tap("添加座位")
        pick("角色卡", "顾长风（私家侦探）")
        tap("添加")
        see("顾长风")
        tap("AI 主持")
        wait("隐藏主持标签") { count(hasText("主持") and hasClickAction()) == 0 }
    }

    /** 0.6 花得明白，等得安心：出错就地重试、用量统计、前台服务与后台通知钩子。 */
    @Test fun v06() {
        seed()
        tap("跑团")
        tap("新开一局")
        pick("角色卡", "沈砚秋（记者）")
        tap("开始")
        failNext = true
        app.inForeground = false
        tap("开始故事")
        see("生成失败")
        see("模拟故障")
        shot("v06-error")
        assertTrue(app.serviceEvents.contains(true))
        assertTrue(app.turnAlerts.any { "生成出错" in it })
        app.inForeground = true
        tap("重试")
        see("雾已经漫过了栈桥")
        tap("更多")
        tap("用量统计")
        see("本局累计")
        shot("v06-usage")
    }

    /** 0.7 战斗算得准：常用检定固定到输入框上方、战斗序列按 KP/玩家视角显示敌人数值/伤势。 */
    @Test fun v07() {
        seed()
        val c = store.characters().first { it.name == "沈砚秋" }
        store.save(com.aicoc.core.data.Game("v07-kp", "战斗测试", listOf(Seat(Seat.KP, "KP", Control.Local), Seat("p1", "我", Control.Local, c))))
        tap("跑团")
        tap("战斗测试")
        tap("主持")
        tap("开始战斗")
        type("敌人与敏捷 [生命] [护甲]", "食尸鬼 65 13 1")
        ui.onAllNodes(hasText("开始战斗") and hasClickAction()).onLast().performClick()
        wait("战斗已开始") { store.log("v07-kp").any { it is com.aicoc.core.CombatEvent } }
        tap("对话")
        see("生命 13/13")
        see("护甲 1")
        tap("角色")
        find(hasContentDescription("固定 侦查")).performClick()
        tap("对话")
        shot("v07-combat-pins")
        tap("返回")

        store.save(com.aicoc.core.data.Game("v07-pl", "玩家战斗", listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "我", Control.Local, c))))
        store.append("v07-pl", listOf(com.aicoc.core.CombatEvent(com.aicoc.core.Combat(1, 0, listOf(
            com.aicoc.core.Combatant("npc0", "食尸鬼", 65, null, 6, 13, 1, null, "重伤"),
            com.aicoc.core.Combatant("p1", "沈砚秋", 60, "p1"),
        )))), Seat.KP)
        tap("玩家战斗")
        see("重伤")
        see("侦查 65")
        assertEquals(0, count(hasText("6/13", substring = true)))
        assertEquals(0, count(hasText("护甲 1", substring = true)))
        shot("v07-player-combat")
    }

    /** 0.8 长团：长篇示例、战役延续、无剧透“上次讲到”、私人笔记、人物地点、图片手书、搜索跳转、存档分支、结团保存战役。 */
    @Test fun v08() {
        seed()
        store.installLongSample()
        assertTrue((store.book("sample-manor")?.text?.length ?: 0) > 5000)

        tap("跑团")
        tap("战役")
        tap("新建战役")
        type("战役名称", "江南水脉")
        type("已知事实（每行一条）", "耳纹与水脉异象相关")
        tap("保存")
        see("江南水脉")
        wait("战役已写入") { store.campaigns().any { it.title == "江南水脉" } }
        val camp = store.campaigns().single { it.title == "江南水脉" }
        val c = store.characters().first { it.name == "沈砚秋" }
        val gid = "v08-long"
        store.save(com.aicoc.core.data.Game(
            gid, "青潮长团",
            listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "我", Control.Local, c)),
            moduleId = "sample-manor", campaignId = camp.id,
        ))
        val bmp = android.graphics.Bitmap.createBitmap(16, 16, android.graphics.Bitmap.Config.ARGB_8888)
        bmp.eraseColor(android.graphics.Color.rgb(90, 120, 150))
        val baos = java.io.ByteArrayOutputStream()
        bmp.compress(android.graphics.Bitmap.CompressFormat.JPEG, 85, baos)
        val imgUrl = "data:image/jpeg;base64," + android.util.Base64.encodeToString(baos.toByteArray(), android.util.Base64.NO_WRAP)
        store.append(gid, listOf(
            com.aicoc.core.SceneEvent("青渚渡口", "雾气初起", "戌时"),
            MessageEvent(com.aicoc.core.Channel.Npc, "徐老栓", "别碰井边的湿绳。"),
            com.aicoc.core.ClueEvent("c08", "旧收条", "光绪二十二年沉碑"),
            com.aicoc.core.HandoutEvent("h08", "渡口旧船票", "背面积着水渍", imgUrl),
            com.aicoc.core.SummaryEvent(4, "SECRET_SUMMARY_NO_SPOILER"),
        ), Seat.KP)
        store.setSetting("opened:$gid", System.currentTimeMillis() - 5L * 86_400_000L - 5000L)

        tap("返回")
        tap("青潮长团")
        see("距离上次游玩已过 5 天")
        tap("查看回顾")
        see("上次大家在青渚渡口遇到了徐老栓")
        assertEquals(0, count(hasText("SECRET_SUMMARY_NO_SPOILER", substring = true)))
        shot("v08-recap")
        tap("返回")

        tap("笔记")
        type("私人笔记", "先找温医师核对药方")
        wait("私人笔记已保存") { store.setting<String>("notes:$gid") == "先找温医师核对药方" }
        tap("人物地点")
        see("徐老栓")
        see("青渚渡口")
        shot("v08-world")

        tap("线索")
        see("渡口旧船票")
        shot("v08-handout")

        tap("搜索")
        type("搜索记录", "船票")
        see("命中 1 条")
        tap("关闭")

        // 行动灵感：点一条放进输入框，不直接发送；写了内容时接在后面
        tap("对话")
        tap("行动灵感")
        see("举灯照一照渡口的水面")
        shot("v10-ideas")
        tap("举灯照一照渡口的水面")
        tap("向徐老栓打听井绳的来历")
        see("举灯照一照渡口的水面\n向徐老栓打听井绳的来历")
        assertEquals(5, store.log(gid).size)
        tap("收起")
        see("行动灵感")

        val branch = store.branchGame(gid, 2, "青潮分支")
        assertEquals(5, store.log(gid).size)
        assertEquals(2, store.log(branch.id).size)

        find(hasContentDescription("结团")).performClick()
        tap("AI 提取已知事实")
        wait("事实已提取") { count(hasText("水闸下有青石碑", substring = true)) > 0 }
        tap("保存到战役")
        wait("战役已更新") { store.campaign(camp.id)!!.facts.contains("水闸下有青石碑") }
    }

    /** 0.11 背包：从角色页打开、使用、转交、容器、公共物品，以及角色卡里的负重上限。 */
    @Test fun v11() {
        seed()
        val shen = store.character("sample-shen")!!.copy(items = listOf("绷带×3", "帆布背包", "怀表"), bag = null)
        val gu = store.character("sample-gu")!!
        val gid = "v11-bag"
        store.save(com.aicoc.core.data.Game(gid, "背包测试", listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "甲", Control.Local, shen), Seat("p2", "乙", Control.Ai, gu))))
        store.append(gid, listOf(MessageEvent(com.aicoc.core.Channel.Narration, "KP", "雨下了一整夜。")), Seat.KP)
        fun now() = com.aicoc.core.GameLog.replay(store.game(gid)!!.seats, store.log(gid))
        fun held(id: String) = now().status.getValue(id).held

        tap("跑团")
        tap("背包测试")
        see("雨下了一整夜。")
        tap("背包")
        tap("帆布背包")
        tap("可以装别的东西（容器）")
        tap("保存修改")
        wait("背包成为容器") { held("p1").any { it.container } }
        tap("绷带×3")
        shot("v11-item")
        tap("使用一份")
        wait("使用后减少一份") { "绷带×2" in now().status.getValue("p1").items }
        tap("绷带×2")
        tap("转交")
        wait("转交给队友") { "绷带×2" in now().status.getValue("p2").items }
        tap("怀表")
        tap("放入公共物品")
        wait("放入公共物品") { now().stash.size == 1 }
        see("取走怀表")
        shot("v11-bag")
        tap("取走怀表")
        wait("取回公共物品") { now().stash.isEmpty() && "怀表" in now().status.getValue("p1").items }
        tap("返回")

        tap("角色卡")
        tap(gu.name)
        find(hasContentDescription("更多")).performClick()
        tap("背包")
        type("上限（千克）", "20")
        tap("保存上限")
        wait("负重上限已保存") { store.character("sample-gu")!!.carryMax == 20.0 }
        shot("v11-card-bag")
    }

    /** 0.12 地图：导入图片、AI 读图、画墙、放棋子、拖动、测距、迷雾，以及玩家看到的版本。 */
    @Test fun v12() {
        seed()
        val gid = "v12-map"
        val shen = store.character("sample-shen")!!
        val gu = store.character("sample-gu")!!
        val seats = listOf(Seat(Seat.KP, "KP", Control.Local), Seat("p1", "甲", Control.Ai, shen), Seat("p2", "乙", Control.Ai, gu))
        store.save(com.aicoc.core.data.Game(gid, "地图测试", seats))
        val fight = com.aicoc.core.Combat(1, 0, listOf(com.aicoc.core.Combatant("p1", shen.name, 60, "p1"), com.aicoc.core.Combatant("npc0", "食尸鬼", 65, null, 6, 13), com.aicoc.core.Combatant("p2", gu.name, 50, "p2")))
        store.append(gid, listOf(MessageEvent(com.aicoc.core.Channel.Narration, "KP", "门厅里一片漆黑。"), com.aicoc.core.CombatEvent(fight)), Seat.KP)
        fun board() = com.aicoc.core.GameLog.replay(store.game(gid)!!.seats, store.log(gid)).board
        fun at(id: String) = board()!!.token(id)!!.at

        // 画布上的格子位置：整张地图居中显示时按同样的办法算
        fun SemanticsNodeInteraction.drag(vararg cells: Pair<Float, Float>) = performTouchInput {
            val k = minOf(width / 20.6f, height / 10.6f)
            fun spot(c: Pair<Float, Float>) = androidx.compose.ui.geometry.Offset((width - 20 * k) / 2 + c.first * k, (height - 10 * k) / 2 + c.second * k)
            down(spot(cells[0]))
            for (c in cells.drop(1)) for (n in 1..4) {
                advanceEventTime(16)
                moveTo(spot(c))
            }
            up()
        }.also { ui.waitForIdle() }

        tap("跑团")
        tap("地图测试")
        tap("地图")
        see("还没有地图")
        shot("v12-empty")
        tap("新建地图")
        val editor = ViewModelProvider(ui.activity)[AppModel::class.java].stack.last() as MapEditorScreen
        val plan = android.graphics.Bitmap.createBitmap(800, 400, android.graphics.Bitmap.Config.ARGB_8888).also { b ->
            android.graphics.Canvas(b).apply {
                drawColor(0xFFDEB887.toInt())
                drawRect(320f, 0f, 800f, 400f, android.graphics.Paint().apply { color = 0xFF8FBC8F.toInt() })
                drawRect(120f, 120f, 200f, 200f, android.graphics.Paint().apply { color = 0xFFCD853F.toInt() })
            }
        }
        val png = java.io.ByteArrayOutputStream().also { plan.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
        editor.task { editor.import(png, "旧宅一层") }
        see("让 AI 读图")
        ui.waitForIdle()
        shot("v12-import")
        tap("让 AI 读图")
        see("AI 整理好了草稿")
        see("已跳过：ZZ9")
        tap("知道了")
        // 沿 M 列左边画三段墙，再撤销一步
        find(hasContentDescription("地图画布")).drag(12f to 2.5f, 12f to 3.5f, 12f to 4.5f)
        tap("撤销")
        shot("v12-editor")
        tap("保存")
        wait("地图已展开") { board() != null }
        assertEquals(2, board()!!.tokens.size)
        assertEquals(200, board()!!.tiles.size)
        assertEquals(2, board()!!.map.edges.count { it.x == 12 && it.side == "w" })

        tap("放置棋子")
        type("名字", "食尸鬼")
        type("格子", "P5")
        tap("放置")
        wait("敌人棋子") { board()!!.tokens.any { it.name == "食尸鬼" && it.at == com.aicoc.core.Cell(15, 4) } }

        // 物件与明暗，看完就收起来，不影响后面的步骤
        tap("放置物件")
        type("物件名", "推车")
        type("物件状态", "翻倒")
        type("物件格子", "N5")
        pick("挡不挡", "挡路")
        type("照亮几格", "3")
        shot("v19-prop-edit")
        tap("保存")
        wait("物件已放置") { board()!!.tokens.any { it.prop == com.aicoc.core.MapProp(com.aicoc.core.PropBlock.Move, "翻倒") && it.light == 3 } }
        tap("全图变暗")
        wait("变暗") { board()!!.map.dark }
        fun choose(option: String) {
            find(hasContentDescription("选择棋子")).performClick()
            ui.waitForIdle()
            ui.onAllNodesWithText(option).onLast().performClick()
            ui.waitForIdle()
        }
        choose("推车 N5")
        see("推车：翻倒，挡路，照亮 3 格")
        shot("v19-dark")
        tap("修改物件")
        pick("挡不挡", "不挡")
        tap("保存")
        wait("物件已修改") { board()!!.tokens.any { it.prop?.block == com.aicoc.core.PropBlock.None && it.light == 3 } }
        tap("恢复明亮")
        wait("恢复明亮") { !board()!!.map.dark }
        choose("推车 N5")
        tap("移除棋子")
        wait("物件已移除") { board()!!.tokens.none { it.prop != null } }

        // 拖动角色；一次拖动只写一条事件
        val map = find(hasContentDescription("地图") and !hasClickAction())
        val start = at("p1")
        val before = store.log(gid).size
        map.drag(start.x + 0.5f to start.y + 0.5f, 5.5f to 7.5f, 6.5f to 8.5f)
        wait("棋子移动") { at("p1") == com.aicoc.core.Cell(6, 8) }
        assertEquals(before + 1, store.log(gid).size)
        shot("v12-kp")

        // 用坐标移动
        find(hasContentDescription("选择棋子")).performClick()
        ui.waitForIdle()
        ui.onAllNodesWithText("${gu.name} ${at("p2")}").onLast().performClick()
        tap("移到")
        type("目标格子", "B9")
        tap("确定")
        wait("按坐标移动") { at("p2") == com.aicoc.core.Cell(1, 8) }

        tap("范围")
        map.drag(6.5f to 8.5f)
        see("格：${shen.name}")
        shot("v12-area")
        tap("迷雾")
        map.drag(17.5f to 0.5f, 18.5f to 1.5f, 19.5f to 1.5f)
        wait("揭开迷雾") { board()!!.isExplored(com.aicoc.core.Cell(19, 0)) }
        assertFalse(board()!!.isExplored(com.aicoc.core.Cell(15, 4)))
        tap("返回")

        // 同一局由玩家来看
        store.save(store.game(gid)!!.let { g -> g.copy(seats = listOf(g.seats[0].copy(control = Control.Ai), g.seats[1].copy(control = Control.Local), g.seats[2])) })
        tap("地图测试")
        see("展开地图《旧宅一层》")
        tap("地图")
        val play = ViewModelProvider(ui.activity)[AppModel::class.java].stack.last() as PlayScreen
        val seen = play.view.state.board!!
        assertTrue(seen.tokens.none { it.name == "食尸鬼" } && "P5" !in seen.tiles && "T1" in seen.tiles)
        find(hasContentDescription("地图") and !hasClickAction()).drag(6.5f to 8.5f, 7.5f to 7.5f)
        wait("玩家拖动自己的棋子") { at("p1") == com.aicoc.core.Cell(7, 7) }
        tap("指一下")
        find(hasContentDescription("地图") and !hasClickAction()).drag(3.5f to 6.5f)
        shot("v12-player")
    }

    /** 0.13 桌面：随机表、进度钟、倒计时、投票、线索墙、安全牌和安全边界。 */
    @Test fun v13() {
        seed()
        val gid = "v13-desk"
        val shen = store.character("sample-shen")!!
        val gu = store.character("sample-gu")!!
        store.save(com.aicoc.core.data.Game(gid, "桌面测试", listOf(Seat(Seat.KP, "KP", Control.Local), Seat("p1", "甲", Control.Local, shen), Seat("p2", "乙", Control.Local, gu))))
        store.append(
            gid,
            listOf(
                MessageEvent(com.aicoc.core.Channel.Narration, "KP", "雨声盖过了脚步声。"), MessageEvent(com.aicoc.core.Channel.Npc, "老管家", "我整晚都没出门。"),
                com.aicoc.core.ClueEvent("c1", "带泥的鞋", "鞋底的泥还是湿的。"),
                com.aicoc.core.ClueEvent("c2", "半封信", "落款被撕掉了。", vis = com.aicoc.core.Visibility.Seats(listOf("p1"))),
            ),
            Seat.KP,
        )
        fun now() = com.aicoc.core.GameLog.replay(store.game(gid)!!.seats, store.log(gid))

        // 资料库里新建一张随机表；编号有误时留在编辑页
        tap("资料库")
        tap("随机表")
        see("还没有随机表")
        tap("载入示例")
        see("塔罗牌")
        shot("v13-tables")
        tap("新建随机表")
        type("随机表名称", "街头见闻")
        type("随机表内容", "1-3：雨\n5-6：晴")
        tap("保存")
        see("编号接不上")
        type("随机表内容", "1-3：雨\n4-5：阴\n6：晴")
        shot("v13-table")
        tap("保存")
        wait("随机表已保存") { store.tables().any { it.title == "街头见闻" && it.dice == "1D6" } }

        tap("跑团")
        tap("桌面测试")
        tap("桌面")
        tap("放到桌上")
        tap("街头见闻（1D6）")
        tap("扑克牌（牌堆，54 张）")
        tap("确定")
        tap("抽街头见闻")
        wait("抽表") { now().events.any { it is com.aicoc.core.DrawEvent } }
        tap("暗抽扑克牌")
        see("剩 53 / 54 张")
        assertEquals(com.aicoc.core.Visibility.Kp, now().events.last().vis)
        tap("洗牌扑克牌")
        see("剩 54 / 54 张")

        tap("新建进度钟")
        tap("新建")
        see("进度钟的名字应为")
        type("进度钟名称", "涨潮")
        tap("只有 KP 能看到")
        tap("新建")
        wait("进度钟") { now().clocks.size == 1 }
        tap("涨潮进一格")
        tap("涨潮进一格")
        wait("推进两格") { now().clocks[0].clock.filled == 2 }
        type("倒计时名称", "沙漏")
        tap("开始计时")
        see("沙漏")

        tap("发起投票")
        type("投票内容", "现在下地窖吗")
        type("投票选项", "下去\n等天亮")
        tap("开始")
        tap("${shen.name}投下去")
        see("已投 1/2 人")
        shot("v13-desk")
        tap("${gu.name}投等天亮")
        wait("人到齐就公布") { now().vote == null }
        tap("对话")
        see("下去 1 票、等天亮 1 票")
        see("沙漏")

        // 线索墙
        tap("线索墙")
        see("线索墙还是空的")
        for (x in listOf("线索 · 带泥的鞋", "线索 · 半封信", "人物 · 老管家")) {
            find(hasContentDescription("钉上线索墙")).performClick()
            ui.waitForIdle()
            ui.onAllNodesWithText(x).onLast().performClick()
            ui.waitForIdle()
        }
        wait("钉上三张") { now().pins.size == 3 }
        tap("写便签")
        type("便签内容", "他在撒谎，鞋上的泥就是证据")
        tap("钉上去")
        wait("便签") { now().pins.size == 4 }
        fun pin(title: String) = now().pins.map { it.pin!! }.first { it.title == title }

        // 画布上的位置：四张卡排成两列，居中显示时按同样的办法算
        fun SemanticsNodeInteraction.drag(from: Pair<Float, Float>, to: Pair<Float, Float>) = performTouchInput {
            val d = ui.density.density
            val pins = now().pins.map { it.pin!! }
            val left = pins.minOf { it.x } - 16f
            val top = pins.minOf { it.y } - 16f
            val w = pins.maxOf { it.x } + 190 + 16f - left
            val h = pins.maxOf { it.y } + 120 + 16f - top
            val k = minOf(width / w, height / h, 1.1f * d)
            fun spot(p: Pair<Float, Float>) = androidx.compose.ui.geometry.Offset(width / 2f + (p.first - left - w / 2) * k, height / 2f + (p.second - top - h / 2) * k)
            down(spot(from))
            for (n in 1..6) {
                advanceEventTime(16)
                moveTo(spot(from.first + (to.first - from.first) * n / 6 to from.second + (to.second - from.second) * n / 6))
            }
            up()
        }.also { ui.waitForIdle() }
        val wall = find(hasContentDescription("线索墙画布"))
        val shoe = pin("带泥的鞋")
        val butler = pin("老管家")
        tap("连线")
        wall.drag(shoe.x + 95f to shoe.y + 60f, butler.x + 95f to butler.y + 60f)
        type("推理", "泥是他带进来的")
        tap("连起来")
        wait("连线") { now().links.singleOrNull()?.link?.text == "泥是他带进来的" }
        tap("移动")
        val before = store.log(gid).size
        wall.drag(butler.x + 95f to butler.y + 60f, butler.x + 125f to butler.y + 90f)
        wait("拖动卡片") { pin("老管家").let { it.x == butler.x + 30 && it.y == butler.y + 30 } }
        assertEquals("一次拖动只写一条", before + 1, store.log(gid).size)
        shot("v13-wall")

        // 安全牌：暂停后要有人点继续
        tap("对话")
        tap("安全牌")
        shot("v13-safety")
        tap("暂停")
        see("有人按了“暂停”")
        assertEquals(com.aicoc.core.Desk.ANYONE, now().events.last().by)
        shot("v13-paused")
        tap("继续")
        wait("继续") { !now().paused }

        // 共同回忆
        tap("记事")
        see("还没有值得记住的事")
        tap("记一条")
        pick("回忆类型", "玩笑")
        type("回忆内容", "推车会自己走")
        shot("v17-memory-edit")
        tap("保存")
        see("在场：")
        tap("了结")
        see("已了结")
        shot("v17-memory")
        assertEquals(com.aicoc.core.Visibility.Seats(listOf("p1", "p2")), now().memories.single().vis)
        tap("看原文")
        see("我整晚都没出门")
        shot("v17-jump")
        tap("回到最新")
        find(hasText("记住了　[玩笑，已了结] 推车会自己走"))
        tap("记事")
        tap("记一条")
        pick("回忆类型", "目标")
        type("回忆内容", "查清送药推车")
        type("期限", "周五天亮前")
        tap("保存")
        see("期限：周五天亮前")
        see("目标与传闻")
        find(hasText("共同回忆"))
        shot("v18-journal")

        // 幕后：后果与口碑。编辑完回到列表
        tap("更多")
        tap("幕后")
        see("还没有记下什么后果")
        tap("添加后果")
        type("玩家做了什么", "烧掉账本")
        type("之后会怎样", "沈医生拒绝再看诊")
        pick("什么时候", "到某个地点时")
        tap("保存")
        see("请写明到哪个地点时兑现")
        type("兑现地点", "诊所")
        shot("v18-consequence")
        tap("保存")
        see("烧掉账本 → 沈医生拒绝再看诊（到诊所时）")
        tap("改变态度")
        type("人物或势力", "沈医生")
        pick("态度变化", "差一些")
        type("因为什么", "账本烧了")
        type("对方怎么知道的", "闻到烟味")
        tap("玩家看得出来（原因也会显示）")
        tap("保存")
        see("沈医生：戒备，因为账本烧了（闻到烟味）")
        shot("v18-backstage")
        assertTrue(store.log(gid).filterIsInstance<com.aicoc.core.ConsequenceEvent>().all { it.vis == com.aicoc.core.Visibility.Kp })
        tap("已兑现")
        wait("兑现") { now().consequences.single().item.done }
        tap("返回")
        find(hasText("看得出的态度"))
        find(hasText("沈医生：戒备，因为账本烧了（闻到烟味）"))
        tap("对话")
        find(hasText("沈医生对你们的态度：戒备"))
        assertEquals("后果不在对话里显示", 0, count(hasText("沈医生拒绝再看诊", substring = true)))

        // 裁定与桌规
        tap("主持")
        tap("裁定")
        type("玩家想做什么", "躲进送药推车混进去")
        type("技能或属性", "潜行")
        type("能预见的代价（玩家可见）", "被护工撞见会挨盘问")
        type("失败的后果（只有你看到）", "推车被拉去锅炉房")
        shot("v15-form")
        tap("说给玩家听")
        tap("对话")
        see("可能的代价：被护工撞见会挨盘问")
        see("失败的后果：推车被拉去锅炉房")
        assertEquals(com.aicoc.core.Visibility.Kp, store.log(gid).filterIsInstance<com.aicoc.core.RulingNoteEvent>().single().vis)
        shot("v15-ruling")
        tap("不做了")
        wait("放弃") { now().rulings.isEmpty() }
        tap("记成桌规")
        see("以后遇到同类情况都照这条处理")
        type("桌规内容", "推车里只能藏一个人")
        tap("保存")
        wait("桌规已保存") { now().houseRules.size == 1 }
        tap("桌面")
        tap("添加桌规")
        type("桌规内容", "先说清楚再掷")
        tap("保存")
        wait("又记一条") { now().houseRules.size == 2 }
        shot("v15-rule")
        tap("删掉桌规：先说清楚再掷")
        wait("删掉") { now().houseRules.size == 1 }

        // 没有地图时的物件、互相配合，以及不打也能结束战斗
        tap("添加物件")
        type("物件名", "电闸")
        type("物件状态", "拉下")
        tap("玩家还没发现")
        tap("保存")
        see("电闸：拉下（玩家还没发现）")
        tap("修改电闸")
        type("物件状态", "已损坏")
        tap("保存")
        wait("改了样子，仍然没被发现") { now().props.single().let { it.prop.state == "已损坏" && it.vis == com.aicoc.core.Visibility.Kp } }
        see("电闸：已损坏（玩家还没发现）")
        shot("v19-props")
        tap("移除电闸")
        wait("物件已移除") { now().props.isEmpty() }
        tap("主持")
        tap("配合")
        type("怎么帮", "托着梯子")
        shot("v19-assist")
        tap("记下配合")
        wait("配合已记下") { now().boosts.values.single().let { it.from == "p1" && it.seatId == "p2" } }
        tap("开始战斗")
        type("敌人与敏捷 [生命] [护甲]", "护工 40 9")
        ui.onAllNodes(hasText("开始战斗") and hasClickAction()).onLast().performClick()
        wait("开战") { now().combat != null }
        find(hasContentDescription("结束战斗"))
        shot("v19-outcome")
        find(hasContentDescription("结束战斗")).performClick()
        ui.waitForIdle()
        ui.onAllNodesWithText("撤离").onLast().performClick()
        wait("撤离") { now().combat == null }
        tap("对话")
        see("战斗结束：成功撤离")
        see("${shen.name}为${gu.name}帮忙：托着梯子（下一次检定奖励骰 +1）")

        // 公开的钟改成只给 KP
        tap("桌面")
        tap("修改涨潮")
        tap("只有 KP 能看到")
        type("每换一次场景自动推进", "2")
        shot("v18-clock")
        tap("保存")
        see("每换场景 +2")
        wait("只给 KP") { now().clocks.single().vis == com.aicoc.core.Visibility.Kp }

        tap("更多")
        tap("本局设置")
        pick("AI 队友说话", "被叫到才开口")
        shot("v14-settings")
        type("加入者的行动灵感次数", "3")
        type("不出现的内容", "虐待动物")
        shot("v13-limits")
        tap("保存")
        wait("安全边界") { store.game(gid)!!.let { it.lines == "虐待动物" && it.tableIds?.size == 2 } }
        assertEquals(Pace(mates = PaceMates.Quiet), store.game(gid)!!.pace)
        assertEquals(3, store.game(gid)!!.guestIdeas)
        tap("返回")

        // 换成玩家来看：看不到只给 KP 的钟和随机表的内容
        store.save(store.game(gid)!!.let { g -> g.copy(seats = listOf(g.seats[0].copy(control = Control.Ai), g.seats[1], g.seats[2].copy(control = Control.Ai))) })
        tap("桌面测试")
        tap("桌面")
        see("用几格进度表示")
        assertEquals(0, count(hasText("暗抽")))
        shot("v13-player")
        tap("返回")

        // 角色编辑里的“立场”
        tap("角色卡")
        tap(shen.name)
        type("底线", "不伤害病人")
        shot("v17-persona")
        tap("保存")
        wait("立场已保存") { store.character(shen.id)?.persona == com.aicoc.core.Persona(line = "不伤害病人") }
    }

    /** 0.14 插话：等掷骰时喊停、打断叙述、收回，以及真人主持时的示意。 */
    @Test fun v14() {
        seed()
        val gid = "v14-hold"
        val shen = store.character("sample-shen")!!
        fun table(kp: Control) = com.aicoc.core.data.Game(gid, "插话测试", listOf(Seat(Seat.KP, "KP", kp), Seat("p1", "甲", Control.Local, shen)))
        store.save(table(Control.Ai))
        store.append(gid, listOf(MessageEvent(com.aicoc.core.Channel.Narration, "KP", "栈桥上只剩一盏灯。")), Seat.KP)
        fun texts() = store.log(gid).filterIsInstance<MessageEvent>().map { it.text }
        fun held() = count(hasText("没事，继续") and hasClickAction()) > 0

        tap("插话测试")
        see("栈桥上只剩一盏灯")
        assertEquals(0, count(hasText("我说完了")) + count(hasText("等等")) + count(hasText("我要插话")))

        // 等掷骰时喊停：生成中也能发送，这一骰做完，后面的理智检定不再发生
        kpTurns = 1
        type("输入内容", "我检查码头的木板")
        tap("发送")
        wait("等待掷骰") { count(hasText("掷骰") and hasClickAction()) > 0 }
        shot("v14-busy")
        tap("等等")
        see("主持人正在停下")
        type("输入内容", "先别碰那块木板")
        shot("v14-stopping")
        tap("发送")
        wait("生成中发出") { "先别碰那块木板" in texts() }
        assertTrue(count(hasText("停止")) > 0)
        while ("雾更浓了。" !in texts()) {
            for (x in listOf("掷骰", "接受失败")) if (count(hasText(x) and hasClickAction()) > 0) tap(x)
            ui.waitForIdle()
            Thread.sleep(20)
        }
        wait("放下") { !held() && count(hasText("停止")) == 0 }
        assertEquals(1, store.log(gid).filterIsInstance<CheckEvent>().distinctBy { it.checkId }.size)
        assertEquals(0, store.log(gid).count { it is com.aicoc.core.SanEvent })

        // 打断叙述，说完后接着讲
        type("输入内容", "我慢慢讲起那晚的事")
        tap("发送")
        see("潮水一层一层退下去")
        tap("等等")
        see("主持人停下来了，请说")
        shot("v14-held")
        val cut = texts().last()
        assertTrue(cut.startsWith("潮水") && cut.length < 600)
        type("输入内容", "等一下，我听见了脚步声")
        tap("发送")
        wait("从插话处接着讲") { texts().count { it == "雾更浓了。" } == 2 && count(hasText("停止")) == 0 }
        assertFalse(held())
        tap("返回")

        // 裁定：问完就停，照做后才掷骰，结果附给主持人
        kpTurns = 2
        tap("插话测试")
        type("输入内容", "我躲进推车")
        tap("发送")
        see("检定：侦查（困难）")
        wait("停下等决定") { count(hasText("停止")) == 0 }
        assertEquals(1, store.log(gid).filterIsInstance<CheckEvent>().distinctBy { it.checkId }.size)
        assertEquals(0, count(hasText("锅炉房", substring = true)))
        shot("v15-offer")
        tap("照做")
        while (texts().count { it == "雾更浓了。" } < 3) {
            for (x in listOf("掷骰", "接受失败")) if (count(hasText(x) and hasClickAction()) > 0) tap(x)
            ui.waitForIdle()
            Thread.sleep(20)
        }
        assertEquals(2, store.log(gid).filterIsInstance<CheckEvent>().distinctBy { it.checkId }.size)
        assertTrue("推车被拉去锅炉房" in app.mock.requests.last().body)
        find(hasText("记成桌规"))
        shot("v15-answered")
        tap("返回")

        // 找 AI 同伴聊聊：按角色回答，不推进剧情；结团时连同回忆存进战役
        val gu = store.character("sample-gu")!!
        store.save(table(Control.Ai).let { it.copy(seats = it.seats + Seat("p2", "AI", Control.Ai, gu)) })
        tap("插话测试")
        val turns = kpTurns
        tap("找${gu.name}聊聊")
        see("想私下说，请用“递纸条”")
        tap("说出口")
        see("先写下想说的话")
        type("想说的话", "你一直在摸口袋，丢了什么？")
        shot("v17-talk")
        tap("说出口")
        wait("同伴回答") { store.log(gid).any { it is MessageEvent && it.by == "p2" } && count(hasText("停止")) == 0 }
        assertEquals("不推进剧情", turns, kpTurns)
        shot("v17-party")
        tap("记事")
        tap("记一条")
        type("回忆内容", "答应替对方找回怀表")
        tap("保存")
        see("答应替对方找回怀表")
        // 玩家打开“幕后”前先提示剧透
        tap("更多")
        tap("幕后")
        see("可能剧透之后的发展")
        tap("取消")
        assertEquals(0, count(hasText("只有 KP 知道。AI 主持会自己记，你可以改正。")))
        tap("结团")
        tap("AI 写结局回访")
        see("你们没有躲进推车，诊所的门还开着。")
        find(hasText("目标、传闻和共同回忆 1 条会一并保存", substring = true))
        shot("v17-end")
        tap("保存到战役")
        wait("回忆存进战役") { store.campaigns().singleOrNull()?.memories?.singleOrNull()?.text == "答应替对方找回怀表" }
        tap("保存到战役")
        wait("再存一次只替换") { store.campaigns().single().endings?.singleOrNull()?.let { it.title == "插话测试" && it.text == "你们没有躲进推车，诊所的门还开着。" } == true }
        tap("返回")
        tap("返回")
        // 在战役页修改保存，不会丢掉回忆和结局
        val kept = store.campaigns().single()
        tap("战役")
        see("共同回忆 1 条")
        tap("编辑")
        type("已知事实（每行一条）", "诊所半夜送药")
        tap("保存")
        wait("战役已修改") { store.campaigns().single().let { it.facts == listOf("诊所半夜送药") && it.memories == kept.memories && it.endings == kept.endings } }
        tap("返回")

        // 真人主持时只是示意，可以收回
        store.save(table(Control.Local))
        tap("插话测试")
        find(hasContentDescription("发言角色")).performClick()
        ui.waitForIdle()
        ui.onAllNodesWithText(shen.name).onLast().performClick()
        ui.waitForIdle()
        tap("我要插话")
        see("已经向 KP 示意")
        tap("没事，继续")
        wait("收回") { !held() }
        find(hasText("我要插话"))
    }

    /** 0.9 一起玩：手机当房主、二维码、我说完了、旁观界面、外部文件打开/分享导入。 */
    @Test fun v09() {
        seed()
        val shen = store.characters().first { it.name == "沈砚秋" }
        val gu = store.characters().first { it.name == "顾长风" }
        val gid = "v09-multi"
        store.save(
            com.aicoc.core.data.Game(
                gid, "联机准备测试",
                listOf(
                    Seat(Seat.KP, "KP", Control.Ai),
                    Seat("p1", "甲", Control.Local, shen),
                    Seat("p2", "乙", Control.Local, gu),
                ),
            ),
        )
        store.append(gid, listOf(MessageEvent(com.aicoc.core.Channel.Narration, "KP", "大厅里点着一盏昏黄的煤油灯。")), Seat.KP)

        tap("跑团")
        tap("联机准备测试")
        see("我说完了")
        see("0/2")
        see("KP 继续（跳过等待）")
        tap("我说完了")
        see("已说完 ✓")
        see("1/2")
        shot("v09-ready")
        tap("还要补充")
        see("0/2")
        see("等我补充 ✓")
        tap("这轮让过")
        see("已让过 ✓")
        see("1/2")
        tap("请人发言")
        see("请主持人问问谁")
        shot("v14-invite")
        ui.onAllNodesWithText(gu.name).onLast().performClick()
        see("已经告诉主持人")
        tap("KP 继续（跳过等待）")
        wait("推进并清空准备") { count(hasText("0/2")) > 0 }
        app.mock.requests.last().body.let {
            assertTrue("${shen.name}这轮选择让过" in it)
            assertTrue("让${gu.name}参与进来" in it)
        }

        // 递纸条、共用屏幕与分头行动
        fun now() = com.aicoc.core.GameLog.replay(store.game(gid)!!.seats, store.log(gid))
        tap("递纸条")
        see("只有选中的人和 KP 能看到")
        ui.onAllNodesWithText(gu.name).onLast().performClick()
        shot("v16-note")
        tap("确定")
        see("悄悄告诉 ${gu.name} ✓")
        type("输入内容", "NOTE_账本在我这里")
        tap("发送")
        wait("纸条已记录") { now().events.any { it is MessageEvent && it.text.startsWith("NOTE_") && it.vis == com.aicoc.core.Visibility.Seats(listOf("p1", "p2")) } }
        tap("悄悄告诉 ${gu.name} ✓")
        ui.onAllNodesWithText(gu.name).onLast().performClick()
        tap("确定")
        find(hasText("递纸条"))
        tap("桌面")
        tap("分组")
        type("第 1 组的名字", "诊所组")
        type("第 2 组的名字", "后门组")
        find(hasText("${gu.name}在哪组"))
        shot("v16-split")
        tap("分组")
        see("镜头在诊所组。这里发生的事另一边看不到。")
        store.append(
            gid,
            listOf(
                com.aicoc.core.SceneEvent("SECRET_后巷", "", vis = com.aicoc.core.Visibility.Seats(listOf("p2"))),
                MessageEvent(com.aicoc.core.Channel.Narration, "KP", "SECRET_后巷里有人抽烟。", com.aicoc.core.Visibility.Seats(listOf("p2"))),
                com.aicoc.core.ClueEvent("c9", "SECRET_烟头", "还热着。", vis = com.aicoc.core.Visibility.Seats(listOf("p2"))),
            ),
            Seat.KP,
        )
        val only = com.aicoc.core.Visibility.Seats(listOf("p2"))
        store.append(
            gid,
            listOf(
                com.aicoc.core.WallEvent(com.aicoc.core.WallPin("w1", com.aicoc.core.PinKind.Note, "SECRET_便签", 20, 20), vis = only),
                com.aicoc.core.WallEvent(com.aicoc.core.WallPin("w2", com.aicoc.core.PinKind.Note, "公开的便签", 240, 20)),
                com.aicoc.core.ClueEvent("c8", "公开的线索", "谁都看得到。"),
                com.aicoc.core.PropEvent(com.aicoc.core.SceneProp("o1", "SECRET_木箱", "SECRET_后巷", "撬开了"), vis = only),
            ),
            Seat.KP,
        )
        tap("返回")
        tap("联机准备测试")
        see("有一条只给 ${gu.name} 的内容")
        fun secrets() = count(hasText("SECRET_", substring = true))
        assertEquals("共用屏幕时遮住私密内容，标题栏也不露出", 0, secrets())
        tap("线索")
        see("有一条私人线索，请在对话中由本人查看。")
        tap("人物地点")
        see("自动从可见记录整理")
        assertEquals("线索和地点的名字也不露出", 0, secrets())
        tap("线索墙")
        find(hasContentDescription("钉上线索墙")).performClick()
        see("线索 · 公开的线索")
        assertEquals("选择列表里没有私人的线索和地点", 0, secrets())
        ui.onAllNodesWithText("线索 · 公开的线索").onLast().performClick()
        wait("钉上公开的线索") { now().pins.size == 3 }
        find(hasContentDescription("选择卡片")).performClick()
        see("便签 · 私人内容")
        assertEquals("卡片列表里没有私人标题", 0, secrets())
        ui.onAllNodesWithText("便签 · 公开的便签").onLast().performClick()
        ui.waitForIdle()
        shot("v19-wall-shared")
        tap("桌面")
        see("进度钟")
        assertEquals("私人的物件不露出", 0, secrets())
        tap("对话")
        fun reader(name: String) {
            find(hasContentDescription("现在谁在看屏幕")).performClick()
            ui.waitForIdle()
            ui.onAllNodesWithText(name).onLast().performClick()
            ui.waitForIdle()
        }
        reader(gu.name)
        see("SECRET_后巷里有人抽烟。")
        shot("v16-reader")
        find(hasText("SECRET_后巷里有人抽烟。")).performTouchInput { longClick() }
        tap("告诉大家")
        see("身边的人会看到这条内容，说出去就收不回来了。")
        ui.onAllNodesWithText("告诉大家").onLast().performClick()
        wait("转述") { now().events.any { it is MessageEvent && it.by == "p2" && "把这件事告诉了大家" in it.text } }
        reader("大家一起看")
        wait("换回大家一起看") { secrets() == 0 }
        tap("桌面")
        tap("切到后门组")
        see("镜头在后门组。这里发生的事另一边看不到。")
        shot("v16-desk")
        tap("会合")
        wait("会合") { now().split == null }
        tap("更多")
        tap("公共桌面")
        see("煤油灯")
        assertEquals("公共桌面只有公开内容", 0, secrets() + count(hasText("NOTE_", substring = true)))
        shot("v16-public")
        tap("返回")
        tap("对话")

        // 手机当房主开房与二维码
        find(hasContentDescription("开房")).performClick()
        see("打开房间")
        tap("打开房间")
        see("房间码：")
        shot("v09-host-room")
        tap("添加空位")
        wait("添加空位完成") { count(hasText("空位", substring = true)) > 0 }
        tap("关闭房间")
        see("打开房间")
        tap("返回")
        tap("返回")

        // 旁观界面（MockWebServer）
        lateinit var hostWs: WebSocket
        val got = CopyOnWriteArrayList<GuestMsg>()
        fun send(m: HostMsg) = hostWs.send(json.encodeToString<HostMsg>(m))
        val server = MockWebServer()
        server.enqueue(MockResponse.Builder().webSocketUpgrade(object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                hostWs = webSocket
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                got += json.decodeFromString<GuestMsg>(text)
            }
        }).build())
        server.start()
        try {
            tap("加入房间")
            type("房间地址", "127.0.0.1:${server.port}")
            type("房间码", "123456")
            type("你的称呼", "看客")
            tap("加入")
            wait("收到加入请求") { got.isNotEmpty() }
            send(WaitMsg)
            send(LobbyMsg("灯塔夜谈", listOf(OpenSeat("p2", "空位 2"))))
            see("旁观（不占座位）")
            tap("旁观（不占座位）")
            wait("收到旁观消息") { got.any { it is com.aicoc.core.net.SpectateMsg } }
            send(
                WelcomeMsg(
                    "灯塔夜谈", Seat.SPECTATOR, "SPEC-TOK",
                    listOf(Seat(Seat.KP, "KP", Control.Ai), Seat("p1", "甲", Control.Remote, shen)),
                    0, listOf(MessageEvent(com.aicoc.core.Channel.Narration, "KP", "远海传来低沉的钟声。").stamped("e1", 1, 1L, Seat.KP, com.aicoc.core.Visibility.Public)), false,
                ),
            )
            see("旁观中（仅看公开内容，不能操作）")
            see("远海传来低沉的钟声")
            assertEquals(0, count(hasContentDescription("输入内容")))
            shot("v09-spectator")
            tap("返回")
        } finally {
            server.close()
        }

        // 模拟微信、QQ 打开文件：.st 角色卡与备份压缩包
        val model = androidx.lifecycle.ViewModelProvider(ui.activity)[AppModel::class.java]
        val stBytes = ".st 林墨 力量60 体质55 体型60 敏捷50 外貌45 智力70 意志65 教育75 侦查60 聆听55".toByteArray()
        ui.runOnIdle { model.stack.last().task { model.importIncoming("drop-card.st", stBytes) } }
        see("核对角色卡")
        tap("返回")
        tap("离开")

        val backupBytes = com.aicoc.core.data.Backup.export(store)
        ui.runOnIdle { model.stack.last().task { model.importIncoming("drop-backup.zip", backupBytes) } }
        see("导入备份？")
        tap("导入")
        see("导入完成")
    }

    @Test fun v20AndV21JourneyAndSound() {
        seed()
        val card = store.characters().first()
        val g = com.aicoc.core.data.Game("j20", "雨夜行程", listOf(Seat(Seat.KP, "KP", Control.Local), Seat("p1", "林默", character = card)))
        store.save(g)
        tap("设置")
        find(hasText("声音"))
        see("朗读主持人和 AI 角色的话")
        find(hasText("减弱动效"))
        shot("v21-settings-sound")
        tap("跑团")
        tap("雨夜行程")
        tap("行程")
        see("第 1 天清晨")
        tap("添加地点")
        type("名字", "诊所")
        tap("保存")
        see("诊所")
        tap("过 1 天")
        see("第 2 天清晨")
        tap("新建")
        type("名字", "阁楼")
        tap("保存")
        see("阁楼")
        shot("v20-journey")
        tap("桌面")
        find(hasText("环境声"))
        shot("v21-desk-sound")
    }
}
