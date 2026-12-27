package com.aicoc.app

import android.app.Application
import android.text.format.DateFormat
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import com.aicoc.core.CocException
import com.aicoc.core.Dice
import com.aicoc.core.GameData
import com.aicoc.core.data.AutoBackup
import com.aicoc.core.data.Backup
import com.aicoc.core.data.BackupFile
import com.aicoc.core.llm.Effort
import com.aicoc.core.llm.LlmProfile
import com.aicoc.core.llm.Preset
import com.aicoc.core.llm.ProviderKind
import com.aicoc.core.llm.Thinking
import com.aicoc.core.llm.ThinkingMode
import com.aicoc.core.llm.ToolMode
import com.aicoc.core.newId
import com.aicoc.core.play.Prefs
import com.aicoc.core.play.ThemeMode
import com.aicoc.core.play.ThemeName
import java.util.Locale

class SettingsScreen(app: AppModel) : Screen(app) {
    override val title = "设置"
    override val root = Root.Settings
    private val profiles by stored { it.profiles() }
    private val about = GameData.text("about.txt").trim()

    private fun set(p: Prefs) = task { services.setPrefs(p) }

    private val context get() = app.getApplication<Application>()
    private var fonts by mutableStateOf<List<Option>>(emptyList())

    init {
        task { fonts = io { Fonts.imported(context) } }
        task { autos = io { AutoBackup.list(app.backups) } }
    }

    private var autos by mutableStateOf<List<BackupFile>>(emptyList())

    private suspend fun restore() {
        val all = io { AutoBackup.list(app.backups) }
        autos = all
        if (all.isEmpty()) throw CocException("还没有自动备份。有角色卡或存档后，每天第一次打开软件时会保存一份")
        var day by mutableStateOf(all[0].day)
        var changed by mutableStateOf(false)
        val ok = app.confirm("从自动备份恢复", "把备份里有、现在没有的角色卡、资料、存档和接口加回来。现有内容不会被覆盖。", "恢复") {
            // 展开式下拉框放在对话框里会不停重排，这里用小型的
            Text("用哪一天的备份")
            ChipPick("备份日期", all.map { it.day to "${it.label}　${if (it.size < 1048576) "${maxOf(1, it.size / 1024)} KB" else "%.1f MB".format(Locale.ROOT, it.size / 1048576.0)}" }, day) { day = it }
            CheckRow("现在还在、但内容变过的，也另存一份旧版本", changed) { changed = it }
        }
        if (!ok) return
        val r = io { AutoBackup.restore(store, services.secrets, all.first { it.day == day }.file, changed) }
        app.say(if (r.added + r.copied == 0) "备份里的内容现在都有，不需要恢复" else "恢复完成：找回 ${r.added}${if (r.copied > 0) "，另存旧版本 ${r.copied}" else ""}")
    }

