@file:OptIn(kotlinx.cinterop.ExperimentalForeignApi::class)

package com.sniffsub.sniff_sub_player.browser

import com.sniffsub.composeapp.resources.Res
import com.sniffsub.sniff_sub_player.data.AppPreferences
import com.sniffsub.sniff_sub_player.data.IosAppPreferencesRepository
import com.sniffsub.sniff_sub_player.data.PreferencesEditor
import com.sniffsub.sniff_sub_player.platform.localizedError
import com.sniffsub.sniff_sub_player.platform.localizedString
import com.sniffsub.sniff_sub_player.settings.USER_AGENT_OPTIONS
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import platform.UIKit.UIColor
import platform.UIKit.UIViewController
import platform.UIKit.systemBackgroundColor
import platform.WebKit.WKWebView

/** SwiftUI owns presentation; Kotlin owns browser sessions, preferences and WebKit integration. */
interface IosBrowserCallbacks {
    fun stateChanged(state: BrowserUiState, tabs: BrowserTabsState, preferences: AppPreferences)
    fun reportError(message: String)
    fun configureWebView(view: WKWebView, onReady: () -> Unit)
}

class IosBrowserHost {
    private val scope = MainScope()
    private val preferences = IosAppPreferencesRepository()
    private val editor = PreferencesEditor(preferences)
    private val workspace = BrowserWorkspace(scope, preferences)
    private var callbacks: IosBrowserCallbacks? = null
    private val controllers = mutableMapOf<String, IosWebViewController>()
    private val observations = mutableMapOf<String, Job>()
    private val activity = MutableStateFlow(false)
    private val viewRevision = MutableStateFlow(0L)
    private var filterRevision = 0L
    private var script: String? = null
    private var started = false
    private var closed = false
    private var container: BrowserContainerController? = null

    fun currentState(): BrowserUiState = workspace.uiState.value
    fun currentTabs(): BrowserTabsState = workspace.tabs.value
    fun currentPreferences(): AppPreferences = preferences.values.value
    fun userAgentOptions() = USER_AGENT_OPTIONS.map { option ->
        if (option.value.isEmpty()) option.copy(name = localizedString("Device Default")) else option
    }

    fun start(callbacks: IosBrowserCallbacks) {
        check(!closed)
        this.callbacks = callbacks
        if (started) return
        started = true
        scope.launch {
            combine(workspace.uiState, workspace.tabs, preferences.values) { state, tabs, settings ->
                Triple(state, tabs, settings)
            }.collect { (state, tabs, settings) ->
                this@IosBrowserHost.callbacks?.stateChanged(state, tabs, settings)
            }
        }
        scope.launch {
            workspace.tabs.map { state -> state.tabs.map { it.id } }.distinctUntilChanged()
                .collect { syncWebViews() }
        }
        preferences.migrationFailure()?.let { callbacks.reportError(it) }
        scope.launch {
            try {
                script = Res.readBytes("files/sniffer.js").decodeToString()
                viewRevision.value++
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                val message = localizedError("Couldn’t load the media detection script.", error)
                this@IosBrowserHost.callbacks?.reportError(message)
            }
        }
        scope.launch {
            activity.collectLatest { visible ->
                if (visible) {
                    while (true) {
                        controllers[workspace.tabs.value.selectedId]?.sampleNavigation()
                        delay(100)
                    }
                }
            }
        }
    }

    fun createViewController(): UIViewController = container ?: BrowserContainerController().also {
        container = it
        it.view.backgroundColor = UIColor.systemBackgroundColor
        syncWebViews()
    }

    fun setActive(value: Boolean) {
        if (activity.value == value) return
        activity.value = value
        if (!value) workspace.stopAllSniffing()
    }

    fun setFilterRevision(value: Long) {
        if (filterRevision == value) return
        filterRevision = value
        viewRevision.value++
    }

    fun loadAddress(address: String) {
        workspace.activeSession.submitAddress(address)?.let { url ->
            controllers[workspace.tabs.value.selectedId]?.let { controller ->
                controller.prepareForUserNavigation()
                controller.loadUrl(url)
            }
        }
    }

    fun goBack() {
        controllers[workspace.tabs.value.selectedId]?.let { it.prepareForUserNavigation(); it.goBack() }
    }
    fun goForward() {
        controllers[workspace.tabs.value.selectedId]?.let { it.prepareForUserNavigation(); it.goForward() }
    }
    fun reload() {
        controllers[workspace.tabs.value.selectedId]?.prepareForUserNavigation()
        workspace.activeSession.prepareReload()
        controllers[workspace.tabs.value.selectedId]?.reload()
    }
    fun stopLoading() { controllers[workspace.tabs.value.selectedId]?.stopLoading() }
    fun requestSniff() {
        // A visible browser can be tapped before the scene observer catches up. An explicit
        // sniff request must not be discarded because the last applied activity was stale.
        activity.value = true
        workspace.activeSession.requestSniff()
    }
    fun dismissCandidates() = workspace.activeSession.dismissCandidateSheet()
    fun clearCandidates() = workspace.activeSession.clearCandidates()
    fun stopSniffing() = workspace.stopAllSniffing()
    fun toggleBookmark() = workspace.activeSession.toggleBookmark()
    fun clearMessage() = workspace.activeSession.clearTransientMessage()
    fun addTab() = workspace.addTab()
    fun selectTab(id: String) = workspace.selectTab(id)
    fun closeTab(id: String) = workspace.closeTab(id)
    fun setUserAgent(value: String) = edit { editor.setUserAgent(value) }
    fun setPlayerAccent(value: Long) = edit { editor.setAccent(value) }
    fun resetPlayerAccent() = edit { editor.resetAccent() }
    fun removeBookmark(id: String) = edit { editor.removeBookmark(id) }

    fun close() {
        if (closed) return
        closed = true
        callbacks = null
        workspace.close()
        scope.cancel()
        observations.clear()
        controllers.values.forEach { it.release() }
        controllers.clear()
        container = null
    }

    private fun edit(action: suspend () -> Unit) {
        scope.launch {
            try { action() }
            catch (cancelled: CancellationException) { throw cancelled }
            catch (error: Exception) { callbacks?.reportError(localizedError("Couldn’t update settings.", error)) }
        }
    }

    private fun syncWebViews() {
        if (closed) return
        val parent = container ?: return
        val tabs = workspace.tabs.value
        val removed = controllers.keys - tabs.tabs.map { it.id }.toSet()
        removed.forEach {
            observations.remove(it)?.cancel()
            controllers.remove(it)?.release()
        }
        tabs.tabs.forEach { tab ->
            val session = workspace.session(tab.id)
            val controller = controllers.getOrPut(tab.id) {
                IosWebViewController(session) { view, ready ->
                    val delegate = callbacks
                    if (delegate == null) ready() else delegate.configureWebView(view, ready)
                }
            }
            observations.getOrPut(tab.id) {
                scope.launch {
                    // This is the only state-application path for this view. Tab metadata only
                    // manages controller membership; it must not apply the same state twice.
                    combine(
                        session.uiState, activity, viewRevision,
                        workspace.tabs.map { it.selectedId }.distinctUntilChanged(),
                    ) { state, active, _, selectedId ->
                        Triple(state, tab.id == selectedId, active)
                    }
                        .collect { (state, selected, active) ->
                            controller.update(
                                parent.view, state, selected, active && selected, filterRevision, script,
                            )
                        }
                }
            }
        }
    }
}

private class BrowserContainerController : UIViewController(nibName = null, bundle = null)
