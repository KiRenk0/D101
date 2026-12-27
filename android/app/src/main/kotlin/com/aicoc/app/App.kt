package com.aicoc.app

import android.app.Application
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.ShortNavigationBar
import androidx.compose.material3.ShortNavigationBarItem
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.WideNavigationRail
import androidx.compose.material3.WideNavigationRailItem
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import com.aicoc.core.CocException
import com.aicoc.core.RuleSystem
import com.aicoc.core.data.AutoBackup
import com.aicoc.core.data.Backup
import com.aicoc.core.data.Store
import com.aicoc.core.engine.BookRole
import com.aicoc.core.engine.RulePack
import com.aicoc.core.importer.CardPack
import com.aicoc.core.importer.Documents
import com.aicoc.core.importer.Importer
import com.aicoc.core.importer.Lorebook
import com.aicoc.core.importer.RpgText
import com.aicoc.core.importer.Tavern
import com.aicoc.core.json
import com.aicoc.core.llm.LlmClient
import com.aicoc.core.net.Release
import com.aicoc.core.net.RoomLink
import com.aicoc.core.net.Updater
import com.aicoc.core.newId
import com.aicoc.core.play.Services
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import java.io.File

open class AicocApp : Application() {
    val services: Services by lazy { createServices().also { it.drawPicture = MapImages::picture } }

    val updater: Updater by lazy { Updater(updateHttp(), services.store, packageManager.getPackageInfo(packageName, 0).versionName.orEmpty(), File(cacheDir, "update")) }

    val backups: File get() = File(filesDir, "backups")

    /** 数据库损坏、已用备份重建时，要告诉用户的话 */
    var notice: String? = null

    /** 是否处于前台，决定后台完成后要不要发通知 */
    var inForeground: Boolean = true

    protected open fun updateHttp(): OkHttpClient = services.http
    open fun installUpdate(apk: File) = openInstaller(apk)
    open fun setGenerating(active: Boolean, title: String = "", detail: String = "") = Notify.setGenerating(this, active, title, detail)
    open fun notifyTurn(title: String, body: String) = Notify.notifyTurn(this, title, body)
    open fun cancelTurn() = Notify.cancelTurn(this)

    /** 界面测试会换成内存数据库和模拟的模型。 */
    protected open fun createServices(): Services {
        val http = LlmClient.defaultHttp()
        val secrets = KeystoreSecrets(this)
        val file = getDatabasePath("aicoc.db").apply { parentFile?.mkdirs() }
        val opened = AutoBackup.open(file, backups, secrets, ::BundledSql, ::isDamaged)
        notice = opened.notice
        return Services(opened.store, secrets, http, LlmClient(http, secrets))
    }
}

enum class Root(val label: String, val icon: ImageVector) {
    Play("跑团", Icons.Dice),
    Characters("角色卡", Icons.Person),
    Library("资料库", Icons.Book),
    Settings("设置", Icons.Settings),
}

/** 一个页面。状态保存在实例里，所以离开屏幕再回来、旋转屏幕都不会丢。 */
abstract class Screen(val app: AppModel) {
    val key: String = newId()

    /** 页面关闭时取消，未完成的请求随之停止 */
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val services: Services get() = app.services
    val store: Store get() = app.services.store

    abstract val title: String
    open val subtitle: String? get() = null
    open val root: Root? get() = null

    /** 不要标题栏，内容占满整个屏幕 */
    open val bare: Boolean get() = false

    /** 提示条与标题栏的距离，用来让开页面顶部的标签 */
    open val messageGap: Dp get() = 0.dp

    open suspend fun canLeave(): Boolean = true
    open fun closed() {}

    @Composable
    open fun Actions(row: RowScope) {
    }

    @Composable
    abstract fun Content(pad: PaddingValues)

    fun task(block: suspend () -> Unit): Job = scope.launch { app.guard(block) }

    /** 读取数据库并随改动更新。首次读完之前为 null。 */
    fun <T : Any> stored(load: (Store) -> T): State<T?> {
        val value = mutableStateOf<T?>(null)
        scope.launch { store.changes.collectLatest { app.guard { value.value = io { load(store) } } } }
        return value
    }
}

suspend fun <T> io(block: () -> T): T = withContext(Dispatchers.IO) { block() }

/** @param body 说明文字下面的选项 */
class Question(val title: String, val text: String, val ok: String, val danger: Boolean, val body: (@Composable () -> Unit)? = null, val answer: CompletableDeferred<Boolean> = CompletableDeferred())

