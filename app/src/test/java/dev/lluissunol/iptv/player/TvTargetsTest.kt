package dev.lluissunol.iptv.player

import dev.lluissunol.iptv.player.dlna.DlnaKind
import dev.lluissunol.iptv.player.dlna.DlnaRenderer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TvTargetsTest {
    private fun dlna(id: String, name: String, host: String) =
        DlnaRenderer(id, name, null, null, host, "http://$host/c")

    private fun cast(id: String, name: String, ip: String? = null) = CastCandidate(id, name, ip)

    @Test fun sameIpGroupsEvenWithDifferentNames() {
        val e = TvTargets.merge(listOf(cast("c", "Salón", "192.168.1.9")), listOf(dlna("d", "[TV] Living", "192.168.1.9")))
        assertEquals(1, e.size)
        assertTrue(e.single().grouped)
    }

    @Test fun sameUniqueNameGroupsWhenNoIpContradicts() {
        val e = TvTargets.merge(listOf(cast("c", "Salón")), listOf(dlna("d", "  salón ", "192.168.1.9")))
        assertTrue(e.single().grouped)
    }

    @Test fun sameNameButDifferentIpStaysSeparate() {
        val e = TvTargets.merge(listOf(cast("c", "Salón", "192.168.1.8")), listOf(dlna("d", "Salón", "192.168.1.9")))
        assertEquals(2, e.size)
        assertTrue(e.none { it.grouped })
    }

    @Test fun ambiguousNamesStaySeparate() {
        val e = TvTargets.merge(
            listOf(cast("c1", "TV"), cast("c2", "TV")),
            listOf(dlna("d", "TV", "192.168.1.9"))
        )
        assertEquals(3, e.size)
        assertTrue(e.none { it.grouped })
    }

    @Test fun defaultsCastForHlsAndMp4DlnaForTs() {
        val both = TvTargets.merge(listOf(cast("c", "A", "1.1.1.1")), listOf(dlna("d", "A", "1.1.1.1"))).single()
        assertEquals(TvProtocol.CAST, TvTargets.protocolFor(both, DlnaKind.HLS))
        assertEquals(TvProtocol.CAST, TvTargets.protocolFor(both, DlnaKind.MP4))
        assertEquals(TvProtocol.DLNA, TvTargets.protocolFor(both, DlnaKind.TS))
        assertEquals(TvProtocol.DLNA, TvTargets.protocolFor(both, DlnaKind.HLS, preferDlna = true))
        assertNull(TvTargets.protocolFor(both, null))
    }

    @Test fun singleProtocolEntriesAreDisabledWhenTheyCannotPlay() {
        val castOnly = TvEntry("A", cast("c", "A"), null)
        val dlnaOnly = TvEntry("B", null, dlna("d", "B", "192.168.1.9"))
        assertNull(TvTargets.protocolFor(castOnly, DlnaKind.TS))
        assertEquals(TvProtocol.CAST, TvTargets.protocolFor(castOnly, DlnaKind.HLS))
        assertEquals(TvProtocol.DLNA, TvTargets.protocolFor(dlnaOnly, DlnaKind.TS))
        assertNull(TvTargets.protocolFor(dlnaOnly, null))
    }

    @Test fun browsePicksCastWhenOfferedElseDlna() {
        val c = cast("c", "Salón")
        val d = dlna("d", "Salón", "192.168.1.9")
        assertEquals(TvProtocol.CAST, TvTargets.protocolForBrowse(TvEntry("Salón", c, d)))
        assertEquals(TvProtocol.CAST, TvTargets.protocolForBrowse(TvEntry("Salón", c, null)))
        assertEquals(TvProtocol.DLNA, TvTargets.protocolForBrowse(TvEntry("Salón", null, d)))
        assertNull(TvTargets.protocolForBrowse(TvEntry("Salón", null, null)))
    }
}
