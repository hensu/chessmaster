// Chessmaster — GPL-3.0-or-later
package com.hensu.chessmaster

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.ImageProxy
import androidx.camera.view.LifecycleCameraController
import androidx.camera.view.PreviewView
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.min

/**
 * Our own camera screen. It finds the board in the live picture (on the phone,
 * see BoardFinder), says how to hold the phone, and takes the photo by itself;
 * the shutter and the library are there too. Hands the photo over with its
 * source ("auto", "camera" or "library").
 */
@Composable
fun BoardCameraScreen(onClose: () -> Unit, onPhoto: (Uri, String) -> Unit) {
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    fun granted() = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
    var allowed by remember { mutableStateOf(granted()) }
    var asked by remember { mutableStateOf(false) }
    var available by remember { mutableStateOf(true) }
    var capturing by remember { mutableStateOf(false) }
    var choosing by remember { mutableStateOf(false) }
    val haptics = rememberHaptics()
    val lookout = remember { BoardLookout() }
    val controller = remember {
        LifecycleCameraController(context).apply {
            setEnabledUseCases(LifecycleCameraController.IMAGE_CAPTURE or LifecycleCameraController.IMAGE_ANALYSIS)
            cameraSelector = CameraSelector.DEFAULT_BACK_CAMERA
        }
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        allowed = it
        asked = true
    }
    val library = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri: Uri? ->
        choosing = false
        if (uri != null) onPhoto(uri, "library")
    }
    LaunchedEffect(Unit) { if (!allowed) permission.launch(Manifest.permission.CAMERA) }
    // Back from Settings.
    LifecycleResumeEffect(Unit) {
        allowed = granted()
        onPauseOrDispose { }
    }
    LaunchedEffect(allowed) {
        if (!allowed) return@LaunchedEffect
        controller.initializationFuture.addListener({
            available = runCatching { controller.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA) }.getOrDefault(false)
            if (available) runCatching { controller.bindToLifecycle(owner) }.onFailure { available = false }
        }, ContextCompat.getMainExecutor(context))
    }
    DisposableEffect(Unit) {
        val background = Executors.newSingleThreadExecutor()
        controller.setImageAnalysisAnalyzer(background, lookout)
        onDispose {
            controller.clearImageAnalysisAnalyzer()
            controller.unbind()
            background.shutdown()
        }
    }

    val ready = allowed && available
    fun capture(source: String) {
        if (!ready || capturing) return
        capturing = true
        val file = File(File(context.cacheDir, "shared").apply { mkdirs() }, "board.jpg")
        controller.takePicture(ImageCapture.OutputFileOptions.Builder(file).build(), ContextCompat.getMainExecutor(context),
            object : ImageCapture.OnImageSavedCallback {
                override fun onImageSaved(result: ImageCapture.OutputFileResults) = onPhoto(Uri.fromFile(file), source)
                // A failed shot just leaves the camera open for another try.
                override fun onError(e: ImageCaptureException) { capturing = false }
            })
    }
    LaunchedEffect(lookout.hint) {
        if (lookout.hint == BoardGuide.Hint.shoot && !choosing) {
            haptics.success()
            capture("auto")
        }
    }

    Column(Modifier.fillMaxSize().background(Color.Black).safeDrawingPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
            Box(Modifier.size(48.dp).clip(CircleShape).clickable { onClose() }, contentAlignment = Alignment.Center) {
                Icon(Icons.Rounded.Close, contentDescription = "Close camera", tint = Color.White)
            }
        }
        Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
            when {
                ready -> {
                    AndroidView(
                        // The whole picture, not a crop: what is on screen is what gets read.
                        // COMPATIBLE: a surface of its own would be drawn over the outline in a dialog.
                        factory = { PreviewView(it).apply {
                            implementationMode = PreviewView.ImplementationMode.COMPATIBLE
                            scaleType = PreviewView.ScaleType.FIT_CENTER
                            this.controller = controller
                        } },
                        modifier = Modifier.fillMaxSize(),
                    )
                    BoardOutline(lookout)
                }
                !available -> Note("The camera isn't available. Choose a photo instead.")
                asked -> Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    Note("Camera access is off. Turn it on in Settings, or choose a photo.")
                    Text("Open Settings", style = Sys.headline, color = Color.White, modifier = Modifier.clip(CircleShape).clickable {
                        context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)))
                    }.background(Color.White.copy(alpha = 0.2f)).padding(horizontal = 20.dp, vertical = 10.dp))
                }
            }
        }
        Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 14.dp),
               horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text("Takes the photo by itself, or tap the button", style = Sys.subheadline.weight(FontWeight.Medium), color = Color.White,
                 modifier = Modifier.alpha(if (ready) 1f else 0f))
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                Column(
                    Modifier.size(76.dp, 60.dp).clip(CircleShape)
                        .clickable { choosing = true; library.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }
                        .semantics(mergeDescendants = true) { contentDescription = "Choose a photo" },
                    horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center,
                ) {
                    Icon(Icons.Rounded.PhotoLibrary, contentDescription = null, tint = Color.White, modifier = Modifier.size(28.dp))
                    Text("Library", style = Sys.caption, color = Color.White)
                }
                Box(
                    Modifier.size(74.dp).alpha(if (ready && !capturing) 1f else 0.35f).border(3.dp, Color.White, CircleShape).padding(5.dp)
                        .clip(CircleShape).background(Color.White).clickable(enabled = ready && !capturing) { capture("camera") }
                        .semantics { contentDescription = "Take photo" },
                )
                Spacer(Modifier.size(76.dp, 60.dp))
            }
        }
    }
}

