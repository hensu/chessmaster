// Chessmaster — GPL-3.0-or-later
package com.hensu.chessmaster

import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.CenterFocusStrong
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.PhotoCamera
import androidx.compose.material.icons.outlined.ThumbDown
import androidx.compose.material.icons.outlined.ThumbUp
import androidx.compose.material.icons.rounded.ThumbDown
import androidx.compose.material.icons.rounded.ThumbUp
import androidx.compose.material.icons.automirrored.rounded.RotateRight
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp

/**
 * Paid: a picture of any board in, the best move out (or every move that is
 * equally strong). The player checks the board in between, because photos
 * get misread. The Scan tab: opening it goes straight to the camera.
 */
@Composable
fun ScanScreen() {
    val container = DependencyContainer.shared
    val router = AppRouter.shared
    val model = router.scanModel
    var paywallSource by remember { mutableStateOf<String?>(null) }
    var showCamera by remember { mutableStateOf(false) }

    val startScan = { if (container.entitlements.isPremium) showCamera = true else paywallSource = "board_scan" }
    /** Unless a board is already on screen. Free players get the intro instead. */
    fun openCamera() {
        if (container.entitlements.isPremium && model.setup == null && !model.reading) showCamera = true
    }

    LaunchedEffect(router.scanOpened) {
        if (!router.scanOpened) return@LaunchedEffect
        router.scanOpened = false
        model.track("opened", "source" to "tab")
        openCamera()
    }

    DisposableEffect(Unit) {
        // --preview-scan=<FEN placement>: a read board without the backend;
        // --preview-scan-photo=<path>: the picture shown next to it.
        if (BuildConfig.DEBUG) {
            App.arguments.firstOrNull { it.startsWith("--preview-scan=") }?.let {
                model.load(BoardScan(placement = it.removePrefix("--preview-scan="), viewedFrom = "white",
                                     colorsOff = App.arguments.contains("--preview-scan-colors-off")))
            }
            App.arguments.firstOrNull { it.startsWith("--preview-scan-photo=") }?.let {
                model.previewPhoto(it.removePrefix("--preview-scan-photo="))
            }
        }
        onDispose { model.stop() }
    }

    ScreenScaffold(
        "Scan Your Board",
        modifier = Modifier.trackScreen("BoardScan"),
        leading = if (model.setup == null && model.photo == null) null else ({
            Box(Modifier.size(40.dp).clip(CircleShape).clickable { model.discard(); openCamera() }, contentAlignment = Alignment.Center) {
                Icon(Icons.Rounded.Close, contentDescription = "Discard scan", tint = Sys.primary)
            }
        }),
        trailing = {
            if (model.setup != null) Box(Modifier.size(40.dp).clip(CircleShape).clickable { startScan() }, contentAlignment = Alignment.Center) {
                Icon(Icons.Rounded.PhotoCamera, contentDescription = "New photo", tint = Sys.primary)
            }
        },
    ) {
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            if (model.setup != null) ScanBoard(model) { paywallSource = it }
            else ScanIntro(model, startScan, onUpgrade = { paywallSource = it })
        }
    }

    if (showCamera) FullScreenCover(onDismiss = { showCamera = false }, dismissable = true) {
        BoardCameraScreen(onClose = { showCamera = false }) { uri, source ->
            showCamera = false
            model.read(uri, source)
        }
    }

    paywallSource?.let { source -> Sheet(onDismiss = { paywallSource = null }) {
        AppPaywall(source = source, onClose = { paywallSource = null })
    } }
}

// MARK: - Before a photo

