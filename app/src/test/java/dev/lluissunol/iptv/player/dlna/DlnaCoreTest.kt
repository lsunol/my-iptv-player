package dev.lluissunol.iptv.player.dlna

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

internal fun fixture(name: String): String =
    DlnaCoreTest::class.java.getResourceAsStream("/dlna/$name")!!.readBytes().toString(Charsets.UTF_8)

class DlnaCoreTest {
    // ---- SSDP ----
    @Test fun ssdpResponseParsesCaseInsensitiveHeadersWithCrlf() {
        val bytes = fixture("ssdp-renderer.txt").toByteArray()
        val r = SsdpMessage.parseResponse(bytes)!!
        assertEquals("http://192.168.1.50:9197/dmr", r.location)
        assertEquals(SsdpMessage.RENDERER_ST, r.st)
        assertTrue(r.usn!!.startsWith("uuid:"))
    }

    @Test fun ssdpResponseAcceptsBareLf() {
        val text = "HTTP/1.1 200 OK\nLOCATION: http://10.0.0.2/d.xml\nst: x\n\n"
        assertEquals("http://10.0.0.2/d.xml", SsdpMessage.parseResponse(text.toByteArray())!!.location)
    }

    @Test fun ssdpRejectsNonResponsesAndOversize() {
        assertNull(SsdpMessage.parseResponse("NOTIFY * HTTP/1.1\r\nLOCATION: http://10.0.0.2/\r\n\r\n".toByteArray()))
        assertNull(SsdpMessage.parseResponse("HTTP/1.1 200 OK\r\nST: x\r\n\r\n".toByteArray()))
        assertNull(SsdpMessage.parseResponse(ByteArray(9 * 1024) { 'a'.code.toByte() }))
        assertNull(SsdpMessage.parseResponse("HTTP/1.1 200 OK\r\nLOCATION: ftp://10.0.0.2/\r\n\r\n".toByteArray()))
    }

    @Test fun mSearchIsWellFormed() {
        val m = SsdpMessage.mSearch()
        assertTrue(m.startsWith("M-SEARCH * HTTP/1.1\r\n"))
        assertTrue(m.contains("ST: ${SsdpMessage.RENDERER_ST}"))
        assertTrue(m.endsWith("\r\n\r\n"))
    }

    // ---- device description ----
    @Test fun nestedRendererWithRelativeControlUrlResolvesAgainstLocation() {
        val d = DeviceDescription.parse(fixture("description-nested.xml"), "http://192.168.1.50:9197/dmr")!!
        assertEquals("Living Room TV", d.name)
        assertEquals("Synthetic Corp", d.manufacturer)
        assertEquals("QX-1", d.model)
        assertEquals("192.168.1.50", d.host)
        assertEquals("http://192.168.1.50:9197/upnp/control/avt", d.controlUrl)
        assertEquals("http://192.168.1.50:9197/upnp/control/cm", d.connectionUrl)
        assertEquals("uuid:00000000-0000-0000-0000-000000000001", d.id)
    }

    @Test fun urlBaseWinsOverLocation() {
        val xml = fixture("description-nested.xml")
            .replace("<root xmlns=\"urn:schemas-upnp-org:device-1-0\">",
                "<root xmlns=\"urn:schemas-upnp-org:device-1-0\"><URLBase>http://192.168.1.50:1234/</URLBase>")
        val d = DeviceDescription.parse(xml, "http://192.168.1.50:9197/dmr")!!
        assertEquals("http://192.168.1.50:1234/upnp/control/avt", d.controlUrl)
    }

    @Test fun doctypeIsRejected() {
        assertNull(DeviceDescription.parse(fixture("description-doctype.xml"), "http://192.168.1.50/d"))
    }

    @Test fun malformedOrNonRendererIsRejected() {
        assertNull(DeviceDescription.parse("<root><device>", "http://192.168.1.50/d"))
        val noAv = fixture("description-nested.xml").replace("AVTransport", "Other")
        assertNull(DeviceDescription.parse(noAv, "http://192.168.1.50/d"))
        assertNull(DeviceDescription.parse("x".repeat(SafeXml.MAX_CHARS + 1), "http://192.168.1.50/d"))
    }

    // ---- SOAP ----
    @Test fun envelopeEscapesArgumentsOnce() {
        val xml = Soap.envelope(DeviceDescription.AV_TRANSPORT, "SetAVTransportURI",
            listOf("InstanceID" to "0", "CurrentURI" to "http://h/a.m3u8?u=1&p=<2>"))
        assertTrue(xml.contains("<CurrentURI>http://h/a.m3u8?u=1&amp;p=&lt;2&gt;</CurrentURI>"))
        assertTrue(xml.contains("<u:SetAVTransportURI xmlns:u=\"${DeviceDescription.AV_TRANSPORT}\">"))
        assertEquals("\"${DeviceDescription.AV_TRANSPORT}#Play\"", Soap.soapActionHeader(DeviceDescription.AV_TRANSPORT, "Play"))
    }

    @Test fun faultCodeIsRead() {
        assertEquals(SoapResult.Fault(714), Soap.parse(fixture("fault-714.xml"), httpOk = false))
        assertEquals(SoapResult.Fault(714), Soap.parse(fixture("fault-714.xml"), httpOk = true))
    }

    @Test fun responseValuesAreRead() {
        val ok = Soap.parse(fixture("transport-info-stopped.xml"), httpOk = true) as SoapResult.Ok
        assertEquals("STOPPED", ok.values["CurrentTransportState"])
        val sink = Soap.parse(fixture("protocolinfo-sink.xml"), httpOk = true) as SoapResult.Ok
        assertTrue(sink.values["Sink"]!!.contains("video/mp4"))
    }