/** The board's edge and the hint, over a picture that is fitted into the view. */
@Composable
private fun BoardOutline(lookout: BoardLookout) {
    val color = if (lookout.hint.good) Sys.green else Color.White
    Box(Modifier.fillMaxSize().clipToBounds(), contentAlignment = Alignment.TopCenter) {
        Canvas(Modifier.fillMaxSize()) {
            val corners = lookout.corners
            val picture = lookout.picture
            if (corners.size != 4 || picture.width <= 0) return@Canvas
            val scale = min(size.width / picture.width, size.height / picture.height)
            val x = (size.width - picture.width * scale) / 2
            val y = (size.height - picture.height * scale) / 2
            val path = Path()
            corners.forEachIndexed { k, p ->
                val px = x + p.x.toFloat() * picture.width * scale
                val py = y + p.y.toFloat() * picture.height * scale
                if (k == 0) path.moveTo(px, py) else path.lineTo(px, py)
            }
            path.close()
            drawPath(path, color, style = Stroke(4.dp.toPx(), join = StrokeJoin.Round))
        }
        Text(lookout.hint.text, style = Sys.headline, color = Color.White, modifier = Modifier.padding(12.dp).clip(CircleShape)
            .background(if (lookout.hint.good) Sys.green else Color.Black.copy(alpha = 0.65f))
            .padding(horizontal = 18.dp, vertical = 10.dp)
            // The same help for a player who can't see the outline.
            .semantics { liveRegion = LiveRegionMode.Polite })
    }
}

/** Looks for the board in the live picture, about ten times a second, off the main thread. */
private class BoardLookout : ImageAnalysis.Analyzer {
    var hint by mutableStateOf(BoardGuide.Hint.search)
        private set
    var corners by mutableStateOf<List<BoardFinder.Point>>(emptyList())
        private set
    var picture by mutableStateOf(Size.Zero)
        private set
    private val guide = BoardGuide()
    private var last = 0.0

    override fun analyze(image: ImageProxy) = image.use {
        val time = image.imageInfo.timestamp / 1e9
        if (time - last < 0.09) return
        last = time
        val plane = image.planes[0]
        val bytes = plane.buffer
        val small = BoardFinder.shrink(image.width, image.height, plane.rowStride, image.imageInfo.rotationDegrees) { bytes.get(it) }
        val hint = guide.see(BoardFinder.find(small), small.width.toDouble(), small.height.toDouble(), time)
        picture = Size(small.width.toFloat(), small.height.toFloat())
        corners = guide.corners
        this.hint = hint
    }
}

@Composable
private fun Note(text: String) {
    Text(text, style = Sys.body, color = Color.White, textAlign = TextAlign.Center, modifier = Modifier.padding(horizontal = 32.dp))
}
