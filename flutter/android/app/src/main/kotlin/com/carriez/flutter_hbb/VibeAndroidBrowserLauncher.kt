package com.carriez.flutter_hbb

import android.app.Activity
import android.app.Dialog
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.net.Uri
import android.util.DisplayMetrics
import android.util.Log
import android.view.Gravity
import android.view.ViewGroup
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.TextView
import androidx.browser.customtabs.CustomTabColorSchemeParams
import androidx.browser.customtabs.CustomTabsClient
import androidx.browser.customtabs.CustomTabsIntent
import java.net.URI

/**
 * Strict URL allowlist for Android in-app browser previews (`spec.md` §3.3).
 *
 * Pure JVM implementation (no Android `Uri` dependency) so JUnit tests execute
 * directly on host JVM:
 * - Allows ONLY `https://<host>(:<1..65535>)?(/.*)?`
 * - Allows ONLY loopback `http://127.0.0.1:<1..65535>(/.*)?`
 * - Rejects non-loopback plain HTTP, embedded credentials (`user:pass@`),
 *   invalid/missing loopback ports, whitespace, and dangerous schemes
 *   (`javascript:`, `file:`, `data:`, `content:`, `intent:`, `ftp:`, etc.).
 */
internal object VibeAndroidUrlAllowlist {

    fun validate(rawUrl: String?): String? {
        val trimmed = rawUrl?.trim().orEmpty()
        if (trimmed.isEmpty()) return null
        if (trimmed.any { it.isWhitespace() || it.isISOControl() }) return null

        val parsed = runCatching { URI(trimmed) }.getOrNull() ?: return null
        val scheme = parsed.scheme?.lowercase() ?: return null
        if (!parsed.rawUserInfo.isNullOrEmpty() || !parsed.userInfo.isNullOrEmpty()) {
            return null
        }

        // Reject opaque URIs (e.g. `https:example.com`, `javascript:alert(1)`).
        if (parsed.isOpaque) return null

        val host = parsed.host?.lowercase() ?: return null
        if (host.isEmpty() || host.any { it.isWhitespace() }) return null

        // Double-check rawAuthority for '@' to prevent credential smuggling.
        val rawAuthority = parsed.rawAuthority.orEmpty()
        if (rawAuthority.contains('@')) return null

        val port = parsed.port
        if (port != -1 && port !in 1..65535) return null

        return when (scheme) {
            "https" -> trimmed
            "http" -> {
                if (host == "127.0.0.1" && port in 1..65535) trimmed else null
            }
            else -> null
        }
    }

    fun isLoopbackPreview(validatedUrl: String): Boolean {
        val parsed = runCatching { URI(validatedUrl) }.getOrNull() ?: return false
        return parsed.scheme.equals("http", ignoreCase = true) &&
            parsed.host.equals("127.0.0.1", ignoreCase = true)
    }
}

/**
 * Chrome Custom Tabs launcher with Partial Sheet support and resilient multi-tier
 * fallback for devices without Chrome (`spec.md` §3.3):
 * 1. Chrome Custom Tabs (preferring Chrome, then any Custom Tabs provider) with
 *    Partial Sheet height for in-session H5 loopback previews so users can peek
 *    at localhost apps without losing VibeRemote context.
 * 2. Standard system browser (`ACTION_VIEW` + `CATEGORY_BROWSABLE`).
 * 3. Restricted in-app fallback WebView dialog (zero file/content access,
 *    every navigation gated by [VibeAndroidUrlAllowlist]) on bare AOSP / ROMs
 *    with no installed browser.
 */
internal class VibeAndroidBrowserLauncher(private val activity: Activity) {

    companion object {
        private const val TAG = "VibeAndroidBrowser"
        private val PREFERRED_CUSTOM_TAB_PACKAGES = listOf(
            "com.android.chrome",
            "com.chrome.beta",
            "com.chrome.dev",
            "com.microsoft.emmx",
            "org.mozilla.firefox",
            "com.sec.android.app.sbrowser",
        )
    }

    private var fallbackDialog: Dialog? = null

    fun dispose() {
        runCatching { fallbackDialog?.dismiss() }
        fallbackDialog = null
    }

    fun openUrl(rawUrl: String?, partialSheet: Boolean? = null): Boolean {
        val validated = VibeAndroidUrlAllowlist.validate(rawUrl)
        if (validated == null) {
            Log.w(TAG, "Rejected disallowed browser URI")
            return false
        }
        val uri = Uri.parse(validated)
        val usePartialSheet = partialSheet ?: VibeAndroidUrlAllowlist.isLoopbackPreview(validated)

        if (launchCustomTab(uri, usePartialSheet)) {
            return true
        }
        if (launchExternalBrowser(uri)) {
            return true
        }
        return launchRestrictedFallbackWebView(validated)
    }

