#!/usr/bin/env python3
"""
Generates ios/OpenIPTV/Resources/Localizable.xcstrings from the Android
resources (app/src/main/res/values*/strings.xml), so both apps share one set
of translations. Keys are the Android resource names.

  python3 -I ios/scripts/gen_strings.py <repo-root>

Conversion rules:
  %1$s -> %1$@     %1$d -> %1$lld     (inside plurals %1$s -> %1$lld: the
  plural rule needs a number, and the Swift side passes an Int)
  \\' \\" \\n \\@ \\? are unescaped.

iOS-only strings live in IOS_EXTRA below with all 7 languages; keep them in
sync with the rule in AGENTS.md: "new strings must be added to all 7 files".
"""
import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

LANGS = {"": "en", "-es": "es", "-ca": "ca", "-de": "de", "-fr": "fr", "-it": "it", "-pt": "pt"}

IOS_EXTRA = {
    "ios_player_err_vlc": {
        "en": "Neither the native player nor the compatibility player (VLC) could play this channel. The provider may be down or the stream damaged; try again later or another variant.",
        "es": "Ni el reproductor nativo ni el de compatibilidad (VLC) han podido reproducir este canal. Puede que el proveedor no responda o que el flujo esté dañado; prueba más tarde u otra variante.",
        "ca": "Ni el reproductor natiu ni el de compatibilitat (VLC) han pogut reproduir aquest canal. Potser el proveïdor no respon o el flux està malmès; prova-ho més tard o una altra variant.",
        "de": "Weder der native Player noch der Kompatibilitäts-Player (VLC) konnte diesen Sender abspielen. Der Anbieter antwortet eventuell nicht oder der Stream ist beschädigt; versuche es später oder eine andere Variante.",
        "fr": "Ni le lecteur natif ni le lecteur de compatibilité (VLC) n'ont pu lire cette chaîne. Le fournisseur ne répond peut-être pas ou le flux est endommagé ; réessayez plus tard ou une autre variante.",
        "it": "Né il lettore nativo né quello di compatibilità (VLC) sono riusciti a riprodurre questo canale. Il provider potrebbe non rispondere o il flusso essere danneggiato; riprova più tardi o un'altra variante.",
        "pt": "Nem o leitor nativo nem o de compatibilidade (VLC) conseguiram reproduzir este canal. O fornecedor pode não estar a responder ou o fluxo estar danificado; tente mais tarde ou outra variante.",
    },
    "ios_player_reconnecting": {
        "en": "Connection lost, reconnecting…",
        "es": "Se ha cortado la conexión, reconectando…",
        "ca": "S'ha tallat la connexió, reconnectant…",
        "de": "Verbindung unterbrochen, neu verbinden…",
        "fr": "Connexion perdue, reconnexion…",
        "it": "Connessione interrotta, riconnessione…",
        "pt": "A ligação caiu, a religar…",
    },
    "ios_player_compat_badge": {
        "en": "Compatibility mode", "es": "Modo compatibilidad", "ca": "Mode compatibilitat",
        "de": "Kompatibilitätsmodus", "fr": "Mode compatibilité", "it": "Modalità compatibilità",
        "pt": "Modo de compatibilidade",
    },
    "ios_player_compat_hint": {
        "en": "This channel uses a format the native player cannot decode, so it plays with VLC. AirPlay only works here by mirroring the screen.",
        "es": "Este canal usa un formato que el reproductor nativo no puede decodificar, así que se reproduce con VLC. Aquí AirPlay solo funciona duplicando la pantalla.",
        "ca": "Aquest canal fa servir un format que el reproductor natiu no pot descodificar, així que es reprodueix amb VLC. Aquí AirPlay només funciona duplicant la pantalla.",
        "de": "Dieser Sender nutzt ein Format, das der native Player nicht dekodieren kann, daher läuft er mit VLC. AirPlay funktioniert hier nur per Bildschirmsynchronisierung.",
        "fr": "Cette chaîne utilise un format que le lecteur natif ne sait pas décoder, elle est donc lue avec VLC. Ici, AirPlay ne fonctionne qu'en recopie d'écran.",
        "it": "Questo canale usa un formato che il lettore nativo non sa decodificare, quindi viene riprodotto con VLC. Qui AirPlay funziona solo duplicando lo schermo.",
        "pt": "Este canal usa um formato que o leitor nativo não consegue descodificar, por isso é reproduzido com o VLC. Aqui o AirPlay só funciona espelhando o ecrã.",
    },
    "ios_pause": {
        "en": "Pause", "es": "Pausa", "ca": "Pausa", "de": "Pause", "fr": "Pause", "it": "Pausa", "pt": "Pausa",
    },
    "ios_start_on_all": {
        "en": "This playlist has no live channels, so it opens on All.",
        "es": "Esta lista no tiene canales en directo, así que se abre en Todo.",
        "ca": "Aquesta llista no té canals en directe, així que s'obre a Tot.",
        "de": "Diese Liste hat keine Live-Sender, daher öffnet sie sich unter Alle.",
        "fr": "Cette liste n'a pas de chaînes en direct, elle s'ouvre donc sur Tout.",
        "it": "Questa lista non ha canali in diretta, quindi si apre su Tutto.",
        "pt": "Esta lista não tem canais em direto, por isso abre em Tudo.",
    },
    "ios_lists_empty": {
        "en": "Open IPTV comes empty. Add the playlist your provider gave you to start.",
        "es": "Open IPTV viene vacía. Añade la lista que te dio tu proveedor para empezar.",
        "ca": "Open IPTV ve buida. Afegeix la llista que et va donar el teu proveïdor per començar.",
        "de": "Open IPTV ist leer. Füge die Liste deines Anbieters hinzu, um zu starten.",
        "fr": "Open IPTV est livrée vide. Ajoutez la liste fournie par votre fournisseur pour commencer.",
        "it": "Open IPTV è vuota. Aggiungi la lista che ti ha dato il tuo provider per iniziare.",
        "pt": "O Open IPTV vem vazio. Adicione a lista que o seu fornecedor lhe deu para começar.",
    },
    "ios_list_privacy_help": {
        "en": "It is stored only on this device and is never sent to any server.",
        "es": "Se guarda solo en este dispositivo y nunca se envía a ningún servidor.",
        "ca": "Es desa només en aquest dispositiu i mai s'envia a cap servidor.",
        "de": "Sie wird nur auf diesem Gerät gespeichert und nie an einen Server gesendet.",
        "fr": "Elle est enregistrée uniquement sur cet appareil et n'est jamais envoyée à un serveur.",
        "it": "Viene salvata solo su questo dispositivo e non viene mai inviata a nessun server.",
        "pt": "É guardada apenas neste dispositivo e nunca é enviada para nenhum servidor.",
    },
    "ios_airplay_hint": {
        "en": "Use AirPlay to watch on an Apple TV or an AirPlay-compatible TV.",
        "es": "Usa AirPlay para verlo en un Apple TV o en una tele compatible con AirPlay.",
        "ca": "Fes servir AirPlay per veure-ho en un Apple TV o en una tele compatible amb AirPlay.",
        "de": "Nutze AirPlay, um auf einem Apple TV oder einem AirPlay-fähigen Fernseher zu schauen.",
        "fr": "Utilisez AirPlay pour regarder sur une Apple TV ou un téléviseur compatible AirPlay.",
        "it": "Usa AirPlay per guardare su una Apple TV o su una TV compatibile con AirPlay.",
        "pt": "Use o AirPlay para ver numa Apple TV ou numa TV compatível com AirPlay.",
    },
    "ios_done": {
        "en": "Done", "es": "Listo", "ca": "Fet", "de": "Fertig", "fr": "OK", "it": "Fine", "pt": "OK",
    },
    "ios_edit": {
        "en": "Edit", "es": "Editar", "ca": "Edita", "de": "Bearbeiten", "fr": "Modifier", "it": "Modifica", "pt": "Editar",
    },
    "ios_folders_all_channels": {
        "en": "All channels", "es": "Todos los canales", "ca": "Tots els canals", "de": "Alle Sender",
        "fr": "Toutes les chaînes", "it": "Tutti i canali", "pt": "Todos os canais",
    },
    "ios_group_none": {
        "en": "No group", "es": "Sin grupo", "ca": "Sense grup", "de": "Ohne Gruppe",
        "fr": "Sans groupe", "it": "Senza gruppo", "pt": "Sem grupo",
    },
    "ios_groups_back": {
        "en": "Groups", "es": "Grupos", "ca": "Grups", "de": "Gruppen", "fr": "Groupes", "it": "Gruppi", "pt": "Grupos",
    },
    "ios_groups_back_cd": {
        "en": "Back to groups", "es": "Volver a los grupos", "ca": "Torna als grups", "de": "Zurück zu den Gruppen",
        "fr": "Retour aux groupes", "it": "Torna ai gruppi", "pt": "Voltar aos grupos",
    },
    "ios_epg_next": {
        "en": "Next %1$@ %2$@", "es": "Después %1$@ %2$@", "ca": "Després %1$@ %2$@", "de": "Danach %1$@ %2$@",
        "fr": "Ensuite %1$@ %2$@", "it": "Dopo %1$@ %2$@", "pt": "A seguir %1$@ %2$@",
    },
    "ios_epg_now_cd": {
        "en": "On now: %1$@, until %2$@", "es": "Ahora: %1$@, hasta las %2$@", "ca": "Ara: %1$@, fins a les %2$@", "de": "Jetzt: %1$@, bis %2$@",
        "fr": "En ce moment : %1$@, jusqu'à %2$@", "it": "Ora: %1$@, fino alle %2$@", "pt": "Agora: %1$@, até às %2$@",
    },
    "ios_epg_on_now": {
        "en": "On now · %1$@–%2$@", "es": "Ahora · %1$@–%2$@", "ca": "Ara · %1$@–%2$@", "de": "Jetzt · %1$@–%2$@",
        "fr": "En ce moment · %1$@–%2$@", "it": "Ora · %1$@–%2$@", "pt": "Agora · %1$@–%2$@",
    },
    "ios_resume_title": {
        "en": "Continue watching", "es": "Seguir viendo", "ca": "Continua mirant", "de": "Weiterschauen",
        "fr": "Reprendre", "it": "Continua a guardare", "pt": "Continuar a ver",
    },
    "ios_player_err_tv_refused": {
        "en": "The provider refused the TV (HTTP 403). Your account may already be in use on another device, or the provider may block TV players. Close the channel on other devices and try again, or use Screen Mirroring from Control Center: the phone plays the channel and the TV shows it.",
        "es": "El proveedor ha rechazado la tele (HTTP 403). Puede que tu cuenta ya esté en uso en otro dispositivo o que el proveedor bloquee los reproductores de las teles. Cierra el canal en los otros dispositivos y vuelve a probar, o usa Duplicar pantalla desde el Centro de control: el móvil reproduce el canal y la tele lo muestra.",
        "ca": "El proveïdor ha rebutjat la tele (HTTP 403). Potser el teu compte ja s'està fent servir en un altre dispositiu o el proveïdor bloqueja els reproductors de les teles. Tanca el canal als altres dispositius i torna-ho a provar, o fes servir Duplicar pantalla des del Centre de control: el mòbil reprodueix el canal i la tele el mostra.",
        "de": "Der Anbieter hat den Fernseher abgelehnt (HTTP 403). Dein Konto wird vielleicht schon auf einem anderen Gerät genutzt, oder der Anbieter sperrt TV-Player. Schließe den Sender auf anderen Geräten und versuche es erneut, oder nutze die Bildschirmsynchronisierung im Kontrollzentrum: Das Handy spielt den Sender ab, der Fernseher zeigt ihn.",
        "fr": "Le fournisseur a refusé la TV (HTTP 403). Votre compte est peut-être déjà utilisé sur un autre appareil, ou le fournisseur bloque les lecteurs des TV. Fermez la chaîne sur les autres appareils et réessayez, ou utilisez la Recopie de l'écran depuis le Centre de contrôle : le téléphone lit la chaîne et la TV l'affiche.",
        "it": "Il provider ha rifiutato la TV (HTTP 403). Il tuo account potrebbe essere già in uso su un altro dispositivo, oppure il provider blocca i lettori delle TV. Chiudi il canale sugli altri dispositivi e riprova, oppure usa Duplica schermo dal Centro di Controllo: il telefono riproduce il canale e la TV lo mostra.",
        "pt": "O fornecedor recusou a TV (HTTP 403). A sua conta pode já estar em uso noutro dispositivo, ou o fornecedor bloqueia os leitores das TV. Feche o canal nos outros dispositivos e tente de novo, ou use o Espelhamento do ecrã a partir da Central de controlo: o telemóvel reproduz o canal e a TV mostra-o.",
    },
}


