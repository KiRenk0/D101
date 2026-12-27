package com.aicoc.app

import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.keepScreenOn
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.aicoc.core.Channel
import com.aicoc.core.CheckEvent
import com.aicoc.core.ClueEvent
import com.aicoc.core.DrawEvent
import com.aicoc.core.MessageEvent
import com.aicoc.core.RollEvent
import com.aicoc.core.SanEvent
import com.aicoc.core.TestEvent
import com.aicoc.core.data.Transcript
import com.aicoc.core.play.Table
import kotlinx.coroutines.launch

/** 公共桌面：平放在桌上或投到大屏幕，只显示公开内容。全部取自 publicView，不碰本机的视图。 */
class PublicScreen(app: AppModel, private val t: Table) : Screen(app) {
    override val title = "公共桌面"
    override val bare get() = true
    private var tick by mutableIntStateOf(0)
    private val stage = MapStage()

    // 流式文字变化很频繁，记录没变时不重新推算
    private val whole by derivedStateOf { tick.let { t.view } }
    private val shown by derivedStateOf { whole.let { t.publicView().state } }

    init {
        scope.launch { t.changes.collect { tick++ } }
    }

    @Composable
    override fun Content(pad: PaddingValues) {
        val activity = LocalActivity.current
        DisposableEffect(activity) {
            val bars = activity?.window?.let { WindowCompat.getInsetsController(it, it.decorView) }
            bars?.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            bars?.hide(WindowInsetsCompat.Type.systemBars())
            onDispose { bars?.show(WindowInsetsCompat.Type.systemBars()) }
        }
        val s = shown
        val type = MaterialTheme.typography
        val said = s.events.filter { (it is MessageEvent && it.channel != Channel.Ooc) || it is RollEvent || it is CheckEvent || it is TestEvent || it is SanEvent || it is DrawEvent || it is ClueEvent }.takeLast(5)
        Box(Modifier.keepScreenOn()) {
            Body(pad, 18.dp) {
                item("scene") {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            Text(s.scene?.title ?: t.title, Modifier.weight(1f), style = type.displaySmall)
                            IconBtn(Icons.Back, "返回") { app.back() }
                        }
                        s.scene?.time?.takeIf { it.isNotEmpty() }?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant, style = type.titleMedium) }
                        s.scene?.description?.takeIf { it.isNotEmpty() }?.let { Story(it, style = type.titleLarge) }
                    }
                }
                s.split?.let { x -> item("split") { Text(x.note, color = LocalCoc.current.mark, style = type.titleMedium) } }
                if (s.clocks.isNotEmpty()) item("clocks") {
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(20.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        for (e in s.clocks) Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                            ClockFace(e.clock, Modifier.size(54.dp))
                            Text("${e.clock.title} ${e.clock.filled}/${e.clock.size}", style = type.titleMedium)
                        }
                    }
                }
                s.combat?.let { f -> item("combat") { Text("第 ${f.round} 轮，轮到 ${f.order[f.turn].name}", fontWeight = FontWeight.SemiBold, style = type.headlineSmall) } }
                s.board?.let { b -> item("map") { MapView(b, stage, "公共地图", Modifier.fillMaxWidth().height(360.dp)) } }
                s.handoutList.lastOrNull()?.let { h ->
                    item("handout") {
                        val picture = remember(h.image) { decodeAvatar(h.image)?.asImageBitmap() }
                        if (picture != null) Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(h.title, style = type.headlineSmall)
                            Image(picture, h.title, Modifier.fillMaxWidth().heightIn(max = 460.dp), contentScale = ContentScale.Fit)
                            if (h.caption.isNotEmpty()) Story(h.caption, style = type.titleMedium)
                        }
                    }
                }
                items(said, { it.id }) { e ->
                    if (e is MessageEvent && e.channel == Channel.Narration) Rich(e.text, type.titleLarge)
                    else Text(Transcript.plain(e, s.seats), fontWeight = if (e is MessageEvent) null else FontWeight.SemiBold, style = type.titleMedium)
                }
            }
        }
    }
}
