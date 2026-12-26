package com.aicoc.app

import android.app.Application
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.text.format.DateFormat
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.LinearWavyProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.ui.unit.dp
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.core.content.FileProvider
import com.aicoc.core.CocException
import com.aicoc.core.net.Release
import com.aicoc.core.net.Updater
import java.io.File
import java.util.Locale

private fun Context.start(i: Intent) = try {
    startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
} catch (_: ActivityNotFoundException) {
    throw CocException("这台设备没有可以打开它的应用")
}

private fun Context.openDownloads() = start(Intent(Intent.ACTION_VIEW, Uri.parse(Updater.PAGE)))

/** 交给系统安装程序，由用户确认。签名不一致时系统会拒绝。 */
fun Context.openInstaller(apk: File) =
    start(Intent(Intent.ACTION_VIEW).setDataAndType(FileProvider.getUriForFile(this, "$packageName.files", apk), "application/vnd.android.package-archive").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))

/** 启动检测到新版本时的自动提示弹窗。 */
@Composable
fun UpdatePromptDialog(app: AppModel, r: Release) {
    val file = r.file("-android.apk")
    AlertDialog(
        onDismissRequest = { app.dismissUpdatePrompt() },
        title = { Text("发现新版本 D101 ${r.version}") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(r.notes.ifEmpty { "这个版本没有写更新说明。" })
                file?.let { Muted("安装包 ${String.format(Locale.ROOT, "%.1f", it.size / 1048576.0)} MB") }
            }
        },
        confirmButton = {
            PlainBtn("查看更新", Look.Primary) {
                app.dismissUpdatePrompt()
                app.open(UpdateScreen(app, r))
            }
        },
        dismissButton = {
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                PlainBtn("忽略这个版本", Look.Text) { app.skipUpdate(r) }
                PlainBtn("以后再说", Look.Text) { app.dismissUpdatePrompt() }
            }
        },
    )
}

/** 首页的提醒。 */
@Composable
fun UpdateBanner(r: Release) {
    val app = LocalScreen.current.app
    Note {
        Text("D101 ${r.version} 可以更新了。")
        Buttons {
            PlainBtn("查看更新") { app.open(UpdateScreen(app, r)) }
            Btn("忽略这个版本", Look.Text) { app.updater.skip(r) }
        }
    }
}

/** 设置里的面板。 */
@Composable
fun UpdatePanel(auto: Boolean, setAuto: (Boolean) -> Unit) = Panel("软件更新") {
    val app = LocalScreen.current.app
    val u = app.updater
    val state by u.state.collectAsState()
    val newest = u.newest(state)
    Strong("当前版本 ${u.version}")
    Muted(when {
        newest != null -> "发现新版本 ${newest.version}。"
        state.checkedAt > 0 -> "已是最新版本，上次检查：${DateFormat.format("M月d日 HH:mm", state.checkedAt)}"
        else -> "还没有检查过更新。"
    })
    Buttons {
        if (newest != null) PlainBtn("查看更新", Look.Primary) { app.open(UpdateScreen(app, newest)) }
        Btn("检查更新", icon = Icons.Refresh, busy = "正在检查…") {
            val r = u.check()
            if (r == null) app.say("已是最新版本") else app.open(UpdateScreen(app, r))
        }
        Btn("打开下载页", Look.Text) { app.getApplication<Application>().openDownloads() }
    }
    SwitchRow("自动检查更新", "启动时向 GitHub 查询新版本，每天最多一次。不会上传你的内容，也不会自动安装。", auto, setAuto)
}

/** 新版本说明与下载。离开页面会停止下载，已下载的部分留着下次接着用。 */
class UpdateScreen(app: AppModel, private val r: Release) : Screen(app) {
    override val title = "软件更新"
    private val file = r.file("-android.apk")
    private var progress by mutableStateOf<Float?>(null)

    private suspend fun run() {
        try {
            progress = 0f
            val apk = app.updater.download(file!!) { progress = it }
            app.getApplication<AicocApp>().installUpdate(apk)
        } finally {
            progress = null
        }
    }

    @Composable
    override fun Content(pad: PaddingValues) = Body(pad) {
        item("notes") {
            Panel("D101 ${r.version}") {
                if (r.notes.isEmpty()) Muted("这个版本没有写更新说明。") else Text(r.notes)
            }
        }
        item("install") {
            Panel {
                if (file == null) Text("这个版本没有手机安装包，请到下载页查看。")
                else {
                    Text("安装包 ${String.format(Locale.ROOT, "%.1f", file.size / 1048576.0)} MB。下载后由系统安装，会覆盖旧版，角色卡和存档会保留。")
                    Muted("系统可能会询问是否允许 D101 安装应用，请选择允许，再回来继续。")
                    progress?.let { p ->
                        LinearWavyProgressIndicator({ p }, Modifier.fillMaxWidth())
                        Muted("已下载 ${(p * 100).toInt()}%")
                    }
                    Btn("下载并安装", Look.Primary, Icons.Import, Modifier.fillMaxWidth(), "正在下载…") { run() }
                }
                Btn("打开下载页", Look.Text) { app.getApplication<Application>().openDownloads() }
            }
        }
    }
}
