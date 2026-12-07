package dev.lluissunol.iptv.player.dlna

internal object Didl {
    /**
     * DIDL-Lite for one video item. Title and URL are XML-escaped once here;
     * the SOAP envelope escapes the whole document again when it is sent as
     * `CurrentURIMetaData`, which is what makes `&` in Xtream URLs survive.
     */
    fun item(title: String, url: String, protocolInfo: String): String =
        "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" " +
            "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" " +
            "xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">" +
            "<item id=\"0\" parentID=\"-1\" restricted=\"1\">" +
            "<dc:title>${Soap.escape(title)}</dc:title>" +
            "<upnp:class>object.item.videoItem</upnp:class>" +
            "<res protocolInfo=\"${Soap.escape(protocolInfo)}\">${Soap.escape(url)}</res>" +
            "</item></DIDL-Lite>"
}
