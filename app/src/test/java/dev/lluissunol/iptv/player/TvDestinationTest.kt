package dev.lluissunol.iptv.player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TvDestinationTest {
    private val calls = ArrayList<String>()
    private val destination = TvDestination(
        stopCast = { calls += "cast" },
        stopDlna = { calls += "dlna" },
        stopTizen = { calls += "tizen" }
    )

    @Test fun startsOnThePhone() {
        assertNull(destination.active.value)
        assertFalse(destination.stripDismissed.value)
    }

    @Test fun activateSetsTheTarget() {
        destination.activate(TvKind.DLNA, "Salón")
        assertEquals(ActiveTvTarget(TvKind.DLNA, "Salón"), destination.active.value)
    }

    @Test fun stopAndForgetStopsEverySessionAndReturnsThePrevious() {
        destination.activate(TvKind.TIZEN, "QN95A")
        val previous = destination.stopAndForget()
        assertEquals(ActiveTvTarget(TvKind.TIZEN, "QN95A"), previous)
        assertNull(destination.active.value)
        assertEquals(listOf("cast", "dlna", "tizen"), calls)
    }

    @Test fun stopAndForgetWithNoTargetStillCleansStaleSessions() {
        assertNull(destination.stopAndForget())
        assertEquals(listOf("cast", "dlna", "tizen"), calls)
        assertNull(destination.active.value)
    }

    @Test fun stripDismissalSurvivesTheSameTargetButNotANewOne() {
        destination.activate(TvKind.DLNA, "Salón")
        destination.dismissStrip()
        assertTrue(destination.stripDismissed.value)
        // Every channel re-activates the same TV: the strip must stay closed.
        destination.activate(TvKind.DLNA, "Salón")
        assertTrue(destination.stripDismissed.value)
        // A different TV is a new destination.
        destination.activate(TvKind.CAST, "Dormitorio")
        assertFalse(destination.stripDismissed.value)
    }

    @Test fun stripReappearsAfterGoingBackToThePhone() {
        destination.activate(TvKind.DLNA, "Salón")
        destination.dismissStrip()
        destination.stopAndForget()
        destination.activate(TvKind.DLNA, "Salón")
        assertFalse(destination.stripDismissed.value)
    }

    @Test fun clearOnlyAffectsItsOwnKindAndStopsNothing() {
        destination.activate(TvKind.CAST, "Salón")
        destination.clear(TvKind.DLNA)
        assertEquals(TvKind.CAST, destination.active.value?.kind)
        destination.clear(TvKind.CAST)
        assertNull(destination.active.value)
        assertTrue(calls.isEmpty())
    }
}