@Composable
private fun ScanIntro(model: ScanViewModel, startScan: () -> Unit, onUpgrade: (String) -> Unit) {
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        val photo = model.photo
        if (photo != null) {
            Image(photo.asImageBitmap(), contentDescription = null, contentScale = ContentScale.Fit,
                  modifier = Modifier.heightIn(max = 320.dp).clip(RoundedCornerShape(14.dp)))
        } else {
            Icon(Icons.Rounded.CenterFocusStrong, contentDescription = null, tint = Sys.green,
                 modifier = Modifier.padding(top = 36.dp).size(72.dp))
        }
        if (model.reading) {
            CircularProgressIndicator(color = Sys.green, modifier = Modifier.size(28.dp))
            Text("Reading the board…", style = Sys.subheadline, color = Sys.secondary)
            ScanSpeedNudge(model, onUpgrade)
        } else {
            val message = model.message
            if (message != null) {
                Text(message, style = Sys.subheadline, color = Sys.orange, textAlign = TextAlign.Center)
            } else {
                Text("Snap a real board, a book diagram or a screenshot, and get the strongest move.",
                     style = Sys.headline, color = Sys.primary, textAlign = TextAlign.Center)
                Text("Take it from above with all 64 squares in view.",
                     style = Sys.subheadline, color = Sys.secondary, textAlign = TextAlign.Center)
            }
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (model.limitReached) ScanButton("Upgrade to Diamond", CrownFill, Sys.blue, onClick = { onUpgrade("board_scan_limit") })
                ScanButton("Scan a board", Icons.Rounded.PhotoCamera, onClick = startScan)
            }
            Text("Your photo is sent to OpenAI to read the board. We don't keep it. For study and practice, not for use during a game against someone.",
                 style = Sys.caption, color = Sys.secondary, textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun ScanButton(
    text: String, icon: ImageVector? = null, color: Color = Sys.green,
    enabled: Boolean = true, busy: Boolean = false, onClick: () -> Unit,
) {
    Row(
        Modifier.fillMaxWidth().height(50.dp).clip(CircleShape)
            .background(if (enabled) color else Sys.tertiaryFill)
            .clickable(enabled = enabled && !busy) { onClick() },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
    ) {
        val tint = if (enabled) Color.White else Sys.secondary
        if (busy) CircularProgressIndicator(color = tint, modifier = Modifier.size(22.dp))
        else {
            if (icon != null) Icon(icon, contentDescription = null, tint = tint, modifier = Modifier.size(20.dp))
            Text(text, style = Sys.headline, color = tint)
        }
    }
}

/** Platinum reads on the normal lane; Diamond's first 100 a month are fast. */
@Composable
private fun ScanSpeedNudge(model: ScanViewModel, onUpgrade: (String) -> Unit) {
    if (DependencyContainer.shared.entitlements.plan != Plan.platinum) return
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Sys.secondaryGroupedBackground)
            .clickable { model.track("speed_tapped"); onUpgrade("board_scan_speed") }.padding(vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Rounded.Bolt, contentDescription = null, tint = Sys.blue, modifier = Modifier.size(20.dp))
        Text("Get 2× faster scans with Diamond", style = Sys.subheadline.weight(FontWeight.Medium), color = Sys.blue)
    }
}

// MARK: - The board

@Composable
private fun ScanBoard(model: ScanViewModel, onUpgrade: (String) -> Unit) {
    if (model.suggestions.isEmpty()) Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        model.photo?.let {
            Image(it.asImageBitmap(), contentDescription = null, contentScale = ContentScale.Crop,
                  modifier = Modifier.size(84.dp).clip(RoundedCornerShape(10.dp)))
        }
        val problem = model.problemText
        if (problem != null) Text("⚠️ $problem", style = Sys.subheadline.weight(FontWeight.SemiBold), color = Sys.red)
        else Text("Does this match your board? Tap a square to fix it.", style = Sys.subheadline, color = Sys.secondary)
    }

    if (model.colorsOff) Text("Board looks a quarter turn off. Next time, put a light square at each player's bottom right. Photo from the side? Tap Turn board.", style = Sys.footnote, color = Sys.secondary)

    Box {
        BoardView(
            pieces = model.setup?.boardPieces ?: emptyList(),
            orientation = model.orientation,
            arrows = model.arrows,
            interactive = false,
        )
        ScanSquarePicker(model)
    }

    if (model.suggestions.isNotEmpty()) ScanResult(model)

    if (model.selected != null) {
        ScanPalette(model)
    } else {
        ScanChoice("To move", model.sideToMove) { model.sideToMove = it }
        ScanChoice("Photo taken from", model.bottomSide) { model.bottomSide = it }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
            Row(Modifier.clip(RoundedCornerShape(8.dp)).clickable { model.turnBoard() }.padding(vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.AutoMirrored.Rounded.RotateRight, contentDescription = null, tint = Sys.green, modifier = Modifier.size(20.dp))
                Text("Turn board", style = Sys.subheadline.weight(FontWeight.Medium), color = Sys.green)
            }
        }
    }
    ScanSpeedNudge(model, onUpgrade)
    model.remaining?.takeIf { it <= 25 }?.let {
        Text("$it ${if (it == 1) "scan" else "scans"} left this month", style = Sys.caption, color = Sys.secondary)
    }

    val message = model.message
    if (message != null) Text(message, style = Sys.headline, color = Sys.primary)

    if (model.suggestions.isEmpty()) {
        ScanButton(model.findTitle, enabled = model.problemText == null, busy = model.thinking) { model.findBestMove() }
    }
}

@Composable
private fun ScanChoice(title: String, selection: Piece.Color, onSelect: (Piece.Color) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(title, style = Sys.subheadline.weight(FontWeight.Medium), color = Sys.primary, modifier = Modifier.weight(1f))
        Box(Modifier.width(170.dp)) {
            FriendLobbySegmented(listOf("white" to "White", "black" to "Black"), selection.name) {
                onSelect(Piece.Color.valueOf(it))
            }
        }
    }
}

