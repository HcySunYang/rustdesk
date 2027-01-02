package com.carriez.flutter_hbb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class VibeRoleStateMachineTest {

    @Test
    fun acquireThenReleaseBeforeServiceCreateStopsSelfWithoutActivatingOrStartingServer() {
        val sm = VibeRoleStateMachine()

        val acq = sm.acquire(VibeRoleStateMachine.ROLE_HOST_STANDBY)
        assertTrue(acq.shouldStartService)
        assertFalse(acq.shouldReconcileLiveService)
        assertEquals(VibeRoleStateMachine.ROLE_HOST_STANDBY, sm.currentDesiredMask)

        // User cancels before Android finishes Service.onCreate().
        val rel = sm.release(VibeRoleStateMachine.ROLE_HOST_STANDBY)
        assertFalse(rel.shouldReconcileLiveService)
        assertEquals(0, sm.currentDesiredMask)

        // Queued startForegroundService Intent finally triggers onCreate() + onStartCommand().
        sm.onServiceCreated()
        val action = sm.reconcileLiveService()
        assertTrue(action.shouldStopSelf)
        assertEquals(0, action.activeMask)
        assertFalse(action.shouldBindHostContext)
        assertFalse(action.shouldStartHostServerOnce)
        assertFalse(action.shouldEnableHostService)
        assertFalse(action.shouldStopHostService)
        assertFalse(sm.isHostServerStarted)
    }

    @Test
    fun hostToggleOffAndBackOnRefreshesHostContextWithoutRespawningRustServer() {
        val sm = VibeRoleStateMachine()

        // First cycle: start host standby
        sm.acquire(VibeRoleStateMachine.ROLE_HOST_STANDBY)
        sm.onServiceCreated()
        val first = sm.reconcileLiveService()
        assertFalse(first.shouldStopSelf)
        assertTrue(first.shouldBindHostContext)
        assertTrue(first.shouldStartHostServerOnce)
        assertTrue(first.shouldEnableHostService)
        assertFalse(first.shouldStopHostService)
        assertTrue(sm.isHostServerStarted)

        // Reconciling again on the same instance must neither re-bind nor restart server
        val repeatSameInstance = sm.reconcileLiveService()
        assertFalse(repeatSameInstance.shouldBindHostContext)
        assertFalse(repeatSameInstance.shouldStartHostServerOnce)
        assertFalse(repeatSameInstance.shouldEnableHostService)
        assertFalse(repeatSameInstance.shouldStopHostService)

        // Stop host -> stopSelf -> onDestroy (must stop native Rust host service!)
        val rel = sm.release(VibeRoleStateMachine.ROLE_HOST_STANDBY)
        assertTrue(rel.shouldReconcileLiveService)
        val stopAction = sm.reconcileLiveService()
        assertTrue(stopAction.shouldStopSelf)
        assertTrue(stopAction.shouldStopHostService)
        assertTrue(stopAction.shouldReleaseMediaProjection)
        sm.onServiceDestroyed()

        // Second cycle in same process: new Service instance created
        val acq2 = sm.acquire(VibeRoleStateMachine.ROLE_HOST_STANDBY)
        assertTrue(acq2.shouldStartService)
        sm.onServiceCreated()
        val second = sm.reconcileLiveService()
        assertFalse(second.shouldStopSelf)
        // Must bind FFI.init(this) to the new live Service instance and re-enable host service...
        assertTrue(second.shouldBindHostContext)
        assertTrue(second.shouldEnableHostService)
        assertFalse(second.shouldStopHostService)
        // ...but must NEVER call FFI.startServer() a second time!
        assertFalse(second.shouldStartHostServerOnce)
    }

    @Test
    fun multiRoleOverlapKeepsClientSessionAliveWhenHostStopsAndHandlesStoppingRace() {
        val sm = VibeRoleStateMachine()

        sm.acquire(VibeRoleStateMachine.ROLE_CLIENT_SESSION)
        sm.onServiceCreated()
        val clientOnly = sm.reconcileLiveService()
        assertEquals(VibeRoleStateMachine.ROLE_CLIENT_SESSION, clientOnly.activeMask)
        assertFalse(clientOnly.shouldStartHostServerOnce)
        assertFalse(clientOnly.shouldEnableHostService)
        assertFalse(clientOnly.shouldStopHostService)

        // Overlay host standby + capturing while client session is active
        val acqHost = sm.acquire(VibeRoleStateMachine.ROLE_HOST_STANDBY)
        assertTrue(acqHost.shouldReconcileLiveService)
        val withHost = sm.reconcileLiveService()
        assertTrue(withHost.shouldBindHostContext)
        assertTrue(withHost.shouldStartHostServerOnce)
        assertTrue(withHost.shouldEnableHostService)

        sm.acquire(VibeRoleStateMachine.ROLE_HOST_CAPTURING)
        val withCapture = sm.reconcileLiveService()
        assertEquals(
            VibeRoleStateMachine.ROLE_CLIENT_SESSION or
                VibeRoleStateMachine.ROLE_HOST_STANDBY or
                VibeRoleStateMachine.ROLE_HOST_CAPTURING,
            withCapture.activeMask
        )

        // Releasing HOST_STANDBY also clears HOST_CAPTURING and stops Rust host service
        // while keeping CLIENT_SESSION alive
        sm.release(VibeRoleStateMachine.ROLE_HOST_STANDBY)
        val afterHostStop = sm.reconcileLiveService()
        assertFalse(afterHostStop.shouldStopSelf)
        assertTrue(afterHostStop.shouldStopHostService)
        assertTrue(afterHostStop.shouldStopCapture)
        assertTrue(afterHostStop.shouldReleaseMediaProjection)
        assertEquals(VibeRoleStateMachine.ROLE_CLIENT_SESSION, afterHostStop.activeMask)

        // Releasing CLIENT_SESSION triggers stopSelf (without redundant stopHostService);
        // a concurrent acquire re-arms startup
        sm.release(VibeRoleStateMachine.ROLE_CLIENT_SESSION)
        val stopping = sm.reconcileLiveService()
        assertTrue(stopping.shouldStopSelf)
        assertFalse(stopping.shouldStopHostService)

        val raceAcquire = sm.acquire(VibeRoleStateMachine.ROLE_CLIENT_SESSION)
        assertTrue(raceAcquire.shouldStartService)
        assertFalse(raceAcquire.shouldReconcileLiveService)
    }

    @Test
    fun externalOnDestroyWhileHostActiveSignalsHostServiceStopAndClearsStaleHostRole() {
        val sm = VibeRoleStateMachine()
        sm.acquire(VibeRoleStateMachine.ROLE_HOST_STANDBY)
        sm.onServiceCreated()
        val start = sm.reconcileLiveService()
        assertTrue(start.shouldEnableHostService)
        assertTrue(start.shouldStartHostServerOnce)

        // If Android stops/destroys the Service externally without a prior reconcile stop
        // (e.g. Android 13–16 "Active Apps" task manager), onServiceDestroyed() must report
        // hadActiveHost = true AND purge the killed host bit from desiredRoleMask.
        assertTrue(sm.onServiceDestroyed())
        assertEquals(0, sm.currentDesiredMask)
        assertFalse(sm.isHostStandbyDesired())
        // A second destroy call reports false (already cleaned up).
        assertFalse(sm.onServiceDestroyed())

        // A subsequent pure client session must NEVER silently resurrect host standby.
        val clientAcq = sm.acquire(VibeRoleStateMachine.ROLE_CLIENT_SESSION)
        assertTrue(clientAcq.shouldStartService)
        assertEquals(VibeRoleStateMachine.ROLE_CLIENT_SESSION, sm.currentDesiredMask)
        sm.onServiceCreated()
        val clientAction = sm.reconcileLiveService()
        assertEquals(VibeRoleStateMachine.ROLE_CLIENT_SESSION, clientAction.activeMask)
        assertFalse(clientAction.shouldBindHostContext)
        assertFalse(clientAction.shouldStartHostServerOnce)
        assertFalse(clientAction.shouldEnableHostService)
    }

    @Test
    fun voluntaryStopSelfRacePreservesConcurrentClientAcquireAcrossOnDestroy() {
        val sm = VibeRoleStateMachine()
        sm.acquire(VibeRoleStateMachine.ROLE_HOST_STANDBY)
        sm.onServiceCreated()
        sm.reconcileLiveService()

        // Voluntary host release triggers stopSelf (serviceStopping = true, activeMask = 0).
        sm.release(VibeRoleStateMachine.ROLE_HOST_STANDBY)
        val stopAction = sm.reconcileLiveService()
        assertTrue(stopAction.shouldStopSelf)
        assertTrue(stopAction.shouldStopHostService)

        // Before onDestroy() executes, a concurrent client session acquires ROLE_CLIENT_SESSION.
        val raceAcq = sm.acquire(VibeRoleStateMachine.ROLE_CLIENT_SESSION)
        assertTrue(raceAcq.shouldStartService)
        assertEquals(VibeRoleStateMachine.ROLE_CLIENT_SESSION, sm.currentDesiredMask)

        // Old instance's onDestroy() must NOT clobber the concurrently acquired client bit.
        assertFalse(sm.onServiceDestroyed())
        assertEquals(VibeRoleStateMachine.ROLE_CLIENT_SESSION, sm.currentDesiredMask)
    }

    @Test
    fun reentrantOnStartCommandAfterStopForegroundRequiresRePromotionBeforeStopSelf() {
        val sm = VibeRoleStateMachine()
        sm.acquire(VibeRoleStateMachine.ROLE_CLIENT_SESSION)
        sm.onServiceCreated()
        assertTrue(sm.needsForegroundPromotionOnStartCommand())
        // onCreate() calls updateForegroundNotification() -> startForeground().
        sm.onForegroundPromoted()
        assertFalse(sm.needsForegroundPromotionOnStartCommand())

        val active = sm.reconcileLiveService()
        assertFalse(active.shouldStopSelf)

        // Release all roles -> reconcile returns shouldStopSelf -> stopForegroundCompat() demotes.
        sm.release(VibeRoleStateMachine.ROLE_CLIENT_SESSION)
        val stop1 = sm.reconcileLiveService()
        assertTrue(stop1.shouldStopSelf)
        sm.onForegroundDemoted()
        assertFalse(sm.isForegroundPromoted)

        // Before onDestroy() runs, a new startForegroundService() Intent hits onStartCommand()
        // on the same live instance while desiredRoleMask == 0.
        assertEquals(0, sm.currentDesiredMask)
        assertTrue(sm.needsForegroundPromotionOnStartCommand())

        // onStartCommand() promotes to foreground FIRST, then reconcile returns shouldStopSelf,
        // and stopForegroundCompat() demotes cleanly.
        sm.onForegroundPromoted()
        assertTrue(sm.isForegroundPromoted)
        val stop2 = sm.reconcileLiveService()
        assertTrue(stop2.shouldStopSelf)
        sm.onForegroundDemoted()
        assertFalse(sm.isForegroundPromoted)
    }
}
