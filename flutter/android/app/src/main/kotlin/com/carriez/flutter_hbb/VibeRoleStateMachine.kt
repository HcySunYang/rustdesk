package com.carriez.flutter_hbb

/**
 * Pure, Android-framework-free role bitmask state machine for [VibeForegroundService].
 *
 * Maintains a process-wide [desiredRoleMask] synchronized under a single lock so that:
 * 1. `acquire(role) -> release(role)` while `serviceRunning == false` (before `onCreate()`
 *    completes) never leaks an orphaned foreground service or notification when the queued
 *    `onStartCommand()` Intent arrives.
 * 2. `hostServerStarted` is strictly process-wide and one-shot: destroying and recreating
 *    [VibeForegroundService] refreshes the live service context (`shouldBindHostContext`)
 *    without ever calling `FFI.startServer()` a second time.
 * 3. Stopping the service while a new `acquire()` races in re-arms startup cleanly instead
 *    of dropping the incoming role.
 */
internal class VibeRoleStateMachine {

    companion object {
        const val ROLE_CLIENT_SESSION = 1 shl 0
        const val ROLE_HOST_STANDBY = 1 shl 1
        const val ROLE_HOST_CAPTURING = 1 shl 2
        const val HOST_ROLES_MASK = ROLE_HOST_STANDBY or ROLE_HOST_CAPTURING
    }

    data class AcquirePlan(
        val shouldStartService: Boolean,
        val shouldReconcileLiveService: Boolean,
        val desiredMask: Int,
    )

    data class ReleasePlan(
        val shouldReconcileLiveService: Boolean,
        val desiredMask: Int,
    )

    data class ReconcileAction(
        val activeMask: Int,
        val shouldStopSelf: Boolean,
        val shouldBindHostContext: Boolean,
        val shouldStartHostServerOnce: Boolean,
        val shouldEnableHostService: Boolean,
        val shouldStopHostService: Boolean,
        val shouldStopCapture: Boolean,
        val shouldReleaseMediaProjection: Boolean,
    )

    private val lock = Any()
    private var desiredRoleMask: Int = 0
    private var activeRoleMask: Int = 0
    private var serviceRunning: Boolean = false
    private var serviceStopping: Boolean = false
    private var foregroundPromoted: Boolean = false
    private var hostServerStarted: Boolean = false
    private var hostContextBoundOnCurrentInstance: Boolean = false

    val currentDesiredMask: Int
        get() = synchronized(lock) { desiredRoleMask }

    val currentActiveMask: Int
        get() = synchronized(lock) { activeRoleMask }

    val isHostServerStarted: Boolean
        get() = synchronized(lock) { hostServerStarted }

    val isForegroundPromoted: Boolean
        get() = synchronized(lock) { foregroundPromoted }

    fun isHostStandbyDesired(): Boolean = synchronized(lock) {
        (desiredRoleMask and ROLE_HOST_STANDBY) != 0
    }

    fun onForegroundPromoted() = synchronized(lock) {
        foregroundPromoted = true
    }

    fun onForegroundDemoted() = synchronized(lock) {
        foregroundPromoted = false
    }

    /**
     * Returns `true` when `onStartCommand()` is entered on a Service instance that
     * is not currently promoted to foreground (e.g. a recycled stopping instance
     * whose `stopForegroundCompat()` + `stopSelf()` ran before `onDestroy()`).
     * Callers MUST invoke `startForeground()` before reconciling `shouldStopSelf`
     * to avoid Android 12–16 `ForegroundServiceDidNotStartInTimeException`.
     */
    fun needsForegroundPromotionOnStartCommand(): Boolean = synchronized(lock) {
        !foregroundPromoted
    }

    fun acquire(roleBit: Int): AcquirePlan = synchronized(lock) {
        if (roleBit == 0) {
            return AcquirePlan(
                shouldStartService = false,
                shouldReconcileLiveService = false,
                desiredMask = desiredRoleMask,
            )
        }
        desiredRoleMask = desiredRoleMask or roleBit
        val canReconcileDirectly = serviceRunning && !serviceStopping
        AcquirePlan(
            shouldStartService = !canReconcileDirectly,
            shouldReconcileLiveService = canReconcileDirectly,
            desiredMask = desiredRoleMask,
        )
    }