    private fun launchCustomTab(uri: Uri, usePartialSheet: Boolean): Boolean {
        val providerPackage = runCatching {
            CustomTabsClient.getPackageName(activity, PREFERRED_CUSTOM_TAB_PACKAGES, false)
                ?: CustomTabsClient.getPackageName(activity, emptyList(), false)
        }.getOrNull() ?: return false

        return try {
            val isDark = (activity.resources.configuration.uiMode and
                Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
            val darkToolbar = Color.rgb(13, 19, 38)
            val lightToolbar = Color.rgb(248, 250, 255)

            val darkColors = CustomTabColorSchemeParams.Builder()
                .setToolbarColor(darkToolbar)
                .setNavigationBarColor(darkToolbar)
                .build()
            val lightColors = CustomTabColorSchemeParams.Builder()
                .setToolbarColor(lightToolbar)
                .setNavigationBarColor(lightToolbar)
                .build()

            val builder = CustomTabsIntent.Builder()
                .setColorScheme(
                    if (isDark) CustomTabsIntent.COLOR_SCHEME_DARK
                    else CustomTabsIntent.COLOR_SCHEME_LIGHT
                )
                .setDefaultColorSchemeParams(if (isDark) darkColors else lightColors)
                .setColorSchemeParams(CustomTabsIntent.COLOR_SCHEME_DARK, darkColors)
                .setColorSchemeParams(CustomTabsIntent.COLOR_SCHEME_LIGHT, lightColors)
                .setShowTitle(true)
                .setUrlBarHidingEnabled(true)
                .setShareState(CustomTabsIntent.SHARE_STATE_ON)

            if (usePartialSheet) {
                val screenHeight = computeScreenHeightPx()
                val partialHeight = (screenHeight * 0.78f).toInt().coerceAtLeast(360)
                builder.setInitialActivityHeightPx(
                    partialHeight,
                    CustomTabsIntent.ACTIVITY_HEIGHT_ADJUSTABLE
                )
                builder.setToolbarCornerRadiusDp(20)
            }

            val customTabsIntent = builder.build()
            customTabsIntent.intent.setPackage(providerPackage)
            customTabsIntent.launchUrl(activity, uri)
            true
        } catch (e: Exception) {
            Log.w(TAG, "Custom Tabs launch failed ($providerPackage): ${e.message}")
            false
        }
    }

    private fun launchExternalBrowser(uri: Uri): Boolean {
        return try {
            val intent = Intent(Intent.ACTION_VIEW, uri).apply {
                addCategory(Intent.CATEGORY_BROWSABLE)
            }
            // Directly invoke startActivity and catch ActivityNotFoundException per
            // Android 11+ package-visibility guidance (avoid resolveActivity returning null).
            activity.startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (e: Exception) {
            Log.w(TAG, "External browser fallback failed: ${e.message}")
            false
        }
    }

    private fun launchRestrictedFallbackWebView(validatedUrl: String): Boolean {
        if (activity.isFinishing || activity.isDestroyed) return false
        return try {
            fallbackDialog?.dismiss()
            val dialog = Dialog(activity, android.R.style.Theme_DeviceDefault_NoActionBar)
            val root = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setBackgroundColor(Color.rgb(13, 19, 38))
            }

            val header = LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(24, 16, 16, 16)
                setBackgroundColor(Color.rgb(13, 19, 38))
            }
            val titleView = TextView(activity).apply {
                text = Uri.parse(validatedUrl).host ?: validatedUrl
                setTextColor(Color.WHITE)
                textSize = 15f
                maxLines = 1
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            }
            val closeBtn = ImageButton(activity).apply {
                setImageResource(android.R.drawable.ic_menu_close_clear_cancel)
                setBackgroundColor(Color.TRANSPARENT)
                setColorFilter(Color.WHITE)
                contentDescription = "Close"
                setOnClickListener { dialog.dismiss() }
            }
            header.addView(titleView)
            header.addView(closeBtn)

            val webView = WebView(activity).apply {
                settings.apply {
                    javaScriptEnabled = true
                    domStorageEnabled = true
                    allowFileAccess = false
                    allowContentAccess = false
                    @Suppress("DEPRECATION")
                    allowFileAccessFromFileURLs = false
                    @Suppress("DEPRECATION")
                    allowUniversalAccessFromFileURLs = false
                    mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                    setSupportMultipleWindows(false)
                }
                webViewClient = object : WebViewClient() {
                    override fun shouldOverrideUrlLoading(
                        view: WebView?,
                        request: WebResourceRequest?,
                    ): Boolean {
                        val target = request?.url?.toString()
                        val allowed = VibeAndroidUrlAllowlist.validate(target)
                        // Block disallowed navigation targets strictly.
                        return allowed == null
                    }
                }
                loadUrl(validatedUrl)
            }

            root.addView(
                header,
                LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                )
            )
            root.addView(
                webView,
                LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    0,
                    1f,
                )
            )

            dialog.setContentView(root)
            dialog.setOnDismissListener {
                webView.stopLoading()
                webView.destroy()
                if (fallbackDialog === dialog) {
                    fallbackDialog = null
                }
            }
            dialog.show()
            fallbackDialog = dialog
            true
        } catch (e: Exception) {
            Log.w(TAG, "Restricted WebView fallback failed: ${e.message}")
            false
        }
    }

    private fun computeScreenHeightPx(): Int {
        return try {
            val metrics = DisplayMetrics()
            @Suppress("DEPRECATION")
            activity.windowManager.defaultDisplay?.getMetrics(metrics)
            if (metrics.heightPixels > 0) metrics.heightPixels else 1600
        } catch (_: Exception) {
            1600
        }
    }
}