    @Test fun httpFailureWithoutBodyIsAFault() {
        assertEquals(SoapResult.Fault(null), Soap.parse("", httpOk = false))
        assertTrue(Soap.parse("", httpOk = true) is SoapResult.Ok)
    }

    // ---- DIDL ----
    @Test fun didlEscapesTitleAndUrlAndSurvivesTheEnvelope() {
        val didl = Didl.item("A & B <HD>", "http://h/x.m3u8?a=1&b=2", DlnaMedia.protocolInfo("video/mp2t"))
        assertTrue(didl.contains("<dc:title>A &amp; B &lt;HD&gt;</dc:title>"))
        assertTrue(didl.contains(">http://h/x.m3u8?a=1&amp;b=2</res>"))
        assertTrue(didl.contains("object.item.videoItem"))
        val env = Soap.envelope(DeviceDescription.AV_TRANSPORT, "SetAVTransportURI", listOf("CurrentURIMetaData" to didl))
        // The envelope parses and gives the DIDL back byte for byte (escaped exactly twice in the wire form).
        val back = Soap.parse(env, true) as SoapResult.Ok
        assertEquals(didl, back.values["CurrentURIMetaData"])
        assertNotNull(back.values["CurrentURIMetaData"])
    }

    // ---- media rules ----
    @Test fun classifyIgnoresQueryAndFragment() {
        assertEquals(DlnaKind.HLS, DlnaMedia.classify("http://h/live/u/p/1.m3u8?token=a.ts"))
        assertEquals(DlnaKind.TS, DlnaMedia.classify("http://h/live/u/p/1.TS"))
        assertEquals(DlnaKind.MP4, DlnaMedia.classify("http://h/m.mp4#x"))
        assertNull(DlnaMedia.classify("http://h/live/u/p/1"))
        assertNull(DlnaMedia.classify("http://h/a.mkv"))
    }

    @Test fun mimeCandidatesPreferWhatTheSinkAdvertises() {
        assertEquals(listOf("application/vnd.apple.mpegurl", "application/x-mpegURL"),
            DlnaMedia.mimeCandidates(DlnaKind.HLS, emptySet()))
        val sink = DlnaMedia.parseSinkMimes(fixture("protocolinfo-sink.xml").substringAfter("<Sink>").substringBefore("</Sink>"))
        assertTrue("video/mp4" in sink && "video/mp2t" in sink && "audio/L16" !in sink)
        assertEquals(listOf("application/x-mpegURL", "application/vnd.apple.mpegurl"),
            DlnaMedia.mimeCandidates(DlnaKind.HLS, sink))
        assertEquals(listOf("video/mp2t", "video/mpeg"), DlnaMedia.mimeCandidates(DlnaKind.TS, sink))
        assertEquals(listOf("video/mp4"), DlnaMedia.mimeCandidates(DlnaKind.MP4, emptySet()))
    }

    @Test fun protocolInfoHasNoProfileName() {
        val pi = DlnaMedia.protocolInfo("video/mp2t")
        assertTrue(pi.startsWith("http-get:*:video/mp2t:DLNA.ORG_OP=00;"))
        assertFalse(pi.contains("DLNA.ORG_PN"))
    }

    // ---- local network rule ----
    @Test fun onlyPrivateOrLinkLocalLiteralsAreLocal() {
        assertTrue(LocalNetwork.isLocalIpv4("192.168.1.50"))
        assertTrue(LocalNetwork.isLocalIpv4("10.1.2.3"))
        assertTrue(LocalNetwork.isLocalIpv4("172.16.0.9"))
        assertTrue(LocalNetwork.isLocalIpv4("169.254.3.4"))
        assertFalse(LocalNetwork.isLocalIpv4("8.8.8.8"))
        assertFalse(LocalNetwork.isLocalIpv4("tv.example.com"))
        assertFalse(LocalNetwork.isLocalIpv4("192.168.1.300"))
        assertFalse(LocalNetwork.isLocalIpv4(null))
    }
}

class LanPickerTest {
    private fun c(h: String, lan: Boolean = true, vpn: Boolean = false, ok: Boolean = true, active: Boolean = false, vararg ip: String) =
        LanCandidate(h, lan, vpn, ok, active, ip.toList())

    @org.junit.Test fun ignoresMobileData() {
        org.junit.Assert.assertNull(LanPicker.pick(listOf(c("cell", lan = false)), null))
    }

    @org.junit.Test fun prefersTheSubnetOfTheTarget() {
        val picked = LanPicker.pick(
            listOf(c("a", active = true, ip = arrayOf("10.0.0.5")), c("b", ok = false, ip = arrayOf("192.168.50.12"))),
            "192.168.50.4"
        )
        org.junit.Assert.assertEquals("b", picked)
    }

    @org.junit.Test fun prefersNonVpnThenValidatedThenActive() {
        org.junit.Assert.assertEquals("w", LanPicker.pick(listOf(c("v", vpn = true, active = true), c("w", ok = false)), null))
        org.junit.Assert.assertEquals("ok", LanPicker.pick(listOf(c("bad", ok = false, active = true), c("ok")), null))
    }

    @org.junit.Test fun lanWithoutInternetIsStillUsable() {
        org.junit.Assert.assertEquals("x", LanPicker.pick(listOf(c("x", ok = false)), "192.168.1.9"))
    }

    @org.junit.Test fun logMessagesNeverCarryUrls() {
        val d = DlnaLog.describe(java.io.IOException("failed http://u:p@host/live/u/p/1.m3u8 now"))
        org.junit.Assert.assertFalse(d.contains("host/live"))
        org.junit.Assert.assertTrue(d.contains("<url>"))
    }
}
