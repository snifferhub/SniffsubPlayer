package com.sniffsub.sniff_sub_player

import android.app.PictureInPictureUiState
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import androidx.annotation.RequiresApi
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Surface
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalUriHandler
import com.sniffsub.sniff_sub_player.ui.components.GlassNavigationBar
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.Color
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.createSavedStateHandle
import androidx.lifecycle.viewmodel.CreationExtras
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import com.sniffsub.sniff_sub_player.browser.BrowserActions
import com.sniffsub.sniff_sub_player.browser.BrowserScreen
import com.sniffsub.sniff_sub_player.browser.BrowserViewModel
import com.sniffsub.sniff_sub_player.browser.BrowserWebView
import com.sniffsub.sniff_sub_player.browser.AndroidWebContentFilter
import com.sniffsub.sniff_sub_player.browser.classifyWebResource
import com.sniffsub.sniff_sub_player.adblock.AdRequest
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.SharingStarted
import com.sniffsub.sniff_sub_player.browser.MediaCandidate
import com.sniffsub.sniff_sub_player.browser.MediaKind
import com.sniffsub.sniff_sub_player.browser.rememberBrowserWebViewController
import com.sniffsub.sniff_sub_player.data.AppPreferences
import com.sniffsub.sniff_sub_player.player.PlayerPictureInPicture
import com.sniffsub.sniff_sub_player.player.PlayerScreen
import com.sniffsub.sniff_sub_player.settings.AboutScreen
import com.sniffsub.sniff_sub_player.settings.AdBlockSettingsActions
import com.sniffsub.sniff_sub_player.settings.AdBlockSettingsScreen
import com.sniffsub.sniff_sub_player.settings.BookmarksActions
import com.sniffsub.sniff_sub_player.settings.BookmarksScreen
import com.sniffsub.sniff_sub_player.settings.SettingsActions
import com.sniffsub.sniff_sub_player.settings.SettingsScreen
import com.sniffsub.sniff_sub_player.ui.theme.SniffSubPlayerTheme
import com.sniffsub.sniff_sub_player.updates.AndroidAppUpdateDialog
import com.sniffsub.sniff_sub_player.updates.UpdateStage

class MainActivity : ComponentActivity() {
    private val pictureInPicture by lazy { PlayerPictureInPicture(this) }

    private val appContainer: AppContainer
        get() = (application as SniffSubPlayerApplication).container

    private val browserViewModel: BrowserViewModel by viewModels {
        BrowserViewModelFactory(appContainer)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            SniffSubPlayerTheme {
                SniffSubPlayerApp(
                    container = appContainer,
                    browserViewModel = browserViewModel,
                    pictureInPicture = pictureInPicture,
                )
            }
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            pictureInPicture.enterOnUserLeave()
        }
    }

    @RequiresApi(Build.VERSION_CODES.S)
    override fun onPictureInPictureUiStateChanged(pipState: PictureInPictureUiState) {
        super.onPictureInPictureUiStateChanged(pipState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM && pipState.isTransitioningToPip) {
            pictureInPicture.isShowing = true
        }
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pictureInPicture.isShowing = isInPictureInPictureMode
    }
}

