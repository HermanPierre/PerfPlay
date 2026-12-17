# Plex library sort and filter reference (Plex2Luxe)

Checked Dec 2026. Scope: `GET /library/sections/{key}/all` for movie (`type=1`) and show (`type=2`) sections, JSON (`Accept: application/json`).
Headers, tokens and Metadata fields are in `docs/plex-api.md`. Citations in `[tags]` resolve in Sources. **UNVERIFIED** marks a fact no source confirmed.

## 0. Recommendation for a simple client
- Hardcode the sort and filter tables below (§1, §2). Do not call `/filters`: the spec restricts it to the admin token, so it fails on shared servers [PMS-filters]. Do not build the menu from plain `/sorts` either: it leaves out `year`, `userRating` and, for shows, `addedAt`, which all work [rex-data][plezy].
- Fetch values only for genre (both types) and decade (movies only): `/library/sections/{key}/genre?type=1|2` and `/library/sections/{key}/decade?type=1` (§3). Send the entry's `key` back as the filter value.
- Always send `type`, an explicit direction, and **both** paging params.

## 1. Sorting: `sort=<field>[:asc|:desc][:nullsLast]`
- Grammar: a field with no direction sorts ascending. `,` chains several keys, e.g. `sort=year:desc,titleSort`. `nullsLast` is a sort feature [PMS-mq][plexapi `search()`, `_validateSortField`]. python-plexapi accepts the directions `asc|desc|nullsLast` [plexapi].
- Default (no `sort`): `titleSort` ascending. That is the Sort entry carrying `"default":"asc"` [PMS-sorts]. titleSort is also the implicit tie-breaker [rex]. An unknown sort key returns **HTTP 500** [rex].

| UI label | Movies `type=1` | Shows `type=2` | Notes |
|---|---|---|---|
| Title A-Z | `titleSort:asc` | `titleSort:asc` | default |
| Date added, newest | `addedAt:desc` | `addedAt:desc` (show added) · `episode.addedAt:desc` ("Last Episode Date Added") | the plain show `/sorts` lists only `episode.addedAt`. `addedAt` appears with `includeAdvanced=1` [rex-data]; Plezy adds it on the client because it works [plezy] |
| Year, newest | `year:desc` | `year:desc` | listed only with `includeAdvanced=1` [rex-data]; used by [kometa] and in python-plexapi tests [plexapi-test] |
| Release date, newest | `originallyAvailableAt:desc` | `originallyAvailableAt:desc` (first air date) | latest episode air date: `episode.originallyAvailableAt:desc`. The server does not list it [kometa][plezy] |
| Critic rating | `rating:desc` | `rating:desc` | title "Critic Rating" [PMS-sorts] |
| Audience rating | `audienceRating:desc` | `audienceRating:desc` | [PMS-sorts] |
| User rating | `userRating:desc` | `userRating:desc` | title "Rating", advanced [rex-data][plezy] |
| Duration, longest | `duration:desc` | none | no duration sort for shows [rex-data][kometa][p4k-win] |
| Last viewed | `lastViewedAt:desc` | `lastViewedAt:desc` | title "Date Viewed" [PMS-sorts] |
| Most unwatched episodes | n/a | `unviewedLeafCount:desc` | [rex-data][p4k-win] |
| Random | `random` | `random` | [PMS-sorts] |
- Where unrated or never-viewed items land (NULLs) with `:desc` is **UNVERIFIED**. Append `:nullsLast` if it matters.

