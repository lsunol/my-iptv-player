package dev.lluissunol.iptv.player.dlna

import org.xml.sax.Attributes
import org.xml.sax.InputSource
import org.xml.sax.helpers.DefaultHandler
import java.io.StringReader
import javax.xml.parsers.SAXParserFactory

/**
 * Hardened SAX entry point. `XmlPullParser` is a stub on the JVM unit-test
 * classpath, and SAX is available on both. A `<!DOCTYPE` is refused before
 * parsing (XXE / entity expansion); not every `setFeature` exists on Android,
 * so the check on the text is the guarantee, the features are best-effort.
 */
internal object SafeXml {
    const val MAX_CHARS = 256 * 1024

    fun parse(xml: String, handler: DefaultHandler): Boolean {
        if (xml.length > MAX_CHARS || xml.contains("<!DOCTYPE", ignoreCase = true) ||
            xml.contains("<!ENTITY", ignoreCase = true)
        ) return false
        return try {
            val factory = SAXParserFactory.newInstance()
            factory.isNamespaceAware = true
            runCatching { factory.setFeature("http://xml.org/sax/features/external-general-entities", false) }
            runCatching { factory.setFeature("http://xml.org/sax/features/external-parameter-entities", false) }
            factory.newSAXParser().parse(InputSource(StringReader(xml)), handler)
            true
        } catch (_: Exception) {
            false
        }
    }
}

/** Leaf elements of a document by local name (last occurrence wins) plus whether a `Fault` was seen. */
internal class LeafCollector : DefaultHandler() {
    val values = HashMap<String, String>()
    var sawFault = false
    private val text = StringBuilder()
    private var hasChild = BooleanArray(64)
    private var depth = 0

    override fun startElement(uri: String?, localName: String, qName: String?, attributes: Attributes?) {
        if (localName == "Fault") sawFault = true
        if (depth > 0 && depth <= hasChild.size) hasChild[depth - 1] = true
        if (depth < hasChild.size) hasChild[depth] = false
        depth++
        text.setLength(0)
    }

    override fun characters(ch: CharArray, start: Int, length: Int) {
        if (text.length < MAX_LEAF) text.append(ch, start, length)
    }

    override fun endElement(uri: String?, localName: String, qName: String?) {
        depth--
        if (depth < hasChild.size && !hasChild[depth]) values[localName] = text.toString().trim()
        text.setLength(0)
    }

    private companion object { const val MAX_LEAF = 16 * 1024 }
}