    @Composable
    private fun FontPanel(p: Prefs) = Panel("字体") {
        val all = Fonts.system + fonts
        Pick("界面字体", listOf("" to "跟随主题") + all, p.uiFont) { set(p.copy(uiFont = it)) }
        Pick("内容字体", listOf("" to "与界面字体相同") + all, p.textFont) { set(p.copy(textFont = it)) }
        Muted("内容字体用于叙述、对白、线索、背景故事，以及模组和规则书正文。")
        Note {
            Muted("内容预览")
            Rich("雾漫过栈桥，远处的灯塔亮了一下。Aa 0123\n“谁在那里？”**没有人回答。**")
        }
        Btn("导入字体文件", icon = Icons.Import, busy = "正在导入…") {
            val file = app.pickFiles().firstOrNull() ?: return@Btn
            val id = io { Fonts.add(context, file.name, file.data) }
            fonts = io { Fonts.imported(context) }
            app.say("已导入“${fonts.find { it.first == id }?.second}”，可以在上面选用")
        }
        for ((id, name) in fonts) Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            val family = remember(id) { Fonts.family(context, id) }
            Text(name, Modifier.weight(1f), fontFamily = family)
            Btn("删除", Look.Text) {
                if (!app.confirm("删除字体“$name”？", "正在使用它的地方会恢复默认字体。", "删除", true)) return@Btn
                val now = services.prefs.value
                services.setPrefs(now.copy(uiFont = now.uiFont.takeIf { it != id }.orEmpty(), textFont = now.textFont.takeIf { it != id }.orEmpty()))
                io { Fonts.remove(context, id) }
                fonts = io { Fonts.imported(context) }
            }
        }
        Muted("支持 ttf、otf 和 ttc。导入的字体只保存在本软件里，不会放进备份。")
    }

    @Composable
    override fun Content(pad: PaddingValues) {
        val all = profiles ?: return
        val p by services.prefs.collectAsState()
        Body(pad) {
            item("llm") { Profiles(all, p) }
            item("look") {
                Panel("外观") {
                    Segments(ThemeName.entries.zip(listOf("1920s 档案", "暗黑克苏鲁", "简洁")) { a, b -> a.name to b }, p.theme.name) { set(p.copy(theme = ThemeName.valueOf(it))) }
                    Muted(when (p.theme) {
                        ThemeName.Archive -> "旧纸、卷宗与印章。"
                        ThemeName.Mythos -> "深海墨绿，始终为深色。"
                        ThemeName.Plain -> "标准 Material 3 外观，配色跟随系统壁纸。"
                    })
                    if (p.theme != ThemeName.Mythos) Segments(ThemeMode.entries.zip(listOf("跟随系统", "浅色", "深色")) { a, b -> a.name to b }, p.mode.name) { set(p.copy(mode = ThemeMode.valueOf(it))) }
                    Strong("界面大小")
                    val sizes = listOf(0.9 to "小", 1.0 to "标准", 1.15 to "大", 1.3 to "特大")
                    Segments(sizes.map { it.first.toString() to it.second }, p.scale.toString()) { set(p.copy(scale = it.toDouble())) }
                }
            }
            item("fonts") { FontPanel(p) }
            item("habit") {
                Panel("跑团习惯") {
                    SwitchRow("检定时由我亲自掷骰", "关闭后自动掷出，失败时也不再询问是否花费幸运。", p.manualRoll) { set(p.copy(manualRoll = it)) }
                    SwitchRow("AI 队友自动跟着行动", "AI 主持时，你发言后，被叫到名字的队友会先回应；没叫到谁时，最多一两名队友开口，也可能谁都不说。话多话少可以在每局的“节奏”里选。", p.autoMates) { set(p.copy(autoMates = it)) }
                }
            }
            item("sound") { SoundPanel(p) }
            item("backup") {
                Panel("备份") {
                    Text("把角色卡、资料和全部存档打包成一个文件，可以在电脑或另一台手机上导入。API 密钥不会导出。")
                    Buttons {
                        Btn("导出全部", icon = Icons.Export, busy = "正在打包…") {
                            val data = io { Backup.export(store) }
                            if (app.saveFile("D101备份-${DateFormat.format("yyyy-MM-dd", System.currentTimeMillis())}.zip", data)) app.say("备份已导出")
                        }
                        Btn("导入备份", icon = Icons.Import, busy = "正在导入…") {
                            val file = app.pickFiles().firstOrNull() ?: return@Btn
                            val r = io { Backup.import(store, file.data) }
                            app.say("导入完成：新增 ${r.added}，相同跳过 ${r.skipped}${if (r.copied > 0) "，内容不同另存副本 ${r.copied}" else ""}")
                        }
                    }
                    Muted("导入不会覆盖现有内容。卸载软件会删除手机上的全部数据，请先导出备份。")
                    Strong("自动备份")
                    Muted("每天第一次打开软件时保存一份，留最近 ${AutoBackup.KEEP} 份。${autos.firstOrNull()?.let { "最近一份：${it.label}。" } ?: "还没有自动备份。"}自动备份也在手机里，卸载时会一起删除。")
                    Btn("从自动备份恢复", icon = Icons.Import) { restore() }
                }
            }
            item("update") { UpdatePanel(p.autoUpdate) { set(p.copy(autoUpdate = it)) } }
            item("about") { Panel("规则与版权") { Muted(about) } }
        }
    }

    @Composable
    private fun SoundPanel(p: Prefs) = Panel("声音") {
        fun update(next: Prefs) {
            set(next)
            Ambient.setVolume(next.soundVolume)
            if (!next.read) Voice.stop()
        }
        SwitchRow("朗读主持人和 AI 角色的话", "用系统自带的语音，只读所有人都看得到的内容，私密内容和暗骰不会读出来。文字始终照常显示。", p.read) { update(p.copy(read = it)) }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text("语速（-5 到 5）", Modifier.weight(1f))
            NumBox("朗读语速", p.readRate, Modifier.fillMaxWidth(0.35f), -5..5) { update(p.copy(readRate = it)) }
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text("朗读音量", Modifier.weight(1f))
            NumBox("朗读音量", p.readVolume, Modifier.fillMaxWidth(0.35f), 0..100) { update(p.copy(readVolume = it)) }
        }
        Buttons {
            Btn("试听", icon = Icons.VolumeUp) {
                Voice.init(context, services)
                Voice.stop()
                Voice.say(com.aicoc.core.SpeechLine(com.aicoc.core.Seat.KP, "雨声盖住了轮子的响动。"))
                Voice.say(com.aicoc.core.SpeechLine("npc:沈医生", "这么晚了，你们找谁？"))
            }
            Btn("停下", Look.Text) { Voice.stop() }
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text("环境声音量", Modifier.weight(1f))
            NumBox("环境声音量", p.soundVolume, Modifier.fillMaxWidth(0.35f), 0..100) { update(p.copy(soundVolume = it)) }
        }
        Muted("在跑团页的“桌面”栏里添加和播放环境声。")
        SwitchRow("减弱动效", "掷骰直接显示结果，不再滚动数字。", p.calm) { update(p.copy(calm = it)) }
    }

    @Composable
    private fun Profiles(all: List<LlmProfile>, p: Prefs) = Panel("LLM 接口", right = { PlainBtn("添加", Look.Primary, icon = Icons.Add) { app.open(ProfileScreen(app, null)) } }) {
        if (all.isEmpty()) Muted("还没有接口。添加后才能使用 AI 主持、AI 队友和 AI 车卡。")
        for (x in all) Tile {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Strong(x.name)
                    Muted(x.model)
                }
                IconBtn(Icons.Edit, "编辑${x.name}") { app.open(ProfileScreen(app, x)) }
                IconBtn(Icons.Delete, "删除${x.name}") {
                    task {
                        if (app.confirm("删除接口“${x.name}”？", "保存的密钥会一并删除。", "删除", true)) io {
                            services.secrets.delete(x.secretId)
                            store.deleteProfile(x.id)
                        }
                    }
                }
            }
        }
        if (all.size > 1) for ((key, label, none) in listOf(
            Triple("kp", "KP 与助理使用", "第一个接口"),
            Triple("player", "AI 调查员使用", "与 KP 相同"),
            Triple("summary", "前情摘要使用", "与 KP 相同"),
            Triple("vision", "读地图图片使用", "与 KP 相同"),
            Triple("fallback", "备用接口", "不启用"),
        ))
            Pick(label, listOf("" to none) + all.map { it.id to it.name }, p.models[key].orEmpty()) { set(p.copy(models = if (it.isEmpty()) p.models - key else p.models + (key to it))) }
    }
}

