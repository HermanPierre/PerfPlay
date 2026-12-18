import QtQuick 2.7
import "../plex/Plex.js" as Plex
import "../components"

// Show: seasons on the left, episodes of the current season on the right (fetched per season, cached).
FocusScope {
    id: page
    property var stack
    property string ratingKey
    property string seasonKey       // season to open on (from an episode's "Saisons et épisodes")
    property bool alive: true
    property var show: ({})
    property var seasons: []
    property var episodes: []       // raw Metadata of the displayed season, for navigation
    property var cache: ({})        // season ratingKey -> [episode Metadata]
    property string message: ""
    property var retry: null
    readonly property bool multi: seasons.length > 1

    anchors.fill: parent
    Component.onCompleted: load()
    Component.onDestruction: alive = false

    // Back from DetailPage/PlayerPage or after an item menu action: watched state may have changed.
    function activated() { refreshAfter(); }

    // Seasons first (their viewedLeafCount feeds the menu), then the current season;
    // in sequence because loadSeason drops answers whose season object was replaced.
    function refreshAfter() {
        var self = page;
        Plex.children(ratingKey, function (err, list) {
            if (!self.alive) return;
            if (!err && list && list.length === seasons.length) seasons = list;
            loadSeason(true);
        });
    }

    function fail(err, again) {
        message = "Impossible de charger (" + err + ").\nOK = réessayer";
        retry = again;
    }

    function load() {
        message = "Chargement…";
        var self = page;   // after destruction, context lookups (alive, page) throw ReferenceError
        Plex.metadata(ratingKey, function (err, m) {
            if (!self.alive) return;
            if (err) return fail(err, load);
            show = m || {};
            Plex.children(ratingKey, function (err, list) {
                if (!self.alive) return;
                if (err) return fail(err, load);
                cache = {};
                seasons = list || [];
                message = seasons.length ? "" : "Aucune saison";
                seasonModel.clear();
                for (var i = 0; i < seasons.length; ++i) {
                    var s = seasons[i];
                    seasonModel.append({ name: s.index == 0 ? "Spéciaux" : s.index ? "Saison " + s.index : (s.title || "") });
                }
                var si = 0;
                for (var j = 0; j < seasons.length; ++j)
                    if (String(seasons[j].ratingKey) === seasonKey) si = j;
                seasonList.currentIndex = si;   // a hidden ListView (single season) never sets it itself
                (multi ? seasonList : episodeList).forceActiveFocus();
            });
        });
    }

    function loadSeason(refresh) {
        var s = seasons[seasonList.currentIndex];
        if (!s) return;
        if (!refresh) {
            var c = cache[s.ratingKey];
            showEpisodes(c || [], true);
            retry = null;
            message = !c ? "Chargement…" : c.length ? "" : "Aucun épisode";
            if (c) return;
        }
        var self = page;
        Plex.children(s.ratingKey, function (err, list) {
            if (!self.alive) return;
            if (!err) cache[s.ratingKey] = list || [];
            if (s !== seasons[seasonList.currentIndex]) return;
            if (err) return fail(err, function () { loadSeason(refresh); });
            retry = null;
            message = cache[s.ratingKey].length ? "" : "Aucun épisode";
            showEpisodes(cache[s.ratingKey], !refresh);
        });
    }

    // set() in place so a refresh keeps the selected row and does not flicker.
    function showEpisodes(list, reset) {
        episodes = list;
        for (var i = 0; i < list.length; ++i) {
            var e = list[i], d = parseInt(e.duration) || 0, off = parseInt(e.viewOffset) || 0;
            var row = {
                num: e.index != null ? e.index + ". " : "",
                name: e.title || "",
                info: (d ? Math.round(d / 60000) + " min" : "") + (e.viewCount > 0 && !off ? "   Vu" : "")
                      + (Plex.downloadBusy(e.ratingKey) ? "   Téléchargement en cours" : Plex.downloadPath(e.ratingKey) ? "   Sur la Freebox" : ""),
                progress: d && off ? Math.min(off / d, 1) : 0
            };
            if (i < episodeModel.count) episodeModel.set(i, row);
            else episodeModel.append(row);
        }
        if (episodeModel.count > list.length)
            episodeModel.remove(list.length, episodeModel.count - list.length);
        if (reset) episodeList.currentIndex = 0;
    }

    Keys.onReturnPressed: {
        if (retry) {
            var f = retry;
            retry = null;
            f();
        } else if (seasonList.activeFocus) {
            if (episodeModel.count) episodeList.forceActiveFocus();
        } else if (episodes[episodeList.currentIndex]) {
            stack.push("pages/DetailPage.qml", { ratingKey: episodes[episodeList.currentIndex].ratingKey, fromShow: true });
        }
    }
    Keys.onPressed: {
        if (event.key !== Qt.Key_Menu && event.key !== Qt.Key_M) return;
        var m = seasonList.activeFocus ? seasons[seasonList.currentIndex]
              : episodeList.activeFocus ? episodes[episodeList.currentIndex] : null;
        if (m) itemMenu.open(m);    // raw Metadata carries every entry field (+ parentRatingKey)
        event.accepted = true;
    }
    Keys.onLeftPressed: if (multi) seasonList.forceActiveFocus()
    Keys.onRightPressed: if (episodeModel.count) episodeList.forceActiveFocus()

    // Series art behind the lists, darkened like DetailPage so the text stays readable.
    Image {
        anchors.fill: parent
        source: Plex.imageUrl(show.art, width, height)
        sourceSize.width: width; sourceSize.height: height
        asynchronous: true; cache: true; smooth: false; fillMode: Image.PreserveAspectCrop
    }
    Rectangle { anchors.fill: parent; color: "#101014"; opacity: 0.8 }

    Text {
        x: 60; y: 36; width: parent.width - 120
        text: (show.title || "") + (show.year ? "  (" + show.year + ")" : "")
        color: "white"; font.pixelSize: 40; font.bold: true; elide: Text.ElideRight
    }

    ListView {
        id: seasonList
        visible: multi
        x: 60; y: 120; width: 300; height: parent.height - y - 40
        spacing: 6
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        highlightMoveDuration: 0
        highlightResizeDuration: 0
        model: ListModel { id: seasonModel }
        onCurrentIndexChanged: loadSeason(false)
        delegate: Rectangle {
            property bool hot: ListView.isCurrentItem && seasonList.activeFocus
            width: seasonList.width; height: 60; radius: 6
            color: hot ? "#E5A00D" : ListView.isCurrentItem ? "#3A3A40" : "transparent"
            Text {
                x: 20; width: parent.width - 40; anchors.verticalCenter: parent.verticalCenter
                text: name; font.pixelSize: 26; elide: Text.ElideRight
                color: parent.hot ? "#101014" : "white"
            }
        }
    }

    ListView {
        id: episodeList
        x: multi ? 400 : 60; y: 120; width: parent.width - x - 60; height: parent.height - y - 40
        spacing: 6
        clip: true
        cacheBuffer: 400
        boundsBehavior: Flickable.StopAtBounds
        highlightMoveDuration: 0
        highlightResizeDuration: 0
        model: ListModel { id: episodeModel }
        delegate: Rectangle {
            id: row
            property bool hot: ListView.isCurrentItem && episodeList.activeFocus
            width: episodeList.width; height: 72; radius: 6
            color: hot ? "#E5A00D" : ListView.isCurrentItem ? "#3A3A40" : "transparent"
            Text {
                x: 20; width: parent.width - 220; anchors.verticalCenter: parent.verticalCenter
                text: num + name; font.pixelSize: 26; elide: Text.ElideRight
                color: row.hot ? "#101014" : "white"
            }
            Text {
                anchors.right: parent.right; anchors.rightMargin: 20; anchors.verticalCenter: parent.verticalCenter
                text: info; font.pixelSize: 22
                color: row.hot ? "#101014" : "#B0B0B8"
            }
            Rectangle {
                visible: progress > 0
                x: 20; y: parent.height - 10; height: 4; width: (parent.width - 40) * progress
                color: row.hot ? "#101014" : "#E5A00D"
            }
        }
    }

    Rectangle {
        visible: message !== ""
        anchors.centerIn: episodeList
        width: msg.width + 60; height: msg.height + 40; radius: 8
        color: "#202026"
        Text {
            id: msg
            anchors.centerIn: parent
            width: Math.min(implicitWidth, episodeList.width - 60)
            text: message; color: "white"; font.pixelSize: 26
            horizontalAlignment: Text.AlignHCenter; wrapMode: Text.Wrap
        }
    }

    ItemMenu {
        id: itemMenu
        anchors.fill: parent
        stack: page.stack
        onChanged: page.refreshAfter()
    }
}
