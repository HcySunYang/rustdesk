package com.carriez.flutter_hbb

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import ffi.FFI

/**
 * Pure JVM primary-path signature evaluator & debounce priority state machine
 * for [VibeAndroidNetworkMonitor] (`spec.md` §3.3).
 *
 * Mirrors iOS `VibeIosNetworkMonitor.swift` with Android-specific composite
 * signatures covering underlying transport, interface name (`wlan0`/`rmnet*`/`tun0`),
 * VPN/Tailscale state, metered status, and `Network.networkHandle`.
 */
internal class VibeAndroidNetworkPathEvaluator {

    data class Snapshot(
        val satisfied: Boolean,
        val interfaceType: String,
        val interfaceName: String,
        val hasVpn: Boolean,
        val isMetered: Boolean,
        val networkHandle: Long,
    ) {
        val signature: String
            get() {
                if (!satisfied) return "none"
                val iface = interfaceName.trim().lowercase().ifEmpty { "unknown" }
                return "$interfaceType:$iface|vpn:$hasVpn|metered:$isMetered|h:$networkHandle"
            }
    }

    data class PendingEmission(
        val reason: String,
        val satisfied: Boolean,
        val interfaceType: String,
        val hasVpn: Boolean,
        val backgroundDurationMs: Long,
    )

    private val lock = Any()
    private var hasInitialPath = false
    private var lastSatisfied = false
    private var lastSignature = ""
    private var lastInterfaceType = "none"
    private var lastHasVpn = false

    private var pendingReason: String? = null
    private var pendingSatisfied = true
    private var pendingInterfaceType = "none"
    private var pendingHasVpn = false
    private var pendingBackgroundDurationMs = 0L

    /**
     * Evaluates a new default-network snapshot. Returns `true` when an emission
     * should be scheduled (recovery from drop or primary signature change).
     * Initial baseline observation never triggers a spurious reconnect.
     */
    fun onPathSnapshot(snapshot: Snapshot): Boolean = synchronized(lock) {
        val sig = snapshot.signature
        if (!hasInitialPath) {
            hasInitialPath = true
            lastSatisfied = snapshot.satisfied
            lastSignature = sig
            lastInterfaceType = snapshot.interfaceType
            lastHasVpn = snapshot.hasVpn
            return false
        }

        val recoveredFromDrop = !lastSatisfied && snapshot.satisfied
        val pathChanged = snapshot.satisfied && sig != lastSignature
        lastSatisfied = snapshot.satisfied
        lastSignature = sig
        lastInterfaceType = snapshot.interfaceType
        lastHasVpn = snapshot.hasVpn

        if (recoveredFromDrop || pathChanged) {
            stagePendingLocked(
                reason = "network",
                satisfied = snapshot.satisfied,
                interfaceType = snapshot.interfaceType,
                hasVpn = snapshot.hasVpn,
                backgroundDurationMs = 0L,
            )
            return true
        }
        return false
    }

    fun onNetworkLost(): Unit = synchronized(lock) {
        hasInitialPath = true
        lastSatisfied = false
        lastSignature = "none"
        lastInterfaceType = "none"
        lastHasVpn = false
    }

    /**
     * Stages a foreground wake transition. Inside a 400ms debounce window,
     * `"network"` strictly retains priority over `"wake"`.
     */
    fun onForegroundWake(backgroundDurationMs: Long): Unit = synchronized(lock) {
        val satisfied = if (hasInitialPath) lastSatisfied else true
        stagePendingLocked(
            reason = "wake",
            satisfied = satisfied,
            interfaceType = lastInterfaceType,
            hasVpn = lastHasVpn,
            backgroundDurationMs = backgroundDurationMs.coerceAtLeast(0L),
        )
    }

    fun consumePending(): PendingEmission? = synchronized(lock) {
        val reason = pendingReason ?: return null
        val emission = PendingEmission(
            reason = reason,
            satisfied = pendingSatisfied,
            interfaceType = pendingInterfaceType,
            hasVpn = pendingHasVpn,
            backgroundDurationMs = pendingBackgroundDurationMs,
        )
        pendingReason = null
        pendingBackgroundDurationMs = 0L
        emission
    }

