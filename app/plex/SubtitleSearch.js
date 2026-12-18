.pragma library
.import "Plex.js" as Plex
// Online subtitle search, as Plex Web's "Rechercher des sous-titres" calls it (see SubtitleSearch.qml).

// ISO 639-1: the search answers 500 to the 3-letter codes the streams carry. Français first: a French household.
var LANGS = [{ code: "fr", label: "Français" }, { code: "en", label: "English" }, { code: "es", label: "Español" },
             { code: "de", label: "Deutsch" }, { code: "it", label: "Italiano" }, { code: "pt", label: "Português" },
             { code: "nl", label: "Nederlands" }];
var lastLang = 0;   // index in LANGS of the last search: the next panel starts there
var SEARCH_MS = 20000;   // the server asks the providers (OpenSubtitles…) before it answers

// cb(err, [Stream]) best score first. score comes as a string from some servers.
function search(ratingKey, lang, cb) {
    Plex.pms("GET", "/library/metadata/" + ratingKey + "/subtitles", { language: lang, hearingImpaired: 0, forced: 0 },
        Plex.mc(cb, function (c) {
            return (c.Stream || []).slice().sort(function (a, b) { return (Number(b.score) || 0) - (Number(a.score) || 0); });
        }), SEARCH_MS);
}

// cb(err, true) as soon as the server accepted: it installs the file a moment later, so poll with added().
// Same params as Plex Web (PMS logs); language is the result's 3-letter languageCode.
function download(ratingKey, s, cb) {
    Plex.action("PUT", "/library/metadata/" + ratingKey + "/subtitles", { key: s.key, codec: s.codec,
        language: s.languageCode, hearingImpaired: s.hearingImpaired ? 1 : 0, forced: s.forced ? 1 : 0,
        providerTitle: s.providerTitle }, cb);
}

function subtitleIds(item) {
    return Plex.partStreams(item).filter(function (s) { return s.streamType == 3; }).map(function (s) { return String(s.id); });
}

// The subtitle stream of item whose id is not in before (subtitleIds() taken before the download), or null.
function added(item, before) {
    return Plex.partStreams(item).filter(function (s) {
        return s.streamType == 3 && before.indexOf(String(s.id)) < 0;
    })[0] || null;
}
