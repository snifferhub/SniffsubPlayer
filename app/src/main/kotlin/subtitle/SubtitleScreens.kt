package com.sniffsub.sniff_sub_player.subtitle

import android.annotation.SuppressLint
import android.content.Context
import android.net.Uri
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.CenterAlignedTopAppBar
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withLink
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.URI
import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

val SUBTITLE_DOCUMENT_MIME_TYPES = listOf(
    "application/x-subrip",
    "text/vtt",
    "text/plain",
)

fun buildSubtitlecatUrl(query: String): String {
    val encoded = URLEncoder.encode(query.trim(), StandardCharsets.UTF_8.name()).replace("+", "%20")
    return "https://subtitlecat.com/index.php?search=$encoded"
}

fun decodeSubtitleBytes(bytes: ByteArray): String = bytes.toString(Charsets.UTF_8)

fun isSafeSubtitlecatNavigation(url: String): Boolean {
    val uri = try {
        URI(url)
    } catch (_: Exception) {
        return false
    }
    val host = uri.host?.lowercase() ?: return false
    val trustedHost = host == SUBTITLECAT_HOST || host.endsWith(".$SUBTITLECAT_HOST")
    return uri.scheme.equals("https", ignoreCase = true) && trustedHost
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SubtitleSearchScreen(
    initialQuery: String,
    repository: SubtitleRepository,
    onClose: () -> Unit,
    onSubtitleSelected: (text: String, label: String) -> Unit,
    modifier: Modifier = Modifier,
) {
    var query by remember(initialQuery) { mutableStateOf(initialQuery) }
    var results by remember { mutableStateOf<List<OnlineSubtitle>>(emptyList()) }
    var status by remember { mutableStateOf("") }
    var searching by remember { mutableStateOf(false) }
    var completedQuery by remember { mutableStateOf<String?>(null) }
    var downloadingUrl by remember { mutableStateOf<String?>(null) }
    var subtitlecatQuery by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    suspend fun search(normalizedQuery: String) {
        if (normalizedQuery.isEmpty() || searching || downloadingUrl != null) return

        searching = true
        completedQuery = null
        results = emptyList()
        status = ""
        try {
            repository.search(normalizedQuery)
                .onSuccess { found ->
                    results = found
                    completedQuery = normalizedQuery
                }
                .onFailure { error ->
                    status = "在线字幕搜索失败: ${error.message ?: error::class.simpleName.orEmpty()}"
                }
        } finally {
            searching = false
        }
    }

    LaunchedEffect(initialQuery) { search(initialQuery.trim()) }

    fun requestSearch() {
        val normalizedQuery = query.trim()
        scope.launch { search(normalizedQuery) }
    }

    BackHandler(enabled = subtitlecatQuery != null) { subtitlecatQuery = null }
    val linkedQuery = subtitlecatQuery
    if (linkedQuery != null) {
        SubtitlecatScreen(
            query = linkedQuery,
            onBack = { subtitlecatQuery = null },
            modifier = modifier,
        )
        return
    }

    fun download(item: OnlineSubtitle) {
        if (downloadingUrl != null) return
        downloadingUrl = item.url
        status = "正在下载 ${item.displayName}"
        scope.launch {
            repository.download(item.url)
                .onSuccess { text -> onSubtitleSelected(text, item.name.ifBlank { item.displayName }) }
                .onFailure { error ->
                    status = "字幕下载失败: ${error.message ?: error::class.simpleName.orEmpty()}"
                }
            downloadingUrl = null
        }
    }

    Scaffold(
        modifier = modifier.fillMaxSize(),
        topBar = {
            CenterAlignedTopAppBar(
                title = { Text("在线字幕") },
                navigationIcon = {
                    IconButton(onClick = onClose) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "关闭")
                    }
                },
            )
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                OutlinedTextField(
                    value = query,
                    onValueChange = { query = it },
                    label = { Text("搜索关键词") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(onSearch = { requestSearch() }),
                    modifier = Modifier.weight(1f),
                )
                IconButton(
                    onClick = ::requestSearch,
                    enabled = query.isNotBlank() && !searching && downloadingUrl == null,
                ) {
                    Icon(Icons.Default.Search, contentDescription = "字幕搜索")
                }
            }

            if (status.isNotEmpty()) {
                Text(
                    text = status,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
                )
            }

            if (results.isEmpty()) {
                val searchedQuery = completedQuery
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(24.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                ) {
                    if (searching) {
                        CircularProgressIndicator()
                    } else if (searchedQuery != null && status.isEmpty()) {
                        val linkStyle = SpanStyle(
                            color = MaterialTheme.colorScheme.primary,
                            textDecoration = TextDecoration.Underline,
                        )
                        Text(
                            text = buildAnnotatedString {
                                append("没找到字幕，可以试试在 ")
                                withLink(
                                    LinkAnnotation.Clickable(
                                        tag = "Subtitlecat",
                                        styles = TextLinkStyles(style = linkStyle),
                                        linkInteractionListener = { subtitlecatQuery = searchedQuery },
                                    ),
                                ) {
                                    append("Subtitlecat")
                                }
                                append(" 搜索。")
                            },
                            textAlign = TextAlign.Center,
                        )
                    }
                }
            } else {
                LazyColumn(modifier = Modifier.fillMaxSize()) {
                    items(results) { item ->
                        ListItem(
                            headlineContent = {
                                Text(item.displayName, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            },
                            trailingContent = {
                                if (downloadingUrl == item.url) {
                                    CircularProgressIndicator(modifier = Modifier.size(22.dp), strokeWidth = 2.dp)
                                }
                            },
                            modifier = Modifier.clickable(
                                enabled = downloadingUrl == null && !searching,
                                onClickLabel = "载入字幕",
                                onClick = { download(item) },
                            ),
                        )
                        HorizontalDivider()
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@SuppressLint("SetJavaScriptEnabled")
@Composable
fun SubtitlecatScreen(
    query: String,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val url = remember(query) { buildSubtitlecatUrl(query) }
    Scaffold(
        modifier = modifier.fillMaxSize(),
        topBar = {
            CenterAlignedTopAppBar(
                title = { Text("Subtitlecat") },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                    }
                },
            )
        },
    ) { innerPadding ->
        AndroidView(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
            factory = { context -> createSubtitlecatWebView(context, url) },
            update = {},
            onReset = null,
            onRelease = ::releaseSubtitlecatWebView,
        )
    }
}

@SuppressLint("SetJavaScriptEnabled")
private fun createSubtitlecatWebView(context: Context, url: String): WebView = WebView(context).apply {
    settings.javaScriptEnabled = true
    settings.domStorageEnabled = true
    settings.allowFileAccess = false
    settings.allowContentAccess = false
    settings.javaScriptCanOpenWindowsAutomatically = false
    settings.setSupportMultipleWindows(false)
    settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
    settings.builtInZoomControls = true
    settings.displayZoomControls = false
    settings.safeBrowsingEnabled = true
    webViewClient = object : WebViewClient() {
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
            !isSafeSubtitlecatNavigation(request.url.toString())

    }
    loadUrl(url)
}

private fun releaseSubtitlecatWebView(webView: WebView) {
    webView.stopLoading()
    webView.webViewClient = WebViewClient()
    webView.webChromeClient = null
    webView.removeAllViews()
    webView.destroy()
}

internal suspend fun readSubtitleDocument(context: Context, uri: Uri): String = withContext(Dispatchers.IO) {
    val bytes = context.contentResolver.openInputStream(uri)?.use { input ->
        readSubtitleStream(input, MAXIMUM_IMPORT_BYTES)
    } ?: throw IOException("无法读取文件")
    decodeSubtitleBytes(bytes)
}

internal suspend fun readSubtitleStream(
    input: InputStream,
    maximumBytes: Int,
): ByteArray {
    require(maximumBytes >= 0) { "maximumBytes must not be negative" }
    val output = ByteArrayOutputStream(minOf(maximumBytes, DEFAULT_BUFFER_SIZE))
    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
    var total = 0
    while (true) {
        currentCoroutineContext().ensureActive()
        val count = input.read(buffer)
        currentCoroutineContext().ensureActive()
        if (count < 0) break
        total += count
        if (total > maximumBytes) throw IOException("字幕文件超过 12 MiB")
        output.write(buffer, 0, count)
    }
    return output.toByteArray()
}

internal suspend inline fun <T> captureSubtitleImport(
    crossinline block: suspend () -> T,
): Result<T> = try {
    Result.success(block())
} catch (cancellation: CancellationException) {
    throw cancellation
} catch (error: Exception) {
    Result.failure(error)
}

private const val MAXIMUM_IMPORT_BYTES = 12 * 1024 * 1024
private const val SUBTITLECAT_HOST = "subtitlecat.com"
