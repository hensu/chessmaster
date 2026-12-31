// Chessmaster — GPL-3.0-or-later
package com.hensu.chessmaster

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

enum class AppTab { play, scan, learn, profile }

/**
 * Tab selection plus one navigation stack per tab. The Swift `playPath` (a NavigationPath) is
 * `playNav` here: `router.playNav.push { GameScreen(config) }` is `router.playPath.append(config)`,
 * and `popToRoot()` is `playPath = NavigationPath()`.
 */
class AppRouter {
    var selectedTab: AppTab by mutableStateOf(AppTab.play)
    val playNav = Navigator()
    val learnNav = Navigator()
    val scanNav = Navigator()
    val profileNav = Navigator()

    /** Kept here so a scanned board survives switching tabs. */
    val scanModel by lazy { ScanViewModel() }
    /** The Scan tab was just opened: its screen goes straight to the camera. */
    var scanOpened: Boolean by mutableStateOf(false)

    /** Where the player came from; closing the camera goes back there. */
    var beforeScan = AppTab.play
        private set

    fun openScan() {
        if (selectedTab != AppTab.scan) beforeScan = selectedTab
        selectedTab = AppTab.scan
        scanOpened = true
    }

    companion object { val shared by lazy { AppRouter() } }
}