## 2. Filters (query params, `&` = AND)
| Filter | Movies `type=1` | Shows `type=2` | Notes |
|---|---|---|---|
| Unwatched | `unwatched=1` | `unwatchedLeaves=1` | plex-for-kodi (plexinc) sends exactly this split [p4k-lib]. The show filter list advertises `unwatchedLeaves`, and the show Meta field `show.unwatchedLeaves` is titled "Unwatched Episodes" [rex-data][kometa] |
| In progress | `inProgress=1` | `episode.inProgress=1` | the show type has no `inProgress` field, the episode type does [rex-data]. The scoped form comes from [PMS-mq] and python-plexapi's doc example `filters={"episode.inProgress": True}` [plexapi]. Plex Web's exact param for shows is **UNVERIFIED** |
| Genre | `genre=<id>` | `genre=<id>` | id = the `key` from §3. The spec types tag fields as "integers representing tag IDs" [PMS-mq], and its example is `/library/sections/2/all?genre=5` [PMS-cat]. The server also accepts the name [rex], and python-plexapi maps a name to the id first [plexapi `_validateFieldValueTag`]. Send the id |
| Decade | `decade=2010` | not offered | the show filter list has no decade [rex-data][p4k-win]. For shows use `year>>=2009&year<<=2020` |
| Year | `year=2015` | `year=2015` | [PMS-filters][rex-data] |
- `type=2&unwatched=1`: python-plexapi rewrites it to `episode.unwatched=1` [plexapi][plexapi-test]. Raw server behaviour is **UNVERIFIED**, so do not send it.
- **AND / OR**: `&` between fields is AND. The same key repeated is AND (`genre=6&genre=23` = both genres). A comma is OR (`genre=6,23`) [PMS-mq][plezy-q][rex]. For explicit groups use `push=1` … `or=1` … `pop=1` [PMS-mq].
- **Negation**: add `!` before `=`, e.g. `genre!=6`. Under `!=` the comma means *neither*: `genre!=6,23` [rex]. Boolean false is `unwatched=0`. Only the literal `1` is true [PMS-mq][rex]. `decade` ignores its operator: `decade!=2010` returns the 2010s, measured on 1.42.2 [rex].
- **Ranges**: integer `>>=` is strictly greater and `<<=` strictly less [PMS-mq]. The operator is part of the key: `year>>=2009` is the param `year>>` with value `2009`. Plex Web sends `year%3E%3E=2009` [rex][plezy-q].
- **Paging with filters**: send both `X-Plex-Container-Start` and `X-Plex-Container-Size`, as query params or headers. Either one alone returns the whole list unpaged, with no `totalSize` [rex-paging][plezy]. `totalSize` counts the **filtered** set. `Start=0&Size=0` returns only that count, which is how plex-for-kodi sizes a filtered grid [PMS-page][p4k-win]. Avoid `limit=` on a paged grid: it then reports `min(limit,total)` as the total [PMS-page].
```
GET /library/sections/1/all?type=1&sort=addedAt:desc&unwatched=1&genre=6&X-Plex-Container-Start=0&X-Plex-Container-Size=50
{"MediaContainer":{"size":50,"totalSize":212,"offset":0,"librarySectionID":1,
 "Metadata":[{"ratingKey":"1049","type":"movie","title":"Zoolander","year":2001,"addedAt":1408525217,...}]}}
GET /library/sections/2/all?type=2&sort=episode.addedAt:desc&unwatchedLeaves=1&X-Plex-Container-Start=0&X-Plex-Container-Size=50
```

## 3. Listing the values, and discovery endpoints
| Call | Response `MediaContainer.Directory[]` |
|---|---|
| `GET /library/sections/{key}/genre?type=1` (shows: `?type=2`) | `{fastKey, key, title, type:"genre"}`. `key` is the tag id. Only genre entries carry `type` [rex][plexapi `FilterChoice`] |
| `GET /library/sections/{key}/decade?type=1` | `{fastKey, key, title}`. `key` is the value (`"2010"`) [rex]. Title format (`"2010s"`?) is **UNVERIFIED** |
| `GET /library/sections/{key}/year?type=1\|2` | `{fastKey, key, title}`, key `"2015"` [rex] |
```json
{"MediaContainer":{"size":2,"content":"secondary","viewGroup":"secondary",
 "Directory":[{"fastKey":"/library/sections/1/all?genre=6","key":"6","title":"Action","type":"genre"},
              {"fastKey":"/library/sections/1/all?genre=27","key":"27","title":"Comedy","type":"genre"}]}}
```
- `?type=` matters on show sections: the show filter list points at `/library/sections/2/genre?type=2` [rex-data], and Plezy always appends `?type=` [plezy]. `fastKey` is a ready list URL. The spec keeps it apart from `key` because `key` may be relative or absolute [PMS-mp].
- `GET /library/sections/{key}/filters` returns `Directory[]` of `{filter, filterType ("string"|"integer"|"boolean"), key (values URL), title, type:"filter"}`. The spec marks it **admin-only** (`security: user_token: [admin]`) [PMS-filters]. The show list adds `network` and `unwatchedLeaves`, drops `decade` and `resolution`, and its keys carry `?type=2` [rex-data].
- `GET /library/sections/{key}/sorts` returns `Directory[]` of `{key, title, defaultDirection, descKey, default?, firstCharacterKey?}` [PMS-sorts]. Plain list, movies: `titleSort, originallyAvailableAt, rating, audienceRating, duration, addedAt, lastViewedAt, mediaHeight, random`. Shows: `titleSort, originallyAvailableAt, rating, audienceRating, unviewedLeafCount, episode.addedAt, lastViewedAt, random`. `?includeAdvanced=1` adds `year, userRating, contentRating` for both, `viewOffset, viewCount, mediaBitrate` for movies, and `addedAt` for shows [PMS-sorts][rex-data].
- The spec says "Don't call `/library/sections/X/filters|sorts`". Use `/library/sections/X?includeDetails=1` instead: one `Directory` per type, carrying `Filter[]` and `Sort[]` [PMS-mp][PMS-section].
- Most complete option (Plex Web, python-plexapi, Plezy): `GET /library/sections/{key}/all?type=N&includeMeta=1&includeAdvanced=1&X-Plex-Container-Start=0&X-Plex-Container-Size=0`. It returns `MediaContainer.Meta.Type[]` of `{key, type, title, active, Filter[], Sort[] (+active, activeDirection), Field[] {key, title, type, subType}}`, plus `Meta.FieldType[]` of `{type, Operator[{key, title}]}` [plexapi `_loadFilters`][plezy][rex-data]. Show-section fields come prefixed (`show.genre`, `episode.inProgress`). The bare name also works for the result type [PMS-mq][plezy].
- **Simplest and most reliable**: the static §1/§2 tables plus `/genre` and `/decade`. Use `includeMeta` only if the menus must follow the server.