    fun release(roleBit: Int): ReleasePlan = synchronized(lock) {
        if (roleBit == 0) {
            return ReleasePlan(
                shouldReconcileLiveService = false,
                desiredMask = desiredRoleMask,
            )
        }
        val effectiveRelease = if ((roleBit and ROLE_HOST_STANDBY) != 0) {
            roleBit or ROLE_HOST_CAPTURING
        } else {
            roleBit
        }
        desiredRoleMask = desiredRoleMask and effectiveRelease.inv()
        val canReconcileDirectly = serviceRunning && !serviceStopping
        ReleasePlan(
            shouldReconcileLiveService = canReconcileDirectly,
            desiredMask = desiredRoleMask,
        )
    }

    fun onServiceCreated() = synchronized(lock) {
        serviceRunning = true
        serviceStopping = false
        foregroundPromoted = false
        hostContextBoundOnCurrentInstance = false
    }

    fun reconcileLiveService(): ReconcileAction = synchronized(lock) {
        val prevMask = activeRoleMask
        val nextMask = desiredRoleMask
        val hadHost = (prevMask and HOST_ROLES_MASK) != 0
        val wantsHost = (nextMask and HOST_ROLES_MASK) != 0
        val hadCapture = (prevMask and ROLE_HOST_CAPTURING) != 0
        val wantsCapture = (nextMask and ROLE_HOST_CAPTURING) != 0

        if (nextMask == 0) {
            activeRoleMask = 0
            serviceStopping = true
            return ReconcileAction(
                activeMask = 0,
                shouldStopSelf = true,
                shouldBindHostContext = false,
                shouldStartHostServerOnce = false,
                shouldEnableHostService = false,
                shouldStopHostService = hadHost,
                shouldStopCapture = hadCapture,
                shouldReleaseMediaProjection = hadHost,
            )
        }

        activeRoleMask = nextMask
        serviceStopping = false

        val shouldBindHostContext = wantsHost && !hostContextBoundOnCurrentInstance
        if (shouldBindHostContext) {
            hostContextBoundOnCurrentInstance = true
        }
        val shouldStartHostServerOnce = wantsHost && !hostServerStarted
        if (shouldStartHostServerOnce) {
            hostServerStarted = true
        }

        return ReconcileAction(
            activeMask = nextMask,
            shouldStopSelf = false,
            shouldBindHostContext = shouldBindHostContext,
            shouldStartHostServerOnce = shouldStartHostServerOnce,
            shouldEnableHostService = !hadHost && wantsHost,
            shouldStopHostService = hadHost && !wantsHost,
            shouldStopCapture = hadCapture && !wantsCapture,
            shouldReleaseMediaProjection = hadHost && !wantsHost,
        )
    }

    /**
     * Marks the Service instance destroyed and returns `true` if a host role
     * was still active (meaning `onDestroy()` ran externally without a prior
     * `reconcileLiveService()` stop), so the caller can invoke `FFI.stopService()`
     * and notify Flutter to reset `ServerModel`.
     *
     * When destroyed externally (`!serviceStopping`), clears the killed active
     * role bits from `desiredRoleMask` so a subsequent pure-client session can
     * never silently resurrect `ROLE_HOST_STANDBY`. During voluntary `stopSelf()`
     * (`serviceStopping == true`), `activeRoleMask` is already `0`, so any
     * concurrent `acquire()` racing ahead of `onDestroy()` remains intact.
     */
    fun onServiceDestroyed(): Boolean = synchronized(lock) {
        val hadActiveHost = (activeRoleMask and HOST_ROLES_MASK) != 0
        if (!serviceStopping && activeRoleMask != 0) {
            desiredRoleMask = desiredRoleMask and activeRoleMask.inv()
        }
        serviceRunning = false
        serviceStopping = false
        foregroundPromoted = false
        activeRoleMask = 0
        hostContextBoundOnCurrentInstance = false
        hadActiveHost
    }
}