class ProfileScreen(app: AppModel, private val initial: LlmProfile?) : Screen(app) {
    override val title = if (initial == null) "添加接口" else "编辑接口"
    private val start = initial ?: LlmProfile(newId())
    private var p by mutableStateOf(start)
    private var secret by mutableStateOf("")
    private var temperature by mutableStateOf(start.temperature?.toString().orEmpty())
    private var priceIn by mutableStateOf(start.priceInput?.toString().orEmpty())
    private var priceCache by mutableStateOf(start.priceCache?.toString().orEmpty())
    private var priceOut by mutableStateOf(start.priceOutput?.toString().orEmpty())
    private var priceUnit by mutableStateOf(start.priceUnit)
    private var models by mutableStateOf<List<String>>(emptyList())
    private var result by mutableStateOf("")
    private var saved = false

    override suspend fun canLeave() = saved || (p.copy(hasKey = start.hasKey) == start && secret.isEmpty()) || app.confirm("放弃未保存的修改？", ok = "放弃", danger = true)

    override fun closed() {
        // 新建后放弃时，不留下孤立的密钥
        if (initial == null && !saved) services.secrets.delete(p.secretId)
    }

    /** 测试前要先把密钥存进加密存储，请求时由底层取用。 */
    private suspend fun ready(): LlmProfile {
        val url = Dice.address(p.baseUrl)
        if (!Regex("https?://[^/\\s]+.*", RegexOption.IGNORE_CASE).matches(url)) throw CocException("接口地址须以 http:// 或 https:// 开头")
        p = p.copy(baseUrl = url, model = p.model.trim())
        val k = secret.trim()
        if (k.isNotEmpty()) {
            io { services.secrets.set(p.secretId, k) }
            p = p.copy(hasKey = true)
            secret = ""
            // 已有的接口立即记下，避免取消后密钥与标记不一致
            if (initial != null) io { store.save(initial.copy(hasKey = true)) }
        }
        return p
    }