class AppModel(application: Application) : AndroidViewModel(application) {
    val services: Services = (application as AicocApp).services
    val updater: Updater = (application as AicocApp).updater
    val importer = Importer(PdfText(application))
    val stack = mutableStateListOf<Screen>()
    val snackbar = SnackbarHostState()
    var question by mutableStateOf<Question?>(null)
        private set
    var updatePrompt by mutableStateOf<Release?>(null)
        private set

    init {
        stack += HomeScreen(this)
        viewModelScope.launch { checkQuietly() }
        (application as AicocApp).notice?.let { text ->
            application.notice = null
            viewModelScope.launch { confirm("数据已从备份恢复", text, "知道了") }
        }
    }

    val backups: File get() = getApplication<AicocApp>().backups

    /** 每天第一次打开时自动备份。平时不打扰，失败才提示。 */
    fun backUpToday() {
        viewModelScope.launch {
            try {
                io { AutoBackup.run(services.store, backups) }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.e("AiCoc", "自动备份失败", e)
                say("今天的自动备份没有成功：${e.message ?: e.javaClass.simpleName}")
            }
        }
    }

    /** 启动时检查新版本。失败不打扰用户；发现未忽略的新版本时自动弹窗提示。 */
    internal suspend fun checkQuietly() {
        updater.cleanUp()
        if (!services.prefs.value.autoUpdate) return
        if (updater.due) {
            try {
                updater.check()
            } catch (_: CocException) {
            }
        }
        updater.notice()?.let { updatePrompt = it }
    }

    fun dismissUpdatePrompt() {
        updatePrompt = null
    }

    fun skipUpdate(r: Release) {
        updatePrompt = null
        viewModelScope.launch { updater.skip(r) }
    }

    /** 上次用的规则，下次默认选它 */
    var lastSystem: RuleSystem
        get() = services.store.setting<RuleSystem>("lastSystem") ?: RuleSystem.Coc7
        set(v) = services.store.setSetting("lastSystem", v)

    // ---------- 导航 ----------

    fun open(s: Screen) {
        stack += s
    }

    private fun drop(s: Screen) {
        stack -= s
        s.closed()
        s.scope.cancel()
    }

    fun replace(s: Screen) {
        val old = stack.last()
        stack += s
        drop(old)
    }

    /** 直接关闭当前页，不再询问。 */
    fun close(s: Screen) = drop(s)

    fun back() {
        val s = stack.last()
        viewModelScope.launch { if (stack.size > 1 && s.canLeave() && s in stack) drop(s) }
    }

    fun go(root: Root) {
        if (stack.last().root == root) return
        val s = when (root) {
            Root.Play -> HomeScreen(this)
            Root.Characters -> CharactersScreen(this)
            Root.Library -> LibraryScreen(this)
            Root.Settings -> SettingsScreen(this)
        }
        val old = stack.toList()
        stack += s
        old.asReversed().forEach(::drop)
    }

    // ---------- 提示 ----------

    fun say(text: String) {
        viewModelScope.launch {
            snackbar.currentSnackbarData?.dismiss()
            snackbar.showSnackbar(text, duration = if (text.length > 30) SnackbarDuration.Long else SnackbarDuration.Short)
        }
    }

    suspend fun confirm(title: String, text: String = "", ok: String = "确定", danger: Boolean = false, body: (@Composable () -> Unit)? = null): Boolean {
        val q = Question(title, text, ok, danger, body)
        question = q
        try {
            return q.answer.await()
        } finally {
            if (question === q) question = null
        }
    }

    /** 执行并把错误告诉用户。返回是否成功。 */
    suspend fun guard(block: suspend () -> Unit): Boolean = try {
        block()
        true
    } catch (e: CancellationException) {
        throw e
    } catch (e: CocException) {
        say(e.message ?: "操作失败")
        false
    } catch (e: Exception) {
        Log.e("AiCoc", "操作失败", e)
        say("出错了：${e.message ?: e.javaClass.simpleName}")
        false
    }

    // ---------- 系统文件选择与扫码 ----------

    /** 由当前的 Activity 填入。 */
    var launcher: Launcher? = null
    val picked = Slot<List<Uri>>()
    val savedTo = Slot<Uri?>()
    val scanned = Slot<String?>()
    val dictated = Slot<String?>()

    class Slot<T> {
        private var waiting: CompletableDeferred<T>? = null
        suspend fun await(launch: () -> Unit): T {
            waiting?.cancel()
            return CompletableDeferred<T>().also { waiting = it; launch() }.await()
        }

        fun complete(v: T) {
            waiting?.complete(v)
            waiting = null
        }
    }