def convert(text: str, plural: bool) -> str:
    text = text.replace("\\'", "'").replace('\\"', '"').replace("\\n", "\n")
    text = text.replace("\\@", "@").replace("\\?", "?")
    string_spec = "lld" if plural else "@"
    text = re.sub(r"%(\d+\$)?s", lambda m: "%" + (m.group(1) or "") + string_spec, text)
    text = re.sub(r"%(\d+\$)?d", lambda m: "%" + (m.group(1) or "") + "lld", text)
    return text


def unit(value: str) -> dict:
    return {"stringUnit": {"state": "translated", "value": value}}


def main(root: Path) -> None:
    res = root / "app/src/main/res"
    strings: dict = {}
    for suffix, lang in LANGS.items():
        path = res / f"values{suffix}/strings.xml"
        tree = ET.parse(path)
        for node in tree.getroot():
            name = node.get("name")
            if node.tag == "string":
                if node.get("translatable") == "false" and lang != "en":
                    continue
                value = convert("".join(node.itertext()), plural=False)
                entry = strings.setdefault(name, {"localizations": {}})
                entry["localizations"][lang] = unit(value)
            elif node.tag == "plurals":
                forms = {}
                for item in node.findall("item"):
                    forms[item.get("quantity")] = unit(convert("".join(item.itertext()), plural=True))
                entry = strings.setdefault(name, {"localizations": {}})
                entry["localizations"][lang] = {"variations": {"plural": forms}}
    for key, values in IOS_EXTRA.items():
        strings[key] = {"localizations": {lang: unit(text) for lang, text in values.items()}}

    # Strings not translated on purpose (translatable="false") must not be
    # flagged as missing in the catalogue editor.
    for entry in strings.values():
        if set(entry["localizations"]) == {"en"}:
            entry["shouldTranslate"] = False

    catalog = {"sourceLanguage": "en", "strings": dict(sorted(strings.items())), "version": "1.0"}
    out = root / "ios/OpenIPTV/Resources/Localizable.xcstrings"
    out.write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"{len(strings)} keys -> {out}")


if __name__ == "__main__":
    main(Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve())