    private suspend fun save() {
        val r = ready()
        if (r.model.isEmpty()) throw CocException("请填写模型名")
        io { store.save(r.copy(name = r.name.trim().ifEmpty { r.model })) }
        saved = true
        app.say("接口已保存")
        app.close(this)
    }

    @Composable
    override fun Content(pad: PaddingValues) = Body(pad) {
        item("main") {
            Panel {
                Pick("服务商", listOf("" to "自定义") + Preset.all.map { it.label to it.label }, Preset.all.find { it.baseUrl == p.baseUrl }?.label.orEmpty()) { v ->
                    Preset.all.find { it.label == v }?.let { x -> p = p.copy(name = if (p.name.isEmpty() || Preset.all.any { it.label == p.name }) x.label else p.name, baseUrl = x.baseUrl, kind = x.kind) }
                }
                Field("名称", p.name, placeholder = "自己认得就行", max = 60) { p = p.copy(name = it) }
                Pick("接口类型", ProviderKind.entries.zip(listOf("OpenAI 兼容", "Anthropic", "Gemini")) { a, b -> a.name to b }, p.kind.name) { p = p.copy(kind = ProviderKind.valueOf(it)) }
                Field("接口地址", p.baseUrl, placeholder = "https://…/v1", max = 500, keyboard = KeyboardType.Uri) { p = p.copy(baseUrl = it) }
                Field(if (p.hasKey) "API 密钥（已保存，留空不修改）" else "API 密钥", secret, hint = "用系统密钥库加密，只保存在这台手机上，不会随存档导出。局域网里的本机模型可以留空。", placeholder = "粘贴密钥", max = 1000, secret = true) { secret = it }
                Field("模型", p.model, placeholder = "模型名", keyboard = KeyboardType.Uri) { p = p.copy(model = it) }
                if (models.isNotEmpty()) Pick("从列表选择模型", listOf("" to "请选择") + models.map { it to it }, p.model.takeIf { it in models }.orEmpty()) { if (it.isNotEmpty()) p = p.copy(model = it) }
                Buttons {
                    Btn("获取模型列表", busy = "获取中…") {
                        models = services.llm.listModels(ready())
                        result = "找到 ${models.size} 个模型，请在上方列表选择。"
                    }
                    Btn("测试连接", busy = "测试中…") {
                        val r = ready()
                        if (r.model.isEmpty()) throw CocException("请先填写模型名")
                        result = ""
                        val t = services.llm.test(r)
                        result = if (t.tools) "连接成功，模型会使用工具，可以主持游戏。" else "连接成功，但模型没有按要求使用工具。" +
                            if (r.toolMode == ToolMode.Native) "建议在高级选项里改成“文字指令”后再测一次。" else "它可能不适合当 KP，可以换一个更强的模型。"
                    }
                }
                if (result.isNotEmpty()) Note { Text(result) }
            }
        }
        item("thinking") {
            Panel("思考") {
                Segments(ThinkingMode.entries.zip(listOf("跟随模型", "开启", "关闭")) { a, b -> a.name to b }, p.thinking.name) { p = p.copy(thinking = ThinkingMode.valueOf(it)) }
                Muted("开启后推理更稳，但更慢，也更费 token。")
                if (p.thinking != ThinkingMode.Off) Pick("思考强度", Effort.entries.map { it.name to it.label }, p.effort.name) { p = p.copy(effort = Effort.valueOf(it)) }
                Thinking.plan(p).note?.let { Muted(it) }
            }
        }
        item("more") {
            Panel {
                Fold("高级选项") {
                    Strong("上下文长度（token）")
                    NumBox("上下文长度", p.contextTokens, Modifier.fillMaxWidth(), 4000..2_000_000) { p = p.copy(contextTokens = it) }
                    Muted("按模型实际支持的填，越大记得越多，费用也越高。")
                    Strong("最大输出（token）")
                    NumBox("最大输出", p.maxTokens, Modifier.fillMaxWidth(), 500..200_000) { p = p.copy(maxTokens = it) }
                    Muted("思考型模型的思考也计入，不宜太小。")
                    Field("温度", temperature, hint = "留空用默认值。部分新模型不接受这个参数。", max = 5, keyboard = KeyboardType.Decimal) { v ->
                        temperature = v
                        p = p.copy(temperature = v.toDoubleOrNull()?.takeIf { it in 0.0..2.0 })
                    }
                    Strong("工具调用方式")
                    Segments(ToolMode.entries.zip(listOf("接口原生", "文字指令")) { a, b -> a.name to b }, p.toolMode.name) { p = p.copy(toolMode = ToolMode.valueOf(it)) }
                    Muted("测试提示模型不会用工具时，改成文字指令。")
                    Strong("计费单价（每百万 token，可选）")
                    Field("货币符号", priceUnit, placeholder = "¥", max = 8) { v ->
                        priceUnit = v
                        p = p.copy(priceUnit = v.trim().ifEmpty { "¥" })
                    }
                    Field("输入单价", priceIn, hint = "可选，用于估算整局费用", max = 16, keyboard = KeyboardType.Decimal) { v ->
                        priceIn = v
                        p = p.copy(priceInput = v.toDoubleOrNull()?.takeIf { it >= 0.0 })
                    }
                    Field("缓存命中单价", priceCache, hint = "留空按输入单价计算", max = 16, keyboard = KeyboardType.Decimal) { v ->
                        priceCache = v
                        p = p.copy(priceCache = v.toDoubleOrNull()?.takeIf { it >= 0.0 })
                    }
                    Field("输出单价", priceOut, max = 16, keyboard = KeyboardType.Decimal) { v ->
                        priceOut = v
                        p = p.copy(priceOutput = v.toDoubleOrNull()?.takeIf { it >= 0.0 })
                    }
                }
            }
        }
        item("save") { Btn("保存", Look.Primary, Icons.Save, Modifier.fillMaxWidth()) { save() } }
    }
}