    interface Launcher {
        fun pick(multiple: Boolean, mime: String)
        fun save(name: String)
        fun scan()
        fun dictate() {}
    }

    private fun need() = launcher ?: throw CocException("界面还没有准备好，请再试一次")

    suspend fun pickFiles(multiple: Boolean = false, mime: String = "*/*"): List<PickedFile> {
        val uris = picked.await { need().pick(multiple, mime) }
        return io { uris.map { getApplication<Application>().readFile(it) } }
    }

    suspend fun saveFile(name: String, data: ByteArray): Boolean {
        val uri = savedTo.await { need().save(name.replace(Regex("[\\\\/:*?\"<>|]"), "_")) } ?: return false
        io { getApplication<Application>().writeFile(uri, data) }
        return true
    }

    fun copyText(text: String) {
        val cm = getApplication<Application>().getSystemService(android.content.Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
        cm.setPrimaryClip(android.content.ClipData.newPlainText("D101", text))
    }

    val inForeground: Boolean get() = getApplication<AicocApp>().inForeground
    fun setGenerating(active: Boolean, title: String = "", detail: String = "") = getApplication<AicocApp>().setGenerating(active, title, detail)
    fun notifyTurn(title: String, body: String) = getApplication<AicocApp>().notifyTurn(title, body)
    var requestNotifyPermission: (() -> Unit)? = null

    suspend fun scan(): String? = scanned.await { need().scan() }
    suspend fun dictate(): String? = dictated.await { need().dictate() }

    /** 从微信、QQ 或文件管理器打开/分享文件。 */
    fun importIncomingUri(uri: Uri) {
        viewModelScope.launch {
            guard {
                val f = io { getApplication<Application>().readFile(uri) }
                importIncoming(f.name, f.data)
            }
        }
    }

    suspend fun importIncoming(name: String, data: ByteArray) {
        val ext = name.substringAfterLast('.', "").lowercase()
        // 兼容微信/QQ 去除或改写扩展名的备份压缩包
        if (ext == "zip" || io { Backup.isBackup(data) }) {
            if (!io { Backup.isBackup(data) }) throw CocException("这不是本软件导出的备份文件")
            if (!confirm("导入备份？", "确定导入备份文件“$name”？导入不会覆盖现有内容。", "导入")) return
            val r = io { Backup.import(services.store, data) }
            say("导入完成：新增 ${r.added}，相同跳过 ${r.skipped}${if (r.copied > 0) "，内容不同另存副本 ${r.copied}" else ""}")
            return
        }
        if (ext == "xlsx" || ext == "xlsm" || ext == "st") {
            val r = io { importer.card(name, data) }
            open(ReviewScreen.imported(this, r, RpgText.guess(r.text)))
            return
        }
        if (ext == "png") {
            if (!Tavern.isPng(data)) throw CocException("这张图片不是酒馆角色卡，如需发手书请在跑团页“主持 → 发手书”使用")
            val r = io { importer.card(name, data).also { it.draft.avatar = makeAvatar(data) } }
            open(ReviewScreen.imported(this, r, RpgText.guess(r.text)))
            return
        }
        if (ext == "json") {
            val el = try {
                json.parseToJsonElement(Documents.decode(data))
            } catch (_: IllegalArgumentException) {
                throw CocException("JSON 文件格式不正确")
            }
            if (CardPack.matches(el) || Tavern.isCard(el)) {
                val r = io { importer.card(name, data) }
                open(ReviewScreen.imported(this, r, RpgText.guess(r.text)))
                return
            }
            if (RulePack.matches(el) || Lorebook.isLorebook(el)) {
                val role = if (RulePack.matches(el)) BookRole.Rules else BookRole.Story
                val book = io { importer.book(name, data, role).also(services.store::save) }
                say("已导入“${book.title}”")
                open(BookScreen(this, book.id, book.title))
                return
            }
        }
        var kind = if (stack.lastOrNull() is CharactersScreen) "card" else "module"
        val ok = confirm("导入文件", "选择“$name”的用途：", "导入") {
            Segments(listOf("card" to "角色卡", "module" to "模组", "story" to "故事书", "rules" to "规则书"), kind) { kind = it }
        }
        if (!ok) return
        if (kind == "card") {
            val r = io { importer.card(name, data) }
            open(ReviewScreen.imported(this, r, RpgText.guess(r.text)))
        } else {
            val role = when (kind) {
                "story" -> BookRole.Story
                "rules" -> BookRole.Rules
                else -> BookRole.Module
            }
            val book = io { importer.book(name, data, role).also(services.store::save) }
            say("已导入“${book.title}”")
            open(BookScreen(this, book.id, book.title))
        }
    }

    override fun onCleared() = stack.toList().asReversed().forEach(::drop)
}

val LocalScreen = staticCompositionLocalOf<Screen> { error("不在页面内") }

/** 窗口宽度达到平板或横屏时改用多栏。 */
@Composable
fun windowWidth(): Int = with(LocalDensity.current) { LocalWindowInfo.current.containerSize.width.toDp().value.toInt() }

class MainActivity : ComponentActivity() {
    private val app: AppModel by viewModels<AppModel> { viewModelFactory { initializer { AppModel(application) } } }

