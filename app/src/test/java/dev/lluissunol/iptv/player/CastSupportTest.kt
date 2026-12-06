package dev.lluissunol.iptv.player

import androidx.media3.common.MimeTypes
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CastSupportTest {
    @Test fun hlsIsCastable() {
        assertEquals(MimeTypes.APPLICATION_M3U8, castMimeType("http://h.example/live/u/p/1.m3u8"))
        assertEquals(MimeTypes.APPLICATION_M3U8, castMimeType("http://h.example/a.M3U8?token=x"))
    }

    @Test fun mp4IsCastable() {
        assertEquals(MimeTypes.VIDEO_MP4, castMimeType("http://h.example/movie/u/p/9.mp4"))
    }

    @Test fun rawTsAndUnknownAreNotCastable() {
        assertNull(castMimeType("http://h.example/live/u/p/1.ts"))
        assertNull(castMimeType("http://h.example/live/u/p/1"))
        assertNull(castMimeType("http://h.example/a.mkv"))
        assertFalse(isCastable("http://h.example/x.ts?file=a.m3u8"))
    }

    @Test fun extensionInQueryOrFragmentIsIgnored() {
        assertTrue(isCastable("http://h.example/x.m3u8#frag.ts"))
    }

    @Test fun castMessagesDependOnFormat() {
        assertEquals(castPlaybackMessage(false), castPlaybackMessage(false))
        assertTrue(castPlaybackMessage(true) != castPlaybackMessage(false))
    }
}