@Composable
private fun SniffSubPlayerApp(
    container: AppContainer,
    browserViewModel: BrowserViewModel,
    pictureInPicture: PlayerPictureInPicture,
) {
    val navController = rememberNavController()
    val backStackEntry by navController.currentBackStackEntryAsState()
    val currentRoute = backStackEntry?.destination?.route ?: BROWSER_ROUTE
    val coroutineScope = rememberCoroutineScope()
    val browserState by browserViewModel.uiState.collectAsState()
    val preferences by container.preferencesRepository.values.collectAsState(
        initial = AppPreferences(),
    )
    val adBlockState by container.adBlockRepository.state.collectAsState()
    val updateState by container.appUpdateManager.state.collectAsState()
    var showUpdateDialog by remember { mutableStateOf(false) }
    val webViewController = rememberBrowserWebViewController()
    val contentFilter = remember(container.adBlockRepository, coroutineScope) {
        object : AndroidWebContentFilter {
            override val rulesRevision = container.adBlockRepository.state.map { it.rulesRevision }
                .stateIn(coroutineScope, SharingStarted.Eagerly, 0L)
            override fun selectors(pageUrl: String) = container.adBlockRepository.selectors(pageUrl)
            override fun blocks(request: android.webkit.WebResourceRequest, pageUrl: String): Boolean =
                container.adBlockRepository.blocks(
                    AdRequest(request.url.toString(), pageUrl, classifyWebResource(request)),
                )
        }
    }
    val messageController = remember { UiMessageController() }
    val globalMessage by messageController.message.collectAsState()
    val actionExecutor = remember(coroutineScope, messageController) {
        SafeUiActionExecutor(coroutineScope, messageController::show)
    }
    val focusManager = LocalFocusManager.current
    val uriHandler = LocalUriHandler.current
    val keyboardVisible = WindowInsets.ime.getBottom(LocalDensity.current) > 0
    var selectedCandidate by rememberSaveable(stateSaver = listSaver<MediaCandidate?, Any>(
        save = { candidate -> candidate?.let {
            listOf(it.url, it.kind.name, it.source, it.pageUrl, it.referer, it.userAgent, it.detectedAtEpochMs)
        } ?: emptyList() },
        restore = { if (it.isEmpty()) null else MediaCandidate(
            it[0] as String, MediaKind.valueOf(it[1] as String), it[2] as String,
            it[3] as String, it[4] as String, it[5] as String, it[6] as Long,
        ) },
    )) { mutableStateOf<MediaCandidate?>(null) }

    LaunchedEffect(currentRoute) {
        if (currentRoute != SETTINGS_ROUTE) showUpdateDialog = false
        if (currentRoute != BROWSER_ROUTE) browserViewModel.stopSniff()
    }

    LaunchedEffect(container.adBlockRepository, actionExecutor) {
        actionExecutor.execute("广告拦截设置加载失败") {
            container.adBlockRepository.restore()
        }
    }

    Box(modifier = Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
        Box(Modifier.fillMaxSize()) {
            BrowserScreen(
                modifier = Modifier
                    // Keep the page alive, but hide all browser chrome outside its route.
                    .drawWithContent { if (currentRoute == BROWSER_ROUTE) drawContent() }
                    .then(if (currentRoute == BROWSER_ROUTE) Modifier else Modifier.clearAndSetSemantics {}),
                state = browserState,
                isActive = currentRoute == BROWSER_ROUTE,
                showSniffMenuItem = false,
                snackbarHostModifier = Modifier
                    .navigationBarsPadding()
                    .padding(bottom = if (keyboardVisible) 0.dp else 96.dp),
                accentArgb = preferences.accentArgb,
                actions = BrowserActions(
                    onToggleBookmark = browserViewModel::toggleBookmark,
                    onBack = webViewController::goBack,
                    onForward = webViewController::goForward,
                    onReload = {
                        browserViewModel.prepareReload()
                        webViewController.reload()
                    },
                    onSubmitAddress = { input ->
                        browserViewModel.submitAddress(input)?.let(webViewController::loadUrl)
                    },
                    onRequestSniff = browserViewModel::requestSniff,
                    onDismissCandidates = browserViewModel::dismissCandidateSheet,
                    onClearCandidates = browserViewModel::clearCandidates,
                    onOpenCandidate = { candidate ->
                        selectedCandidate = candidate
                        navController.navigate(PLAYER_ROUTE)
                    },
                    onConsumeTransientMessage = browserViewModel::clearTransientMessage,
                ),
                webViewContent = {
                    BrowserWebView(
                        state = browserState,
                        viewModel = browserViewModel.session,
                        contentFilter = contentFilter,
                        controller = webViewController,
                        isActive = currentRoute == BROWSER_ROUTE,
                        modifier = Modifier.fillMaxSize(),
                    )
                },
            )

            NavHost(
                navController = navController,
                startDestination = BROWSER_ROUTE,
                enterTransition = { EnterTransition.None },
                exitTransition = { ExitTransition.None },
                popEnterTransition = { EnterTransition.None },
                popExitTransition = { ExitTransition.None },
                // The empty browser destination must not cover the persistent WebView.
                modifier = Modifier
                    .fillMaxSize()
                    .zIndex(if (currentRoute == BROWSER_ROUTE) -1f else 1f),
            ) {
                composable(BROWSER_ROUTE) { }
                composable(SETTINGS_ROUTE) {
                    Surface(modifier = Modifier.fillMaxSize()) {
                        SettingsScreen(
                            preferences = preferences,
                            showBack = false,
                            bottomContentPadding = 96.dp,
                            updateSummary = when (updateState.stage) {
                                UpdateStage.CHECKING -> "检查中…"
                                UpdateStage.DOWNLOADING -> "正在下载"
                                UpdateStage.VERIFYING -> "正在校验"
                                UpdateStage.READY -> "更新已就绪"
                                else -> BuildIdentity.displayVersion
                            },
                            actions = SettingsActions(
                                onBack = { navController.popBackStack() },
                                onUserAgentSelected = { value ->
                                    actionExecutor.launch("User Agent 更新失败") {
                                        container.preferencesEditor.setUserAgent(value)
                                    }
                                },
                                onAccentSelected = { value ->
                                    actionExecutor.launch("进度条颜色更新失败") {
                                        container.preferencesEditor.setAccent(value)
                                    }
                                },
                                onResetAccent = {
                                    actionExecutor.launch("进度条颜色重置失败") {
                                        container.preferencesEditor.resetAccent()
                                    }
                                },
                                onOpenBookmarks = { navController.navigate(BOOKMARKS_ROUTE) },
                                onOpenAdBlock = { navController.navigate(AD_BLOCK_ROUTE) },
                                onCheckForUpdates = {
                                    showUpdateDialog = true
                                    container.appUpdateManager.check()
                                },
                                onOpenAbout = { navController.navigate(ABOUT_ROUTE) },
                            ),
                        )
                    }
                }
                composable(BOOKMARKS_ROUTE) {
                    Surface(modifier = Modifier.fillMaxSize().padding(bottom = 96.dp)) {
                        BookmarksScreen(
                            bookmarks = preferences.bookmarks,
                            actions = BookmarksActions(
                                onBack = { navController.popBackStack() },
                                onOpenBookmark = { bookmark ->
                                    browserViewModel.submitAddress(bookmark.url)
                                        ?.let(webViewController::loadUrl)
                                    navController.popBackStack(BROWSER_ROUTE, inclusive = false)
                                },
                                onDeleteBookmark = { bookmark ->
                                    actionExecutor.launch("删除收藏失败") {
                                        container.preferencesEditor.removeBookmark(bookmark.id)
                                    }
                                },
                            ),
                        )
                    }
                }
                composable(ABOUT_ROUTE) {
                    Surface(modifier = Modifier.fillMaxSize().padding(bottom = 96.dp)) {
                        AboutScreen(
                            version = BuildIdentity.displayVersion,
                            onBack = { navController.popBackStack() },
                            onOpenLink = { url ->
                                actionExecutor.launch("无法打开链接") { uriHandler.openUri(url) }
                            },
                        )
                    }
                }
                composable(AD_BLOCK_ROUTE) {
                    Surface(modifier = Modifier.fillMaxSize().padding(bottom = 96.dp)) {
                        AdBlockSettingsScreen(
                            state = adBlockState,
                            actions = AdBlockSettingsActions(
                                onBack = { navController.popBackStack() },
                                onSetEnabled = { enabled ->
                                    actionExecutor.launch("广告拦截开关更新失败") {
                                        container.adBlockRepository.setEnabled(enabled)
                                        val current = container.adBlockRepository.state.value
                                        if (
                                            enabled &&
                                            (current.convertedRulesCount == 0 || current.lastUpdatedAtEpochMs == null || current.configurationNeedsUpdate) &&
                                            current.subscriptions.any { it.enabled }
                                        ) {
                                            container.adBlockRepository.refresh().getOrThrow()
                                        }
                                    }
                                },
                                onSetAutomaticUpdatesEnabled = { enabled ->
                                    actionExecutor.launch("自动更新开关更新失败") {
                                        container.adBlockRepository.setAutomaticUpdatesEnabled(enabled)
                                    }
                                },
                                onSetSubscriptionEnabled = { id, enabled ->
                                    actionExecutor.launch("订阅开关更新失败") {
                                        container.adBlockRepository.setSubscriptionEnabled(id, enabled)
                                    }
                                },
                                onAddSubscription = { url ->
                                    actionExecutor.execute(
                                        fallbackMessage = "添加订阅失败",
                                        publishError = false,
                                    ) {
                                        container.adBlockRepository.addSubscription(url).getOrThrow()
                                    }
                                },
                                onRemoveSubscription = { id ->
                                    actionExecutor.launch("删除订阅失败") {
                                        container.adBlockRepository.removeSubscription(id)
                                    }
                                },
                                onRefresh = {
                                    actionExecutor.launch("广告规则更新失败") {
                                        container.adBlockRepository.refresh().getOrThrow()
                                    }
                                },
                            ),
                        )
                    }
                }
                composable(
                    PLAYER_ROUTE,
                    enterTransition = { EnterTransition.None },
                    exitTransition = { ExitTransition.None },
                    popEnterTransition = { EnterTransition.None },
                    popExitTransition = { ExitTransition.None },
                ) {
                    val candidate = selectedCandidate
                    if (candidate == null) {
                        LaunchedEffect(Unit) { navController.popBackStack() }
                    } else {
                        PlayerScreen(
                            candidate = candidate,
                            progressColor = Color(preferences.accentArgb),
                            subtitleRepository = container.subtitleRepository,
                            pictureInPicture = pictureInPicture,
                            onBack = {
                                navController.popBackStack()
                            },
                        )
                    }
                }
            }

        }

        AnimatedVisibility(
            visible = currentRoute != PLAYER_ROUTE && !keyboardVisible,
            enter = fadeIn() + slideInVertically { it / 2 },
            exit = fadeOut() + slideOutVertically { it / 2 },
            modifier = Modifier.align(Alignment.BottomCenter).zIndex(2f),
        ) {
            GlassNavigationBar(
                browserSelected = currentRoute == BROWSER_ROUTE,
                sniffEnabled = currentRoute == BROWSER_ROUTE && !browserState.loading &&
                    browserState.currentPageUrl.ifBlank { browserState.address }.isNotBlank(),
                onBrowser = {
                    focusManager.clearFocus()
                    browserViewModel.dismissCandidateSheet()
                    navController.popBackStack(BROWSER_ROUTE, inclusive = false)
                },
                onSettings = {
                    focusManager.clearFocus()
                    browserViewModel.dismissCandidateSheet()
                    if (currentRoute != SETTINGS_ROUTE) {
                        navController.navigate(SETTINGS_ROUTE) {
                            popUpTo(BROWSER_ROUTE)
                            launchSingleTop = true
                        }
                    }
                },
                onSniff = {
                    focusManager.clearFocus()
                    browserViewModel.requestSniff()
                },
                modifier = Modifier.navigationBarsPadding().padding(horizontal = 16.dp, vertical = 12.dp)
                    .widthIn(max = 520.dp).fillMaxWidth(),
            )
        }

        // PlayerScreen handles its own subtitle panel before leaving playback.
        BackHandler(enabled = currentRoute != BROWSER_ROUTE && currentRoute != PLAYER_ROUTE) {
            navController.popBackStack()
        }

        if (!pictureInPicture.isShowing) {
            UiMessageHost(
                message = globalMessage,
                onConsumed = messageController::consume,
                modifier = Modifier
                    .zIndex(3f)
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(horizontal = 16.dp, vertical = if (currentRoute == PLAYER_ROUTE) 16.dp else 96.dp),
            )
        }
        if (showUpdateDialog && currentRoute == SETTINGS_ROUTE) {
            AndroidAppUpdateDialog(
                state = updateState,
                currentVersion = BuildIdentity.displayVersion,
                manager = container.appUpdateManager,
                verifier = container.appUpdateVerifier,
                onDismiss = { showUpdateDialog = false },
            )
        }
    }
}

private class BrowserViewModelFactory(
    private val container: AppContainer,
) : ViewModelProvider.Factory {
    @Suppress("UNCHECKED_CAST")
    override fun <T : ViewModel> create(modelClass: Class<T>): T {
        require(modelClass.isAssignableFrom(BrowserViewModel::class.java))
        return BrowserViewModel(container.preferencesRepository) as T
    }

    @Suppress("UNCHECKED_CAST")
    override fun <T : ViewModel> create(modelClass: Class<T>, extras: CreationExtras): T {
        require(modelClass.isAssignableFrom(BrowserViewModel::class.java))
        return BrowserViewModel(container.preferencesRepository, savedStateHandle = extras.createSavedStateHandle()) as T
    }
}

private const val BROWSER_ROUTE = "browser"
private const val SETTINGS_ROUTE = "settings"
private const val ABOUT_ROUTE = "about"
private const val BOOKMARKS_ROUTE = "bookmarks"
private const val AD_BLOCK_ROUTE = "ad-block"
private const val PLAYER_ROUTE = "player"