    fun reset(): Unit = synchronized(lock) {
        hasInitialPath = false
        lastSatisfied = false
        lastSignature = ""
        lastInterfaceType = "none"
        lastHasVpn = false
        pendingReason = null
        pendingSatisfied = true
        pendingInterfaceType = "none"
        pendingHasVpn = false
        pendingBackgroundDurationMs = 0L
    }

    private fun stagePendingLocked(
        reason: String,
        satisfied: Boolean,
        interfaceType: String,
        hasVpn: Boolean,
        backgroundDurationMs: Long,
    ) {
        // Genuine primary-interface `"network"` change always wins over routine `"wake"`.
        if (pendingReason != "network") {
            pendingReason = reason
        }
        pendingSatisfied = satisfied
        pendingInterfaceType = interfaceType
        pendingHasVpn = hasVpn
        if (backgroundDurationMs > pendingBackgroundDurationMs) {
            pendingBackgroundDurationMs = backgroundDurationMs
        }
    }
}

/**
 * Process-aware Android default network & foreground-wake monitor (`spec.md` §3.3).
 *
 * Uses `ConnectivityManager.registerDefaultNetworkCallback` with a 400ms debounce
 * and composite signature (transport + interface name + VPN/Tailscale + metered + handle).
 * Simultaneously drives:
 * 1. Flutter client session reconnect via `EventChannel("viberemote/android_events")`
 *    (`type: "networkPathChanged"`).
 * 2. Rust P2P & host signaling reconnect via `FFI.notifyNetworkChanged()` even when
 *    the UI Activity is stopped and only `VibeForegroundService` is running in host standby.
 */
