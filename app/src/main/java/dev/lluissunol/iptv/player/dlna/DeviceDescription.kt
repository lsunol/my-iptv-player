package dev.lluissunol.iptv.player.dlna

import org.xml.sax.Attributes
import org.xml.sax.helpers.DefaultHandler
import java.net.URI

/** A UPnP MediaRenderer with an AVTransport service, ready to be controlled. */
internal data class DlnaRenderer(
    /** UDN when the device advertises one, otherwise its location. */
    val id: String,
    val name: String,
    val manufacturer: String?,
    val model: String?,
    /** Host (IP) the device answered from; every later request must stay on it. */
    val host: String,
    val controlUrl: String,
    /** ConnectionManager control URL (for `GetProtocolInfo`), if advertised. */
    val connectionUrl: String? = null,
    /** MIME types the renderer's `GetProtocolInfo` lists; empty until asked. */
    val sinkMimes: Set<String> = emptySet()
)

internal object DeviceDescription {
    const val AV_TRANSPORT = "urn:schemas-upnp-org:service:AVTransport:1"
    const val CONNECTION_MANAGER = "urn:schemas-upnp-org:service:ConnectionManager:1"

    private class Dev {
        var type = ""
        var name = ""
        var manufacturer: String? = null
        var model: String? = null
        var udn: String? = null
        var avControl: String? = null
        var cmControl: String? = null
    }

    private class Handler : DefaultHandler() {
        val devices = ArrayList<Dev>()
        var urlBase: String? = null
        private val stack = ArrayList<Dev>()
        private val names = ArrayList<String>()
        private val text = StringBuilder()
        private var serviceType: String? = null
        private var serviceControl: String? = null

        override fun startElement(uri: String?, localName: String, qName: String?, attributes: Attributes?) {
            names.add(localName)
            text.setLength(0)
            when (localName) {
                "device" -> stack.add(Dev())
                "service" -> { serviceType = null; serviceControl = null }
            }
        }

        override fun characters(ch: CharArray, start: Int, length: Int) {
            if (text.length < 4096) text.append(ch, start, length)
        }

        override fun endElement(uri: String?, localName: String, qName: String?) {
            val value = text.toString().trim()
            val parent = names.getOrNull(names.size - 2)
            val dev = stack.lastOrNull()
            when {
                localName == "device" -> { stack.removeLastOrNull()?.let(devices::add) }
                localName == "URLBase" && parent == "root" -> urlBase = value
                dev != null && parent == "device" -> when (localName) {
                    "deviceType" -> dev.type = value
                    "friendlyName" -> dev.name = value
                    "manufacturer" -> dev.manufacturer = value.ifEmpty { null }
                    "modelName" -> dev.model = value.ifEmpty { null }
                    "UDN" -> dev.udn = value.ifEmpty { null }
                }
                parent == "service" -> when (localName) {
                    "serviceType" -> serviceType = value
                    "controlURL" -> serviceControl = value
                }
                localName == "service" && dev != null ->
                    when (serviceType) {
                        AV_TRANSPORT -> if (dev.avControl == null) dev.avControl = serviceControl
                        CONNECTION_MANAGER -> if (dev.cmControl == null) dev.cmControl = serviceControl
                    }
            }
            names.removeLastOrNull()
            text.setLength(0)
        }
    }

    /**
     * Reads the first MediaRenderer (also inside nested `deviceList`s) that has
     * an AVTransport control URL. [location] is the URL the description came
     * from; relative control URLs resolve against `URLBase` or, without it,
     * against [location]. Returns null for malformed XML, a DOCTYPE, or a
     * device without AVTransport.
     */
    fun parse(xml: String, location: String): DlnaRenderer? {
        val handler = Handler()
        if (!SafeXml.parse(xml, handler)) return null
        val dev = handler.devices.firstOrNull { d ->
            d.type.contains("MediaRenderer", ignoreCase = true) && !d.avControl.isNullOrEmpty()
        } ?: return null
        val base = handler.urlBase?.takeIf { it.isNotEmpty() } ?: location
        val control = resolve(base, dev.avControl!!) ?: return null
        val host = hostOf(location) ?: return null
        return DlnaRenderer(
            id = dev.udn ?: location,
            name = dev.name.ifEmpty { host },
            manufacturer = dev.manufacturer,
            model = dev.model,
            host = host,
            controlUrl = control,
            connectionUrl = dev.cmControl?.takeIf { it.isNotEmpty() }?.let { resolve(base, it) }
        )
    }

    fun resolve(base: String, relative: String): String? = try {
        URI(base).resolve(relative).toString()
    } catch (_: Exception) {
        null
    }

    fun hostOf(url: String): String? = try { URI(url).host } catch (_: Exception) { null }

    fun portOf(url: String): Int? = try { URI(url).port.takeIf { it > 0 } } catch (_: Exception) { null }
}
