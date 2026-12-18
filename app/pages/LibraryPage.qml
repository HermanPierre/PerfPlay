import QtQuick 2.7
import "../components"
import "../plex/Plex.js" as Plex

FocusScope {
    id: page

    property var stack
    property string sectionKey
    property string title
    property bool alive: true
    property bool busy: false
    property int total: -1      // totalSize, -1 until the first page
    property string status: ""
    property int gen: 0         // bumped by every sort/filter change: answers of an older one are dropped

    // Library kind ("movie" | "show"), passed by Home and LibrariesPage: shows have no duration sort nor decade.
    property string kind: ""
    property string sortField: "titleSort"
    property string sortDir: "asc"
    property var filter: ({ name: "", value: "", label: "Tous" })
    property string popup: ""   // "" | sort | filter | genre | decade
    property var popupModel: []

    readonly property var sorts: [
        { field: "titleSort", label: "Titre", dir: "asc" },
        { field: "addedAt", label: "Date d'ajout", dir: "desc" },
        { field: "year", label: "Année", dir: "desc" },
        { field: "originallyAvailableAt", label: "Date de sortie", dir: "desc" },
        { field: "rating", label: "Note", dir: "desc" },
        { field: "duration", label: "Durée", dir: "desc", moviesOnly: true }
    ]

    anchors.fill: parent
    Component.onDestruction: alive = false
    Component.onCompleted: more()

    ListModel { id: items }

    function sortLabel() {
        for (var i = 0; i < sorts.length; ++i)
            if (sorts[i].field === sortField)
                return sorts[i].label + (sortDir === "asc" ? " (croissant)" : " (décroissant)");
        return "";
    }

    function query() {
        var f = {};
        if (filter.name === "unwatched" || filter.name === "inProgress")
            f[filter.name] = true;
        else if (filter.name)
            f[filter.name] = filter.value;
        return { type: kind || undefined, sort: sortField + ":" + sortDir, filters: f };
    }

    // One request in flight at most, starting at the loaded count: a page is never requested twice.
    function more() {
        if (busy || (total >= 0 && items.count >= total))
            return;
        var self = page, g = gen;   // after destruction, context lookups (alive, page) throw ReferenceError
        busy = true;
        status = items.count ? "" : "Chargement…";
        Plex.sectionItems(sectionKey, items.count, 50, function (err, res) {
            if (!self.alive || g !== self.gen)
                return;
            if (err) {
                busy = false;
                status = "Impossible de charger la bibliothèque — OK = réessayer";
                return;
            }
            status = "";
            var list = (res && res.items) || [];
            if (list.length)
                items.append(list.map(entry));   // one insert for the whole page, not 50
            total = list.length ? Math.max(parseInt(res.totalSize, 10) || 0, items.count) : items.count;
            if (!items.count)
                status = filter.name ? "Aucun élément ne correspond à ce filtre" : "Bibliothèque vide";
            busy = false;   // only now: appending moves currentIndex, which calls more()
        }, query());
    }

    // Model row = the ItemMenu entry (v1.3) + thumb.
    function entry(m) {
        return { ratingKey: String(m.ratingKey), type: String(m.type), title: String(m.title || ""), thumb: String(m.thumb || ""),
                 viewCount: Number(m.viewCount) || 0, viewOffset: Number(m.viewOffset) || 0, duration: Number(m.duration) || 0,
                 leafCount: Number(m.leafCount) || 0, viewedLeafCount: Number(m.viewedLeafCount) || 0,
                 grandparentRatingKey: String(m.grandparentRatingKey || ""), inContinue: false };
    }

    // Back from Detail or the player: the title just watched gets its tick (scroll and focus kept).
    function activated() {
        if (grid.currentIndex >= 0 && grid.currentIndex < items.count)
            refreshAfter(items.get(grid.currentIndex).ratingKey);
    }

    // After an ItemMenu action: refetch that item and update its row in place (scroll and focus kept).
    function refreshAfter(key) {
        var self = page, g = gen;
        Plex.metadata(key, function (err, m) {
            if (!self.alive || g !== self.gen || err || !m)
                return;
            for (var i = 0; i < items.count; ++i)
                if (items.get(i).ratingKey === key)
                    return items.set(i, entry(m));
        });
    }

    function reload() {
        gen++;
        busy = false;
        total = -1;
        items.clear();
        grid.currentIndex = 0;
        more();
    }

    function open(e) {
        if (e.type === "movie")
            stack.push("pages/DetailPage.qml", { ratingKey: e.ratingKey });
        else if (e.type === "show")
            stack.push("pages/ShowPage.qml", { ratingKey: e.ratingKey });
    }

    function openPopup(which) {
        var list = [], cur = 0, i;
        if (which === "sort") {
            for (i = 0; i < sorts.length; ++i)
                if (!(sorts[i].moviesOnly && kind === "show")) {
                    if (sorts[i].field === sortField)
                        cur = list.length;
                    list.push({ label: sorts[i].label, field: sorts[i].field, dir: sorts[i].dir });
                }
        } else if (which === "filter") {
            list = [{ label: "Tous", name: "" }, { label: "Non vus", name: "unwatched" }, { label: "En cours", name: "inProgress" },
                    { label: "Genre…", name: "genre" }];
            if (kind !== "show")
                list.push({ label: "Décennie…", name: "decade" });
            for (i = 0; i < list.length; ++i)
                if (list[i].name === filter.name)
                    cur = i;
        }
        popupModel = list;
        popup = which;
        popupList.currentIndex = cur;
        popupList.forceActiveFocus();
    }

    // Genre and decade values come from the server.
    function openValues(field) {
        var self = page, g = gen;
        popupModel = [{ label: "Chargement…", value: "" }];
        popup = field;
        popupList.currentIndex = 0;
        popupList.forceActiveFocus();
        Plex.filterValues(sectionKey, field, kind, function (err, vals) {
            if (!self.alive || g !== self.gen || popup !== field)
                return;
            vals = err ? [] : vals || [];
            popupModel = vals.length ? vals.map(function (v) { return { label: v.title, value: v.key }; })
                : [{ label: err ? "Impossible de charger la liste" : "Aucune valeur", value: "" }];
            for (var i = 0; i < vals.length; ++i)
                if (filter.name === field && vals[i].key === filter.value)
                    popupList.currentIndex = i;
        });
    }

    function closePopup() {
        popup = "";
        bar.forceActiveFocus();
    }

    function choose(e) {
        if (!e)
            return;
        if (popup === "sort") {
            if (e.field === sortField)
                sortDir = sortDir === "asc" ? "desc" : "asc";   // same sort again flips the direction
            else {
                sortField = e.field;
                sortDir = e.dir;
            }
        } else if (popup === "filter") {
            if (e.name === "genre" || e.name === "decade")
                return openValues(e.name);
            filter = { name: e.name, value: "", label: e.label };
        } else {
            if (!e.value)
                return;
            filter = { name: popup, value: e.value, label: e.label };
        }
        closePopup();
        reload();
    }

    Keys.onPressed: {
        var k = event.key;
        if ((k === Qt.Key_Menu || k === Qt.Key_M) && grid.activeFocus && grid.currentIndex >= 0) {
            event.accepted = true;
            itemMenu.open(items.get(grid.currentIndex));
        }
    }

    Keys.onReturnPressed: {
        if (!busy && status.indexOf("OK") >= 0)   // also when a later page failed: OK retries, not opens the poster
            more();
        else if (grid.activeFocus && grid.currentIndex >= 0)
            open(items.get(grid.currentIndex));
    }

    // Title + Trier / Filtrer buttons. Up from the grid's first row lands here, Down goes back to the grid.
    FocusScope {
        id: bar
        anchors { left: parent.left; right: parent.right; top: parent.top; leftMargin: 60; rightMargin: 40 }
        height: 90
        z: 2   // the grid is not clipped (perf): scrolled posters pass under this opaque bar, not over it
        property int sel: 0

        Rectangle {
            x: -bar.x
            y: -bar.y
            width: page.width
            height: bar.y + bar.height
            color: "#101014"
        }

        Keys.onLeftPressed: sel = Math.max(0, sel - 1)
        Keys.onRightPressed: sel = Math.min(2, sel + 1)
        Keys.onDownPressed: if (items.count) grid.forceActiveFocus()
        Keys.onReturnPressed: sel === 2 ? stack.push("pages/SearchPage.qml") : page.openPopup(sel === 0 ? "sort" : "filter")

        Text {
            anchors { left: parent.left; right: buttons.left; rightMargin: 20; verticalCenter: parent.verticalCenter }
            text: page.title + (page.total >= 0 ? " — " + page.total + (page.total > 1 ? " éléments" : " élément") : "")
            elide: Text.ElideRight
            color: "white"
            font.pixelSize: 30
            font.bold: true
        }
        Row {
            id: buttons
            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
            spacing: 16
            Repeater {
                model: 3   // Trier, Filtrer, loupe (search)
                Rectangle {
                    property bool hot: bar.activeFocus && bar.sel === index
                    width: index === 2 ? 64 : label.width + 40
                    height: 52
                    radius: 6
                    color: hot ? "#E5A00D" : "#3A3A40"
                    Text {
                        id: label
                        anchors.centerIn: parent
                        text: index === 0 ? "Trier : " + page.sortLabel() : index === 1 ? "Filtrer : " + page.filter.label : ""
                        color: parent.hot ? "black" : "white"
                        font.pixelSize: 22
                    }
                    Image {
                        visible: index === 2
                        anchors.centerIn: parent
                        width: 28; height: 28
                        smooth: true
                        source: parent.hot ? "../images/search-dark.png" : "../images/search.png"
                    }
                }
            }
        }
    }

    GridView {
        id: grid
        anchors { left: parent.left; right: parent.right; top: bar.bottom; bottom: parent.bottom; leftMargin: 60; rightMargin: 20 }
        focus: true
        model: items
        cellWidth: 200
        cellHeight: 300
        highlightRangeMode: GridView.ApplyRange
        preferredHighlightBegin: 0
        preferredHighlightEnd: height - cellHeight
        highlightMoveDuration: 0
        boundsBehavior: Flickable.StopAtBounds
        onCurrentIndexChanged: if (currentIndex >= items.count - 12) page.more()   // within 2 rows of 6

        Keys.onUpPressed: {
            if (currentIndex < Math.max(1, Math.floor(width / cellWidth)))
                bar.forceActiveFocus();
            else
                event.accepted = false;
        }

        delegate: Poster {
            width: 160
            height: 240
            title: model.title
            thumb: model.thumb
            watched: model.type === "show" ? model.leafCount > 0 && model.viewedLeafCount >= model.leafCount : model.viewCount > 0 && !(model.viewOffset > 0)
            downloaded: (model.type === "movie" || model.type === "episode") && !!Plex.downloadPath(model.ratingKey)
            downloading: Plex.downloadBusy(model.ratingKey)
        }
    }

    Rectangle {
        visible: page.status !== ""
        anchors.horizontalCenter: parent.horizontalCenter
        y: items.count ? parent.height - height - 20 : (parent.height - height) / 2
        width: msg.width + 48
        height: 56
        radius: 6
        color: "#202028"

        Text {
            id: msg
            anchors.centerIn: parent
            text: page.status
            color: "#E5A00D"
            font.pixelSize: 24
        }
    }

    // Sort, filter, genre or decade choices. Back closes it (genre/decade go back to the filter list).
    Rectangle {
        visible: page.popup !== ""
        anchors { right: parent.right; top: bar.bottom; rightMargin: 40 }
        width: 420
        height: Math.min(popupList.count, 8) * 56 + 32 + (sortHint.visible ? sortHint.height + 16 : 0)
        color: "#1A1A20"
        border.color: "#3A3A40"
        border.width: 2

        Text {
            id: sortHint
            visible: page.popup === "sort"
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom; margins: 16 }
            wrapMode: Text.Wrap
            font.pixelSize: 22
            color: "#B0B0B8"
            text: "Astuce : rechoisir le tri en cours inverse l'ordre (croissant ou décroissant)."
        }

        ListView {
            id: popupList
            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 16 }
            height: Math.min(count, 8) * 56
            model: page.popupModel
            interactive: false
            keyNavigationEnabled: true
            clip: true
            highlightMoveDuration: 0
            onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)
            delegate: Rectangle {
                id: row
                property bool current: page.popup === "sort" ? modelData.field === page.sortField
                    : page.popup === "filter" ? modelData.name === page.filter.name
                    : page.filter.name === page.popup && modelData.value === page.filter.value
                width: popupList.width
                height: 56
                color: row.ListView.isCurrentItem ? "#E5A00D" : "#1A1A20"
                Text {
                    x: 16
                    width: parent.width - 32
                    anchors.verticalCenter: parent.verticalCenter
                    elide: Text.ElideRight
                    font.pixelSize: 24
                    font.bold: row.current
                    color: row.ListView.isCurrentItem ? "black" : row.current ? "#E5A00D" : "white"
                    text: modelData.label
                }
            }
            Keys.onReturnPressed: page.choose(page.popupModel[currentIndex])
            Keys.onPressed: {
                if (event.key === Qt.Key_Back || event.key === Qt.Key_Escape || event.key === Qt.Key_Backspace) {
                    event.accepted = true;
                    if (page.popup === "genre" || page.popup === "decade")
                        page.openPopup("filter");
                    else
                        page.closePopup();
                }
            }
        }
    }

    ItemMenu {
        id: itemMenu
        anchors.fill: parent
        stack: page.stack
        showInfo: true
        onChanged: page.refreshAfter(ratingKey)
    }
}