## 4. Show sections
- `type=2` returns shows. An unprefixed field means the result type [PMS-mq]. Show-level fields: `show.addedAt` ("Date Show Added"), `show.lastViewedAt` ("Show Last Watched"), `show.unwatchedLeaves`, `show.year`, `show.genre`. Episode-level fields: `episode.addedAt`, `episode.lastViewedAt`, `episode.unwatched`, `episode.inProgress` [rex-data].
- `sort=addedAt:desc` orders by the date the **show** was added. `sort=episode.addedAt:desc` orders by the newest episode added, which is the plain show sort ("Last Episode Date Added") [rex-data][kometa].
- An "unwatched" show has **at least one unwatched episode** (`unwatchedLeaves`). The rows carry `leafCount`/`viewedLeafCount` for a badge (plex-api.md §4). Shows have no duration sort and no decade filter.

## 5. Gotchas
- **Param names are case-sensitive, and an unknown field is ignored with a 200.** A typo like `Genre=6` silently returns the whole library [rex]. An unknown sort or an unparsable number (`year=`) returns 500 [rex].
- **Encoding**: Plex percent-decodes param names, so encoding the operator characters is fine, but the `=` separator must stay literal [plezy-q][rex]. Encode each value with `encodeURIComponent` and join OR values with a literal `,`. Whether `%2C` also works as OR is **UNVERIFIED**. Some value keys arrive already percent-encoded (contentRating `16%2B`): decode once before encoding, or the filter matches nothing [plezy-f]. Genre ids, years and decades are plain digits. `sort=addedAt:desc` works with a raw `:`, and Kometa sends `%3A` [plexapi][kometa].
- **Shared servers**: `/filters` is admin-only. `/all`, `/sorts` and the section detail are open to shared users [PMS-filters][PMS]. Shared-user access to `/genre`, `/decade` and `/year` is **UNVERIFIED** (not in the spec), so hide the filter on a 401.
- **Versions**: filter lists differ per PMS build: 1.43.4 adds codec axes that 1.42.2 lacks [rex-data]. The minimum version for `includeMeta`, `includeAdvanced` and `editionTitle` is **UNVERIFIED**. Some advertised value lists return 404 (`inProgress`, `unwatchedLeaves`, `hdr`, …). Booleans have no values, so never fetch them [rex].
- **JSON**: an empty list is omitted, not sent as `[]` (no `Directory` when the section has no genres) [rex]. Numbers may arrive as strings (plex-api.md §4), so parse defensively.

## Sources
- [PMS] https://developer.plex.tv/pms/ (OpenAPI 1.2.5) · [PMS-mq] …/pms/#section/API-Info/Media-Queries · [PMS-page] …/pms/#section/API-Info/Pagination · [PMS-mp] …/pms/#section/API-Info/Media-Providers ("Client Guide": filters/sorts, fastKey)
- [PMS-filters] https://developer.plex.tv/pms/#tag/Library/operation/librarySectionGetFilters · [PMS-sorts] …/#tag/Library/operation/librarySectionGetSorts · [PMS-section] …/#tag/Library/operation/librarySectionGetSection · [PMS-cat] …/#tag/Content/operation/librarySectionGetCategories
- [plexapi] https://github.com/pkkid/python-plexapi/blob/master/plexapi/library.py (`search()` docstring, `_validateFilterField`, `_validateSortField`, `_loadFilters`, `listFilters/listSorts/listFields`, `FilterChoice`) · [plexapi-test] …/tests/test_library.py
- [p4k-lib] https://github.com/plexinc/plex-for-kodi/blob/master/lib/_included_packages/plexnet/plexlibrary.py (`LibrarySection.all`) · [p4k-win] https://github.com/plexinc/plex-for-kodi/blob/master/lib/windows/library.py (per-type menus, size-0 count)
- [plezy] https://github.com/edde746/plezy/blob/main/lib/services/plex_client.dart (`fetchSortOptions`, `fetchLibraryFiltersWithValues`) · [plezy-q] …/lib/media/library_query.dart · [plezy-f] …/lib/media/media_filter.dart
- [kometa] https://github.com/Kometa-Team/Kometa/blob/master/modules/plex.py (`movie_sorts`, `show_sorts`, filter map)
- [rex] https://github.com/debridmediamanager/rex/blob/main/docs/findings.md. Third-party PMS emulator whose notes are measured against real PMS 1.42.2/1.43.4. [rex-data] …/data/section_sorts.json, section_filters.json, section_meta.json, section_meta_show.json (captured responses) · [rex-paging] …/tests/fixtures/paging_grammar.json