@Composable
private fun ScanSquarePicker(model: ScanViewModel) {
    val orientation by rememberUpdatedState(model.orientation)
    BoxWithConstraints(
        Modifier.fillMaxWidth().aspectRatio(1f).pointerInput(Unit) {
            detectTapGestures { tap ->
                val square = SquareGeometry.square(tap, size.width / 8f, orientation)
                model.selected = if (square == model.selected) null else square
            }
        }
    ) {
        val side = maxWidth / 8
        model.selected?.let { selected ->
            val (x, y) = SquareGeometry.gridCoordinates(selected, model.orientation)
            Box(Modifier.offset(side * x, side * y).size(side).border(3.dp, Sys.green))
        }
    }
}

/** What should be on the selected square. */
@Composable
private fun ScanPalette(model: ScanViewModel) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        for (color in Piece.Color.entries) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                for (kind in Piece.Kind.entries.reversed()) {
                    Box(
                        Modifier.weight(1f).height(44.dp).clip(RoundedCornerShape(8.dp))
                            .background(BoardTheme.brown.darkSquare)
                            .clickable { model.setSelected(BoardSetup.Man(kind, color)) }
                            .semantics { contentDescription = "Put ${ScanViewModel.name(color)} ${ScanViewModel.name(kind)}" },
                        contentAlignment = Alignment.Center,
                    ) { PieceImage(kind, color, Modifier.size(40.dp)) }
                }
            }
        }
        Row(Modifier.fillMaxWidth()) {
            ToolbarButton("Empty square", color = Sys.primary) { model.setSelected(null) }
            Spacer(Modifier.weight(1f))
            ToolbarButton("Cancel", color = Sys.primary) { model.selected = null }
        }
    }
}

@Composable
private fun ScanResult(model: ScanViewModel) {
    Column(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(Sys.secondaryGroupedBackground)
            .padding(14.dp).testTag("scanResult"),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(if (model.suggestions.size == 1) "Best move" else "${model.suggestions.size} equally strong moves",
             style = Sys.headline, color = Sys.primary)
        for (move in model.suggestions) {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(move.san, style = Sys.title2.bold(), color = Sys.green, modifier = Modifier.widthIn(min = 70.dp))
                    Text(move.detail, style = Sys.subheadline, color = Sys.primary)
                }
                move.reason?.let { Text(it, style = Sys.subheadline, color = Sys.primary) }
                move.reply?.let { Text("••• $it", style = Sys.subheadline, color = Sys.orange) }
            }
        }
        model.evaluation?.let { Text(it, style = Sys.subheadline, color = Sys.secondary) }
        if (model.suggestions.any { it.isCastling }) {
            Text("Castling only works if the king and that rook haven't moved yet.", style = Sys.caption, color = Sys.secondary)
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(Sys.secondary.copy(alpha = 0.25f)))
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally,
               verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Crossfade(model.liked != null, Modifier.fillMaxWidth(), label = "thanks") { rated ->
                Text(if (rated) "Thanks for the feedback!" else "Was this helpful?", style = Sys.subheadline,
                     color = Sys.secondary, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
            }
            Row(horizontalArrangement = Arrangement.spacedBy(36.dp)) {
                ScanThumb(model, up = true)
                ScanThumb(model, up = false)
            }
        }
    }
}

/** The chosen thumb fills, bounces and grows; the other one fades back. */
@Composable
private fun ScanThumb(model: ScanViewModel, up: Boolean) {
    val haptics = LocalHapticFeedback.current
    val chosen = model.liked == up
    val bounce = spring<Float>(dampingRatio = 0.3f, stiffness = Spring.StiffnessMediumLow)
    val scale by animateFloatAsState(if (chosen) 1.3f else 1f, bounce, label = "scale")
    val tilt by animateFloatAsState(if (!chosen) 0f else if (up) -12f else 12f, bounce, label = "tilt")
    val alpha by animateFloatAsState(if (model.liked == !up) 0.25f else 1f, label = "alpha")
    Box(
        Modifier.size(64.dp).graphicsLayer { scaleX = scale; scaleY = scale; rotationZ = tilt; this.alpha = alpha }
            .clip(CircleShape).clickable(enabled = model.liked == null) {
                haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                model.rate(up)
            },
        contentAlignment = Alignment.Center,
    ) {
        Icon(if (up) { if (chosen) Icons.Rounded.ThumbUp else Icons.Outlined.ThumbUp }
             else { if (chosen) Icons.Rounded.ThumbDown else Icons.Outlined.ThumbDown },
             contentDescription = if (up) "Thumbs up" else "Thumbs down",
             tint = if (up) Sys.green else Sys.red, modifier = Modifier.size(38.dp))
    }
}
