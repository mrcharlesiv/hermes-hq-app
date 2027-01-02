package com.hqbot.android.services

import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import com.hqbot.android.Bot
import com.hqbot.android.Face
import com.hqbot.android.faces
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit

// Bounded in-memory cache for the publisher’s illustrations. No WebView, redirects or gateway headers.
private object AgentArtwork {
    val cache = LruCache<String, ImageBitmap>(12)
    private val slots = Semaphore(3)

    suspend fun load(path: String) = slots.withPermit {
        cache.get(path) ?: optionalRead {
            publisherRequest(AGENT_HOST, path) { stream ->
                val bytes = stream.limitedBytes(1024 * 1024)
                val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
                val size = maxOf(options.outHeight, options.outWidth)
                insist(options.outMimeType == "image/webp" && size in 1..4096)
                options.inJustDecodeBounds = false
                options.inSampleSize = 1
                while (size / options.inSampleSize > 768) options.inSampleSize *= 2
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)?.asImageBitmap()
            }?.also { cache.put(path, it) }
        }
    }
}

@Composable
internal fun AgentArt(entry: AgentEntry, demo: Boolean, modifier: Modifier = Modifier) {
    val path = entry.art.takeUnless { demo }
    var art by remember(path) { mutableStateOf(path?.let { AgentArtwork.cache.get(it) }) }
    LaunchedEffect(path) { if (path != null && art == null) art = AgentArtwork.load(path) }
    Box(modifier.fillMaxWidth().aspectRatio(4f / 3f).clipToBounds(), contentAlignment = Alignment.Center) {
        val image = art
        if (image != null) {
            Image(image, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        } else {
            // Offline, fictional and unillustrated entries use the same portraits as chat.
            val tone = when (entry.category.lowercase()) {
                "travel", "garden" -> "green"
                "design", "product" -> "pink"
                "writing", "work" -> "purple"
                "learning", "coaching" -> "orange"
                else -> "blue"
            }
            val color = faces.getValue(tone)
            val background = MaterialTheme.colorScheme.surface
            Canvas(Modifier.fillMaxSize().background(background)) {
                drawRect(Brush.linearGradient(listOf(color.copy(.28f), color.copy(.06f))))
                val w = size.width
                val h = size.height
                drawCircle(color.copy(.14f), w * .68f, Offset(.1f * w, 1.45f * h))
                drawCircle(color.copy(.21f), w * .58f, Offset(.92f * w, 1.35f * h))
                drawCircle(color.copy(.24f), w * .08f, Offset(.8f * w, .24f * h))
                drawCircle(color.copy(.32f), w * .025f, Offset(.16f * w, .36f * h))
            }
            Face(Bot(entry.id, entry.title, color = tone), 78.dp, Modifier.fillMaxHeight(.54f).aspectRatio(1f))
        }
    }
}