internal class VibeAndroidNetworkMonitor(
    context: Context,
    private val onEmitEvent: (Map<String, Any?>) -> Unit,
) {
    companion object {
        private const val TAG = "VibeAndroidNetMon"
        const val DEBOUNCE_MS = 400L
    }

    private val appContext = context.applicationContext
    private val connectivityManager: ConnectivityManager? =
        appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val evaluator = VibeAndroidNetworkPathEvaluator()

    private val stateLock = Any()
    private var started = false
    private var backgroundEnteredElapsedMs: Long? = null
    private var activeNetwork: Network? = null
    private var activeCapabilities: NetworkCapabilities? = null
    private var activeLinkProperties: LinkProperties? = null

    private val emitRunnable = Runnable {
        val pending = evaluator.consumePending() ?: return@Runnable
        if (pending.reason == "network" || pending.backgroundDurationMs >= 2_000L) {
            notifyRustNetworkChangedSafely()
        }
        onEmitEvent(
            mapOf(
                "type" to "networkPathChanged",
                "reason" to pending.reason,
                "satisfied" to pending.satisfied,
                "interfaceType" to pending.interfaceType,
                "hasVpn" to pending.hasVpn,
                "backgroundDurationMs" to pending.backgroundDurationMs.toInt(),
            )
        )
    }

    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            val cm = connectivityManager
            val caps = runCatching { cm?.getNetworkCapabilities(network) }.getOrNull()
            val lp = runCatching { cm?.getLinkProperties(network) }.getOrNull()
            updateActiveNetwork(network, caps, lp)
        }

        override fun onCapabilitiesChanged(
            network: Network,
            networkCapabilities: NetworkCapabilities,
        ) {
            val lp = runCatching { connectivityManager?.getLinkProperties(network) }.getOrNull()
            updateActiveNetwork(network, networkCapabilities, lp)
        }

        override fun onLinkPropertiesChanged(
            network: Network,
            linkProperties: LinkProperties,
        ) {
            val caps = runCatching { connectivityManager?.getNetworkCapabilities(network) }.getOrNull()
            updateActiveNetwork(network, caps, linkProperties)
        }

        override fun onLost(network: Network) {
            synchronized(stateLock) {
                if (activeNetwork == network) {
                    activeNetwork = null
                    activeCapabilities = null
                    activeLinkProperties = null
                    evaluator.onNetworkLost()
                }
            }
        }
    }

    fun start() {
        synchronized(stateLock) {
            if (started) return
            started = true
        }
        val cm = connectivityManager ?: return
        try {
            // Seed baseline from current active network before callback fires.
            val currentNet = cm.activeNetwork
            if (currentNet != null) {
                val caps = runCatching { cm.getNetworkCapabilities(currentNet) }.getOrNull()
                val lp = runCatching { cm.getLinkProperties(currentNet) }.getOrNull()
                evaluator.onPathSnapshot(buildSnapshot(currentNet, caps, lp))
            }
            cm.registerDefaultNetworkCallback(networkCallback)
        } catch (e: Exception) {
            Log.w(TAG, "registerDefaultNetworkCallback failed: ${e.message}")
            synchronized(stateLock) {
                started = false
            }
        }
    }

    fun stop() {
        val wasStarted: Boolean
        synchronized(stateLock) {
            wasStarted = started
            started = false
            backgroundEnteredElapsedMs = null
            activeNetwork = null
            activeCapabilities = null
            activeLinkProperties = null
        }
        mainHandler.removeCallbacks(emitRunnable)
        evaluator.reset()
        if (wasStarted) {
            try {
                connectivityManager?.unregisterNetworkCallback(networkCallback)
            } catch (_: Exception) {
            }
        }
    }

    fun onAppBackgrounded() {
        synchronized(stateLock) {
            if (backgroundEnteredElapsedMs == null) {
                backgroundEnteredElapsedMs = SystemClock.elapsedRealtime()
            }
        }
    }

    fun onAppForegrounded() {
        val bgDurationMs = synchronized(stateLock) {
            val entered = backgroundEnteredElapsedMs
            backgroundEnteredElapsedMs = null
            if (entered != null) {
                (SystemClock.elapsedRealtime() - entered).coerceAtLeast(0L)
            } else {
                0L
            }
        }
        if (bgDurationMs <= 0L) return
        evaluator.onForegroundWake(bgDurationMs)
        scheduleDebouncedEmit()
    }

    private fun updateActiveNetwork(
        network: Network,
        caps: NetworkCapabilities?,
        lp: LinkProperties?,
    ) {
        val snapshot = synchronized(stateLock) {
            activeNetwork = network
            if (caps != null) activeCapabilities = caps
            if (lp != null) activeLinkProperties = lp
            buildSnapshot(network, activeCapabilities, activeLinkProperties)
        }
        if (evaluator.onPathSnapshot(snapshot)) {
            scheduleDebouncedEmit()
        }
    }

    private fun scheduleDebouncedEmit() {
        mainHandler.removeCallbacks(emitRunnable)
        mainHandler.postDelayed(emitRunnable, DEBOUNCE_MS)
    }

    private fun buildSnapshot(
        network: Network,
        caps: NetworkCapabilities?,
        lp: LinkProperties?,
    ): VibeAndroidNetworkPathEvaluator.Snapshot {
        val satisfied = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
        val ifaceName = lp?.interfaceName.orEmpty()
        val hasVpn = (caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true) ||
            ifaceName.startsWith("tun", ignoreCase = true)
        val ifaceType = when {
            caps == null -> "none"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "wired"
            hasVpn -> "vpn"
            else -> "other"
        }
        val isMetered = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) != true
        val handle = runCatching { network.networkHandle }.getOrDefault(0L)
        return VibeAndroidNetworkPathEvaluator.Snapshot(
            satisfied = satisfied,
            interfaceType = ifaceType,
            interfaceName = ifaceName,
            hasVpn = hasVpn,
            isMetered = isMetered,
            networkHandle = handle,
        )
    }

    private fun notifyRustNetworkChangedSafely() {
        try {
            FFI.notifyNetworkChanged()
        } catch (_: UnsatisfiedLinkError) {
            // Safe fallback if native .so has not been rebuilt with the symbol yet;
            // Flutter's `mainSetCommon('vibe-network-changed')` still drives client/host.
        } catch (e: Exception) {
            Log.w(TAG, "FFI.notifyNetworkChanged failed: ${e.message}")
        }
    }
}
