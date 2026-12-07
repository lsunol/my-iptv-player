package dev.lluissunol.iptv.player.dlna

/** Result of one SOAP action. */
internal sealed interface SoapResult {
    data class Ok(val values: Map<String, String>) : SoapResult

    /** UPnP error; [code] is `errorCode` (714 illegal MIME, 701 transition not available, 606 unauthorized...). */
    data class Fault(val code: Int?) : SoapResult
}

internal object Soap {
    fun escape(s: String): String {
        val sb = StringBuilder(s.length + 16)
        for (c in s) when (c) {
            '&' -> sb.append("&amp;")
            '<' -> sb.append("&lt;")
            '>' -> sb.append("&gt;")
            '"' -> sb.append("&quot;")
            '\'' -> sb.append("&apos;")
            else -> sb.append(c)
        }
        return sb.toString()
    }

    /** Every argument value is escaped here, once. Callers pass raw text. */
    fun envelope(serviceType: String, action: String, args: List<Pair<String, String>>): String {
        val body = args.joinToString("") { (k, v) -> "<$k>${escape(v)}</$k>" }
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
            "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" " +
            "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">" +
            "<s:Body><u:$action xmlns:u=\"$serviceType\">$body</u:$action></s:Body></s:Envelope>"
    }

    fun soapActionHeader(serviceType: String, action: String) = "\"$serviceType#$action\""

    /** Parses a SOAP body; [httpOk] is whether the HTTP status was 2xx. */
    fun parse(xml: String, httpOk: Boolean): SoapResult {
        val leaves = LeafCollector()
        val parsed = SafeXml.parse(xml, leaves)
        if (parsed && (leaves.sawFault || leaves.values.containsKey("errorCode"))) {
            return SoapResult.Fault(leaves.values["errorCode"]?.toIntOrNull())
        }
        if (!httpOk) return SoapResult.Fault(null)
        return SoapResult.Ok(if (parsed) leaves.values else emptyMap())
    }
}