    private val one = registerForActivityResult(ActivityResultContracts.OpenDocument()) { app.picked.complete(listOfNotNull(it)) }
    private val many = registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { app.picked.complete(it) }
    private val save = registerForActivityResult(ActivityResultContracts.CreateDocument("application/zip")) { app.savedTo.complete(it) }
    private val saveJson = registerForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { app.savedTo.complete(it) }
    private val saveMd = registerForActivityResult(ActivityResultContracts.CreateDocument("text/markdown")) { app.savedTo.complete(it) }
    private val saveHtml = registerForActivityResult(ActivityResultContracts.CreateDocument("text/html")) { app.savedTo.complete(it) }
    private val scan = registerForActivityResult(ScanContract()) { app.scanned.complete(it.contents) }
    private val speech = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { res ->
        val spoken = if (res.resultCode == RESULT_OK) res.data?.getStringArrayListExtra(android.speech.RecognizerIntent.EXTRA_RESULTS)?.firstOrNull() else null
        app.dictated.complete(spoken)
    }
    private val notifyPerm = registerForActivityResult(ActivityResultContracts.RequestPermission()) {}
    private var askedNotify = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        app.requestNotifyPermission = {
            if (!askedNotify && android.os.Build.VERSION.SDK_INT >= 33 &&
                checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED
            ) {
                askedNotify = true
                notifyPerm.launch(android.Manifest.permission.POST_NOTIFICATIONS)
            }
        }
        app.launcher = object : AppModel.Launcher {
            override fun pick(multiple: Boolean, mime: String) = (if (multiple) many else one).launch(arrayOf(mime))
            // 类型与扩展名不符时，系统会另外补一个扩展名
            override fun save(name: String) = when {
                name.endsWith(".json") -> this@MainActivity.saveJson
                name.endsWith(".md") -> this@MainActivity.saveMd
                name.endsWith(".html") -> this@MainActivity.saveHtml
                else -> this@MainActivity.save
            }.launch(name)
            override fun scan() = this@MainActivity.scan.launch(
                ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE).setPrompt("对准房主屏幕上的二维码").setBeepEnabled(false).setOrientationLocked(false),
            )
            override fun dictate() {
                val intent = Intent(android.speech.RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                    putExtra(android.speech.RecognizerIntent.EXTRA_LANGUAGE_MODEL, android.speech.RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                    putExtra(android.speech.RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
                    putExtra(android.speech.RecognizerIntent.EXTRA_PROMPT, "说出你想发出的内容")
                }
                try {
                    this@MainActivity.speech.launch(intent)
                } catch (_: android.content.ActivityNotFoundException) {
                    app.dictated.complete(null)
                    app.say("这台设备没有可用的语音识别")
                }
            }
        }
        if (savedInstanceState == null) handleIntent(intent)
        setContent {
            val prefs by app.services.prefs.collectAsState()
            val dark = isDark(prefs)
            LaunchedEffect(dark) {
                val clear = android.graphics.Color.TRANSPARENT
                val bars = if (dark) SystemBarStyle.dark(clear) else SystemBarStyle.light(clear, clear)
                enableEdgeToEdge(bars, bars)
            }
            CocTheme(prefs) { Shell(app) }
        }
    }

    /** 进程可能好几天都不退出，所以每次回到前台都看一眼 */
    override fun onStart() {
        super.onStart()
        app.backUpToday()
    }

    override fun onResume() {
        super.onResume()
        (application as AicocApp).apply {
            inForeground = true
            cancelTurn()
        }
    }

    override fun onPause() {
        (application as AicocApp).inForeground = false
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIntent(intent)
    }

    override fun onDestroy() {
        if (isFinishing) app.launcher = null
        super.onDestroy()
    }

