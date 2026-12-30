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
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.view.LifecycleCameraController
import androidx.camera.view.PreviewView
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import java.io.File

/**
 * Our own camera screen, because camera apps have no way to the photo
 * library. One tap takes the picture and hands it over with its source
 * ("camera" or "library").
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
    val controller = remember {
        LifecycleCameraController(context).apply {
            setEnabledUseCases(LifecycleCameraController.IMAGE_CAPTURE)
            cameraSelector = CameraSelector.DEFAULT_BACK_CAMERA
        }
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        allowed = it
        asked = true
    }
    val library = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri: Uri? ->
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
    DisposableEffect(Unit) { onDispose { controller.unbind() } }

    val ready = allowed && available
    fun capture() {
        if (!ready || capturing) return
        capturing = true
        val file = File(File(context.cacheDir, "shared").apply { mkdirs() }, "board.jpg")
        controller.takePicture(ImageCapture.OutputFileOptions.Builder(file).build(), ContextCompat.getMainExecutor(context),
            object : ImageCapture.OnImageSavedCallback {
                override fun onImageSaved(result: ImageCapture.OutputFileResults) = onPhoto(Uri.fromFile(file), "camera")
                // A failed shot just leaves the camera open for another try.
                override fun onError(e: ImageCaptureException) { capturing = false }
            })
    }

    Column(Modifier.fillMaxSize().background(Color.Black).safeDrawingPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
            Box(Modifier.size(48.dp).clip(CircleShape).clickable { onClose() }, contentAlignment = Alignment.Center) {
                Icon(Icons.Rounded.Close, contentDescription = "Close camera", tint = Color.White)
            }
        }
        Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
            when {
                ready -> AndroidView(
                    // The whole picture, not a crop: what is on screen is what gets read.
                    factory = { PreviewView(it).apply { scaleType = PreviewView.ScaleType.FIT_CENTER; this.controller = controller } },
                    modifier = Modifier.fillMaxSize(),
                )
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
            Text("Get all 64 squares in view", style = Sys.subheadline.weight(FontWeight.Medium), color = Color.White)
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                Column(
                    Modifier.size(76.dp, 60.dp).clip(CircleShape)
                        .clickable { library.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }
                        .semantics(mergeDescendants = true) { contentDescription = "Choose a photo" },
                    horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center,
                ) {
                    Icon(Icons.Rounded.PhotoLibrary, contentDescription = null, tint = Color.White, modifier = Modifier.size(28.dp))
                    Text("Library", style = Sys.caption, color = Color.White)
                }
                Box(
                    Modifier.size(74.dp).alpha(if (ready && !capturing) 1f else 0.35f).border(3.dp, Color.White, CircleShape).padding(5.dp)
                        .clip(CircleShape).background(Color.White).clickable(enabled = ready && !capturing) { capture() }
                        .semantics { contentDescription = "Take photo" },
                )
                Spacer(Modifier.size(76.dp, 60.dp))
            }
            Text("OpenAI reads the photo. We don't keep it.", style = Sys.caption, color = Color.White.copy(alpha = 0.6f))
        }
    }
}

@Composable
private fun Note(text: String) {
    Text(text, style = Sys.body, color = Color.White, textAlign = TextAlign.Center, modifier = Modifier.padding(horizontal = 32.dp))
}