    /** 链接只用来填表，仍要用户自己点“加入”；文件按类型路由到备份、角色卡或资料库。 */
    private fun handleIntent(intent: Intent) {
        when (intent.action) {
            Intent.ACTION_VIEW -> {
                val uri = intent.data ?: return
                if (uri.scheme == "aicoc" && uri.host == "join") {
                    val room = intent.dataString?.let(RoomLink::parse)
                    if (room == null) app.say("这个房间链接不正确") else app.open(JoinScreen(app, room))
                } else {
                    app.importIncomingUri(uri)
                }
            }
            Intent.ACTION_SEND -> {
                val uri = if (android.os.Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM)
                } ?: return
                app.importIncomingUri(uri)
            }
        }
    }
}

@Composable
fun Shell(app: AppModel) {
    val top = app.stack.last()
    val wide = windowWidth() >= 600
    BackHandler(app.stack.size > 1) { app.back() }
    // 在其他主页按返回时先回到“跑团”
    BackHandler(app.stack.size == 1 && top.root != Root.Play) { app.go(Root.Play) }
    Row(Modifier.fillMaxSize()) {
        if (wide && top.root != null) WideNavigationRail { Root.entries.forEach { r -> WideNavigationRailItem(top.root == r, { app.go(r) }, { Icon(r.icon, null) }, { Text(r.label) }, false) } }
        val pages = rememberSaveableStateHolder()
        AnimatedContent(
            top,
            Modifier.weight(1f),
            transitionSpec = {
                val spec = MotionSpecs
                val depth = app.stack.size
                val forward = if (targetState.root != null && initialState.root != null) 0 else if (targetState.root == null && depth > 1) 1 else -1
                (fadeIn(spec.fade) + slideInHorizontally(spec.slide) { it * forward / 8 }) togetherWith (fadeOut(spec.fade) + slideOutHorizontally(spec.slide) { -it * forward / 8 })
            },
            contentKey = { it.key },
            label = "page",
        ) { s -> CompositionLocalProvider(LocalScreen provides s) { pages.SaveableStateProvider(s.key) { Page(app, s, wide) } } }
    }
    val q = app.question
    if (q != null) {
        AlertDialog(
            onDismissRequest = { q.answer.complete(false) },
            confirmButton = { PlainBtn(q.ok, if (q.danger) Look.Danger else Look.Primary) { q.answer.complete(true) } },
            dismissButton = { PlainBtn("取消", Look.Text) { q.answer.complete(false) } },
            title = { Text(q.title) },
            text = if (q.text.isEmpty() && q.body == null) null else ({
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    if (q.text.isNotEmpty()) Text(q.text)
                    q.body?.invoke()
                }
            }),
        )
    } else {
        app.updatePrompt?.let { r -> UpdatePromptDialog(app, r) }
    }
}

@Composable
private fun Page(app: AppModel, s: Screen, wide: Boolean) {
    Scaffold(
        Modifier.imePadding(),
        topBar = {
            if (!s.bare) TopAppBar(
                title = {
                    Column {
                        Text(s.title, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleLargeEmphasized)
                        s.subtitle?.let { Text(it, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    }
                },
                navigationIcon = { if (s.root == null) IconBtn(Icons.Back, "返回") { app.back() } },
                actions = { s.Actions(this) },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surface, scrolledContainerColor = MaterialTheme.colorScheme.surface),
            )
        },
        bottomBar = {
            if (s.root != null && !wide) ShortNavigationBar { Root.entries.forEach { r -> ShortNavigationBarItem(s.root == r, { app.go(r) }, { Icon(r.icon, null) }, { Text(r.label) }) } }
        },
    ) { pad ->
        // 有底部导航栏时，内容到导航栏为止，滚动到的输入框和开关才不会藏在它后面
        if (s.root != null && !wide) Box(Modifier.padding(bottom = pad.calculateBottomPadding())) { s.Content(PaddingValues(top = pad.calculateTopPadding())) }
        else s.Content(pad)
        // 不用标准的 Snackbar：它会拦住点击，让下面的按钮有几秒点不到
        SnackbarHost(app.snackbar, Modifier.padding(top = pad.calculateTopPadding() + s.messageGap)) { data ->
            val c = MaterialTheme.colorScheme
            Box(Modifier.fillMaxWidth().padding(16.dp, 8.dp), Alignment.Center) {
                Text(
                    data.visuals.message, Modifier.shadow(4.dp, MaterialTheme.shapes.large).background(c.inverseSurface).padding(18.dp, 12.dp),
                    c.inverseOnSurface, style = MaterialTheme.typography.bodyMedium,
                )
            }
        }
    }
}

private object MotionSpecs {
    val fade = androidx.compose.animation.core.tween<Float>(180)
    val slide = androidx.compose.animation.core.spring<androidx.compose.ui.unit.IntOffset>(0.9f, 700f)
}
