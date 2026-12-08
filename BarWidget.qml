// VK Music in the bar: artwork, title, transport, and a popup with the queue.
//
// The widget owns no VK knowledge at all. Every action and every piece of state
// goes through `bin/omarchy-vk-music`, which forwards one JSON command to the
// user service over a Unix socket and prints one JSON answer. That keeps the QML
// free of tokens, HLS, pacing and cache logic, and lets the same commands be
// driven from a terminal while debugging.
import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Ui
// Aliased, so that the kit's Button and TextField keep the names in this file: the popup
// is here for Popup and nothing else.
import QtQuick.Controls as Controls
import "LucideIcons.js" as Lucide
import "i18n.js" as I18n
import "GalleryFit.js" as GalleryFit
import "GalleryWalk.js" as GalleryWalk
import "ListShape.js" as ListShape
import "Sort.js" as Sort
import "Follows.js" as Follows
import "BarShares.js" as BarShares
import "StatusShape.js" as StatusShape

Panel {
  id: root

  moduleName: "vyorkin.vk-music"
  ipcTarget: "vyorkin.vk-music"

  // ------------------------------------------------------------- state ---
  // The interface language: a backend preference, English by default, read through a
  // function so a switch in the settings takes effect without a reload.
  readonly property string language: String(root.setting("language", root.barPref("language") || "en"))

  function t(text) {
    return I18n.translate(root.language, text)
  }


  property var status: ({})

  // A signed-in status is the moment the plugin can warm the catalog's sections, so the
  // first Browse open does not wait on them. The warm-up itself is under `warmSources`.
  onStatusChanged: {
    if (root.status && root.status.authenticated === true) root.warmSources()
  }

  // What the session fetched lives in one module; these names are its interface, and the
  // widget reads them in a hundred places. Everything that maintains them — the reset, the
  // like, the stale-answer rule, the loading flags — is the store's, not this file's.
  SessionLists { id: session }
  property alias queue: session.queue
  property alias sources: session.sources
  property alias results: session.results
  // Whether VK may have another page of search results after the ones on screen.
  property alias resultsMore: session.resultsMore
  property alias suggestions: session.suggestions
  // The third kind of search answer, and the artist page it opens.
  property alias artists: session.artists
  property alias artistsMore: session.artistsMore
  property var artist: null
  // The page starts with the popular thirty the catalog returns. «Все треки» asks for
  // the artist's whole list, and `artistTracksMore` says whether «Ещё» has a page behind it.
  property bool artistAllTracks: false
  property bool artistTracksMore: false
  property int artistTracksTotal: 0
  // An artist's page is two bands and one tab: `albums` is the records, `tracks` is the
  // popular thirty with «Все треки» under it. The tab is part of the plan, not a paint
  // switch — only the band on screen is the list the cursor walks. The page opens on the
  // tracks, because a visit to an artist is a visit for listening.
  property string artistTab: "tracks"
  // «Моя музыка» holds two bands — the user's playlists and the liked tracks — and one is
  // on screen at a time. The tracks are the page's reason for existing, so that is where
  // it opens; the choice is kept for the session, like the artist page's own tab, and
  // switching it needs no request: the section arrives with both arrays.
  property string myMusicTab: "tracks"
  // Where an artist page was opened from: a search keeps its query and results, and a
  // section is asked for again, because its rows are cheap and its cursor is not worth
  // carrying across a page.
  property string artistBackView: ""
  property string artistBackSlug: ""
  // typing | searching | results — what the list under the field is showing.
  property string searchState: "typing"
  // Guards against a slow reply for an older query overwriting newer results.
  property string _searchedQuery: ""
  property string view: "queue" // queue | browse | search
  // Browsing a catalog section: which one, what came back, and where the next
  // page starts.
  property string browseSlug: ""
  property string browseTitle: ""
  // Everything that decides which page the list is showing, as one string: the view,
  // the section, the person, the artist, the open playlist, the search and the filter.
  // The list resets its scroll when this changes (see TrackList), because the Flickable
  // keeps the old offset when the content under it is replaced — and Qt clamps that
  // offset to the bottom as soon as the new page is shorter. That is how a person's page
  // of 73 playlists opened on its last rows and read as a list of eight.
  readonly property string pageKey: [
    root.view,
    root.browseSlug,
    root.filter,
    root.view === "search"
      ? String(root._searchedQuery || "") + "|" + root.searchMode + "|" + root.artistSearchScope
      : "",
    // Only whether one is open: every page that opens another goes through the empty
    // value first (a person is cleared before the next one loads, a playlist is null
    // while the list under it is on screen), and reading a field of a `var` in a
    // binding is the staleness this file has been bitten by before.
    root.openPlaylist ? "playlist" : "",
    root.person ? "person" : "",
    // Which of a person's two bands is on screen. A tab is a page as far as the list is
    // concerned: the offset the playlists band had belongs to rows the tracks band no
    // longer draws, and keeping it would open the other band at its end.
    root.browseSlug === "person" ? root.personTab : "",
    root.artist ? "artist" : "",
    // Which of the artist page's two bands is on screen. A tab is a page as far as the
    // list is concerned: the scroll offset the other band had belongs to rows that are
    // no longer there.
    root.artist ? root.artistTab : "",
    // The same for «Моя музыка»'s playlists and tracks: the playlists band is short and
    // the tracks band long, and a kept offset means one of them opens at its end.
    root.browseSlug === "all" ? root.myMusicTab : ""
  ].join("|")
  property alias tracks: session.tracks
  property alias playlists: session.playlists
  property string browseNext: ""
  property alias stations: session.stations
  // A list that is being fetched is not an empty list: without these the popup
  // showed root.t("Пусто") and root.t("Очередь пуста") while the answer was still on its way.
  property double sourcesLoadedAt: 0
  property double sourcesAskedAt: 0
  // Whether this plugin lifetime has already warmed the sections. The flag records the
  // attempt, not the answer: a failed warm-up stays silent and the open path still asks.
  property bool _sectionsWarmed: false
  // How many times this session has asked again for a section that came back empty: a
  // section can be empty on purpose, and a panel that keeps asking is a panel that keeps
  // flickering.
  property int emptySectionTries: 0
  // Where the keyboard is in the list that is on screen: up and down move this,
  // Enter plays what it points at. It is an index into the visible list, so the
  // same number means the same row in every view, and -1 means nothing is picked
  // until a key is pressed.
  property int cursor: -1
  property bool _returnPressed: false
  property string query: ""
  property string busy: ""
  property string errorText: ""
  // The accounts the daemon holds, the form that adds another one, and the
  // removal that is waiting for a second click. None of this is a preference:
  // it is loaded from the daemon with the `accounts` command.
  property var accounts: []
  property bool accountFormOpen: false
  property bool accountBusy: false
  // Which way the card is signing in: "" (the two offers), "browser" (the login
  // window is open and waits for «Проверить») or "password" (the fields).
  property string accountMethod: ""
  property string accountLogin: ""
  property string accountPassword: ""
  property string accountStep: ""
  property string accountCode: ""
  property string accountValidationType: ""
  property string accountPhoneMask: ""
  property string accountRedirectUri: ""
  property string accountSuccessToken: ""
  // What the account form says about the last attempt: a success stays in the
  // settings block after the form closes, a failure stays next to the fields.
  property string accountNotice: ""
  property string accountError: ""
  // How many of the form's fields hold the keyboard. While one does, the key
  // catcher must not read «j» as a step down the list.
  property int accountFieldFocus: 0
  property string pendingAccountRemove: ""

  // The line under the artist in the player: the record, or the position when the
  // track has no record. A live stream says it is one instead.
  function captionLine() {
    if (root.onAir()) return root.t("Радио · в эфире")
    if (!root.hasTrack) return ""
    var album = String(root.trackValue("album", ""))
    if (album !== "") return album
    if (!(root.duration > 0)) return ""
    return I18n.clock(root.displayPosition) + " / " + I18n.clock(root.duration)
  }

  // Shuffle, repeat and the volume slider live behind the player's menu button, so
  // whether they are showing is a state of the panel. It is a preference like the bar
  // options: the dots write it and the card reads it back, so a reopened card is the
  // card that was closed rather than one that folds the row away behind the reader.
  readonly property bool playerControlsOpen: root.prefs.playerControlsOpen === true

  onViewChanged: {
    root.cursor = -1
    // The search tab with nothing typed is a place to type: arriving there puts the caret in
    // the field, which is what «начни печатать» promises.
    if (root.view === "search") Qt.callLater(root.focusSearchField)
    if (root.view === "settings") {
      root.loadAccounts()
      // The chips of the browse bar are what the sections page of the settings edits, so
      // that page has to have the catalogue even when the popup was opened somewhere else.
      root.loadSources()
    }
    // A section page that was left empty by an account change while the panel was on
    // another tab is asked for on arrival: the page on screen is the one the watchdog
    // covers, and this is the moment it comes on screen.
    if (root.view === "browse") root.reloadEmptySection()
    // The queue is drawn whole, so the row that is playing is not necessarily the first
    // one: arriving at the tab is one of the two moments the list may scroll to it.
    if (root.view === "queue") Qt.callLater(root.revealPlayingRow)
  }
  onBrowseSlugChanged: root.cursor = -1
  // A new query means a new list, so the selection goes. A search *answer* for
  // the same query does not: resetting there threw the selection away a moment
  // before Enter could use it.
  onQueryChanged: root.cursor = -1

  readonly property int _queryLength: root.query.trim().length
  readonly property bool resultsShowing: root.searchState === "results" && root._queryLength >= 2
  // Which scopes answer in tracks: the track mode and the artists box's songs scope. Both
  // draw the track vocabulary and page through the same «Ещё».
  function tracksSearch() {
    return root.searchMode === "tracks"
      || (root.searchMode === "artists" && root.artistSearchScope !== "artists")
  }
  readonly property string searchHeader: {
    if (root._queryLength < 2) return ""
    // A playlist search answers in playlists, so its heading counts those.
    if (root.searchMode === "playlists") {
      if (session.loading("foundPlaylists")) return root.t("Ищу…")
      var found = root.foundPlaylists.length
      if (found === 0) return root.t("Плейлисты не найдены")
      return root.t("Найдено ") + found + " " + I18n.plural(root.language, found, root.t("плейлист"), root.t("плейлиста"), root.t("плейлистов"))
    }
    // The artist cards are the heading's business only in their own scope: the tracks scope
    // answers in songs, and the track heading below counts them.
    if (root.searchMode === "artists" && root.artistSearchScope === "artists") {
      if (root.searchState === "searching") return root.t("Ищу…")
      if (root.searchState !== "results") return ""
      var people = root.artists.length
      if (people === 0) return root.t("Исполнители не найдены")
      return root.t("Найдено ") + people + " " + I18n.plural(root.language, people, root.t("исполнитель"), root.t("исполнителя"), root.t("исполнителей"))
    }
    if (root.searchState === "searching") return root.t("Ищу…")
    if (!root.resultsShowing) return root.t("Подсказки")
    if (root.results.length === 0) {
      return root.listPlan().lists.suggestions.length > 0 ? root.t("Ничего не найдено. Похожее:") : root.t("Ничего не найдено")
    }
    var span = I18n.tracksSpan(root.language, root.results)
    return root.t("Найдено ") + root.results.length + (span === "" ? "" : " · " + span)
  }
  // The popup answers to five keys and nothing on screen says so. Esc is the one
  // that means two things, so the hint follows the query.
  // The sheet the «?» opens is drawn from `i18n.js`'s key table: the keys as one column and
  // the words beside them, translated. There is no sentence to parse back any more — and no
  // line of small print to keep in step with the sheet, because the line was removed from
  // the panel and this property was left behind as the source the sheet parsed.
  // Whether the key sheet is up. The line of tiny print that used to sit under the list is
  // gone: two captions of four-point type that nobody read, and the keys it could not fit
  // were the ones a beginner needs most. A question mark in the corner opens the sheet.
  property bool hintsOpen: false

  // The sheet's rows are the key table's rows: the keys as one column, the words beside
  // them. Nothing is parsed, so nothing can be parsed wrong.
  // One table: while a field has the caret the catcher is blocked outright, so the sheet
  // cannot be opened from inside one, and a variant for that state was a table nothing
  // could ever show.
  readonly property var keyHelpRows: I18n.hintRows(root.language)

  // The heading is worth its line only when there is something under it: while
  // the query is still short nothing is shown at all.
  readonly property bool searchHeaderVisible: root.searchHeader !== ""
    && (root.searchState !== "typing" || root.listPlan().lists.suggestions.length > 0)

  // What is playing, by key. The queue's own rows start after the current track,
  // but a section page or a search result can contain it, and then the row says
  // so with a glyph — the accent fill belongs to the keyboard selection.
  function isPlayingTrack(key) {
    return root.hasTrack && String(key) !== "" && root.trackValue("key", "") === String(key)
  }

  readonly property string pluginDir: decodeURIComponent(
    String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "").replace(/\/$/, ""))
  readonly property string cli: root.pluginDir + "/bin/omarchy-vk-music"

  readonly property var track: (status && status.track !== undefined) ? status.track : null
  readonly property bool hasTrack: track !== null && track !== undefined
  readonly property bool signedIn: status.authenticated === true
  readonly property bool playing: status.playing === true && status.paused !== true
  readonly property bool loading: status.loading === true
  readonly property int position: status.position === undefined ? 0 : Number(status.position)
  readonly property int duration: status.duration === undefined ? 0 : Number(status.duration)
  readonly property int volume: status.volume === undefined ? 70 : Number(status.volume)
  // What the player wants to say about a track, and why all traffic stopped: both arrive
  // as `{code, params}`, and the sentence is this side's business.
  readonly property string notice: I18n.message(root.language, status.notice || null)
  readonly property var haltedEntry: status.halted || null
  readonly property string halted: root.haltedEntry === null ? ""
    : String((root.haltedEntry.params || {}).reason || "halted")
  readonly property string haltText: I18n.message(root.language, root.haltedEntry)
  readonly property var prefs: status.preferences || ({})

  // What the daemon says about its own preferences — kind, default, range, options — read
  // once when the panel opens. The controls below draw themselves from it, so a range or a
  // set of options exists once, in `backend.py`, and a new setting needs no range here.
  property var preferenceSchema: ({})
  readonly property bool schemaReady: {
    for (var key in root.preferenceSchema) return true
    return false
  }

  // A setting's description, with the numbers a slider can always take: before the answer
  // arrives the page is invisible, but its bindings still evaluate, and an undefined
  // minimum is a warning on every start for a control nobody can see.
  function spec(key) {
    var found = root.preferenceSchema[String(key)] || ({})
    return {
      kind: found.kind === undefined ? "" : found.kind,
      default: found["default"],
      min: found.min === undefined ? 0 : found.min,
      max: found.max === undefined ? 100 : found.max,
      step: found.step === undefined ? 1 : found.step,
      options: found.options === undefined ? [] : found.options
    }
  }

  // A choice's options are the schema's values and the panel's words. `choice:<setting>:<value>`
  // is a row in the translation table; a word nobody wrote falls back to the value itself, which
  // is readable in an incomplete translation and impossible to miss in a complete one.
  function choiceOptions(key) {
    var values = root.spec(key).options || []
    var out = []
    for (var i = 0; i < values.length; i++) {
      var value = String(values[i])
      var label = value
      if (key === "language") {
        // The name of a language is written in its own table, not in eight translations.
        label = I18n.languageName(value)
      } else {
        var text = root.t("choice:" + key + ":" + value)
        if (text !== "choice:" + key + ":" + value) label = text
      }
      out.push({ value: value, label: label })
    }
    return out
  }

  function loadPreferences() {
    api.request("preferences", {}, function(answer) {
      if (answer && answer.ok && answer.data) {
        root.preferenceSchema = answer.data.schema || ({})
      }
    })
  }
  // The card's own inset, in one place. The card is given no padding of its own and
  // everything is placed inside this: a bar or a row that is meant to reach the card's
  // edge needs an ancestor that reaches it too, and an item that hangs outside its parent
  // — which is what the padding of the panel and a negative margin amount to — is an item
  // the pointer can miss on the part that hangs out.
  readonly property real cardInset: Style.spacing.popupPadding
  // What is left of the card's rounding inside its own border. The two cells at the ends
  // of the bar follow it: a square fill there paints over the card's corner, and in the
  // settings view — where the first cell is the filled one — that shows.
  readonly property real cardCorner: Math.max(0, Style.cornerRadius - Style.space(2))
  // The height of a bar of cells: one line of text plus the control padding on each side.
  // Stated once and read by both bars — the one at the top of the card and the one over
  // the list — because a cell that measured its own glyph leaves the fill of the one in
  // use a pixel off its neighbours, and in a band of flush cells that shows. `barProbe`
  // is the invisible Text at the bottom of this file that measures it.
  readonly property real barCellHeight: Math.ceil(barProbe.implicitHeight)
    + 2 * Style.spacing.controlPaddingY
  // The bar at the top of the card is two fifths taller than the others, because it is the
  // first thing the eye lands on and the one a hand reaches for without looking — a tab
  // bar is read as a band with a line under it rather than as a strip of buttons, and the
  // room around the label is what makes that read. The bar of status under the list is
  // drawn to the same height: the two close the card, and two bars that frame a card
  // should be the same bar.
  readonly property real topBarHeight: Math.round(barCellHeight * 1.4)

  // Which popup shape is in use: the compact one or the extended two-column one.
  // Both are built from the same blocks, and only the visible one takes keys.
  //
  // Read through a function rather than a cached property, for the same reason
  // `onAir` is: a `readonly property bool` whose binding digs into a field of a
  // `var` kept its first value, and the card stayed 400 wide after the setting
  // was switched until the shell was restarted.
  function isExtended() {
    return String(root.setting("popupView", root.barPref("popupView") || "")) === "extended"
  }

  function activeList() {
    return root.isExtended() ? extendedList : compactList
  }

  function activeField() {
    return root.activeList().searchField
  }

  function activeBody() {
    return root.isExtended() ? extendedBody : compactBody
  }

  // A live station stands in for the track: it has no timeline and no queue.
  // The same shape as `track`/`hasTrack` above, deliberately: a cached property
  // whose binding reads a field inside a `var` (`radio.name !== undefined`) went
  // stale — the raw expression was true while the property stayed false — so the
  // station is a nullable object and its fields are read through a helper.
  readonly property var radio: (status && status.radio !== undefined && status.radio.name)
    ? status.radio : null
  // Read through a function, not a cached property: a `readonly property bool
  // onRadio: root.radio !== null` bound to the object above stayed false while
  // the object itself was there — the same staleness `trackValue` was written to
  // avoid. A call is evaluated whenever the binding around it is.
  function onAir() {
    return root.radio !== null
  }

  // Anything at all still on its way: the bottom line has one reason to be there.
  function anyLoading() {
    return session.anyLoading()
  }

  // A reply that arrives after the pane has moved on must not paint stale rows — but it
  // must still clear the flag it set. `session.begin()` hands out a token and `accept()`
  // says whether the answer is still wanted and clears the flag either way: the rule lives
  // there, and this keeps its old name for the places that step back from a page.
  function clearBrowseLoading() {
    session.clearLoading()
  }

  function radioValue(name, fallback) {
    if (root.radio === null || root.radio === undefined) return fallback
    var value = root.radio[name]
    return (value === undefined || value === null) ? fallback : value
  }
  readonly property bool liked: root.trackValue("is_liked", false) === true

  // Buffering, as the ring needs it. `bufferProgress` is 0..1, or -1 when the
  // length is unknown (a stream that is not being cached) — then the ring spins.
  readonly property var buffer: status.buffer || ({})
  readonly property bool buffering: root.buffer.active === true
  readonly property bool bufferIndeterminate: root.buffer.percent === null
    || root.buffer.percent === undefined
  readonly property real bufferProgress: root.bufferIndeterminate
    ? -1
    : Math.max(0, Math.min(1, Number(root.buffer.percent || 0) / 100))

  // One line of state for the popup header. Signing in, an empty queue and a
  // finished load are states, not errors: only a halt and a failed command are
  // painted with the urgent colour.
  readonly property string statusText: {
    if (api.errorText !== "") return api.errorText
    if (root.halted !== "") return root.haltText
    if (root.notice !== "") return root.notice
    if (root.copiedHint !== "") return root.copiedHint
    if (!root.signedIn) return root.t("нет входа")
    // Buffering is not text: the ring around the cover says it, in place, and
    // without a word that would appear and vanish three times a second.
    if (!root.hasTrack) return root.t("готов")
    return api.busy ? "…" : ""
  }
  readonly property bool statusUrgent: api.errorText !== "" || root.halted !== ""

  readonly property color fg: bar && bar.barForeground !== undefined ? bar.barForeground : Color.foreground
  // Text that is there but not speaking: the artist under the title, the hints, a
  // placeholder in an empty field. It cannot be `Qt.darker(fg)`, which is what this was:
  // darkening the ink of a light theme darkens the darkest colour there is, so on a light
  // card every one of those lines came out as black as the title it sits under. Half-
  // strength ink over whatever is behind it is dimmer on both kinds of card.
  readonly property color dim: Util.alpha(root.fg, 0.55)
  readonly property color textColor: Color.popups ? Color.popups.text : Color.foreground
  readonly property color cardBg: bar && bar.background !== undefined ? bar.background : Color.background
  // The surface the popup sits on. Used for the scrim under the percentage: the
  // theme's own panel colour is dark in a dark theme and light in a light one,
  // so the label never has to fight the album art.
  readonly property color panelBackground: Color.popups && Color.popups.background !== undefined
    ? Color.popups.background
    : Color.background

  // The queue is drawn whole, from its first track to its last, and the row that is
  // playing is marked in the place it already has. It used to be a window that started
  // at the current track, which meant a click on a row below it re-anchored the window:
  // the rows above the new track vanished, every number that stayed meant a different
  // track than a second before, and the list under the hand changed while the hand was
  // on it. Every other list in the panel — a section, a playlist, the search results —
  // stays where it is when a row is clicked, and the queue is a list too.
  readonly property int upcomingStart:
    Math.max(0, Number(status.index === undefined ? -1 : status.index))

  // What is left to play, from the current track on: the footer's summary. The list
  // itself is the whole queue, so this is what the line says, not what is drawn.
  readonly property var upcoming: {
    if (!queue || queue.length === 0) return []
    return queue.slice(root.upcomingStart)
  }

  // Refresh while a popup is open or music is playing; otherwise idle cheaply.
  //
  // One line of geometry also goes to the shell log, so a layout complaint can
  // be checked with numbers instead of a screenshot. It fires once per session
  // for the bar row and once per popup opening.
  property bool _reportedBarLayout: false
  // Whether the card has been drawn at least once since it opened. Until then the popup
  // window is mapped but empty, and the screen-wide input region the shell gives that
  // window is a blanket: every click on every other application is swallowed while the
  // first frame is laid out. The mask below waits for this flag; see the `panel` instance.
  property bool _popupPainted: false
  property bool _watching: false
  property string _loggedTrack: ""
  property int _queueIndex: -2
  onWidthChanged: reportBarLayout()

  function reportBarLayout() {
    if (root._reportedBarLayout) return
    if (barRow.width <= 0) return
    root._reportedBarLayout = true
    barRow.report()
  }

  // The poll is the only thing that makes «playing» mean anything outside a button press:
  // the bar's glyph, its time and the seek slider all come from it. Fast while a track is
  // being fetched or a change is being watched, one second while it plays, slow when idle.
  Timer {
    id: pollTimer
    interval: root.buffering || root._watching ? 250 : (root.playing ? 1000 : 5000)
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // The sections are the one thing on the bar that can come back empty and stay empty: a
  // request that failed, or a reply lost while the panel was closing, left nothing to draw
  // and nothing to ask again. While the popup is up and the list of sections is empty, this
  // asks again every five seconds — the answer is cached for ten minutes, so a bar that has
  // its sections costs one request and nothing more.
  Timer {
    id: sectionsWatch
    interval: 5000
    repeat: true
    // Either the sections could not be fetched or the section that is chosen came back
    // with nothing in it: both leave a bar whose every item looks empty.
    running: root.opened && root.signedIn && (root.sources.length === 0
      || (root.view === "browse" && root.tracks.length === 0
          && root.playlists.length === 0 && !session.loading("browse")
          && root.browseSlug !== "" && root.browseSlug !== "favorites"
          && root.openPlaylist === null))
    onTriggered: {
      root.loadSources()
      root.reloadEmptySection()
    }
  }

  // A change is watched closely for a moment; after that the poll goes back to its rhythm.
  Timer {
    id: watchTimer
    interval: 5000
    repeat: false
    onTriggered: root._watching = false
  }

  // A copied link is confirmed in the status line and then forgotten: the line is the one
  // place in the card that can say something without moving anything.
  Timer {
    id: copiedHintTimer
    interval: 2500
    repeat: false
    onTriggered: root.copiedHint = ""
  }

  Component.onCompleted: {
    refresh()
    reportBarLayout()
    loadAccounts()
  }

  // ----------------------------------------------------------------- io ---

  // The daemon's protocol lives in one module: it owns the envelope, the process, the
  // answer, the busy count and the sentence a refusal becomes. Nothing here builds an
  // argv or reads `error.message` any more.
  BackendClient {
    id: api
    cli: root.cli
    language: root.language
  }

  readonly property bool streaming: status.streaming === true

  // Position display. The backend reports a position once per poll; between
  // polls the widget interpolates, and right after a seek it holds the target
  // until the backend confirms it. Without this the knob snapped back to the
  // stale reported position on release and jumped forward a second later, which
  // is what made seeking feel broken.
  property real reportedPosition: 0
  property double reportedAt: 0
  property real seekTarget: -1
  property double seekTargetAt: 0
  property real pendingSeek: -1
  property int tick: 0

  readonly property real displayPosition: {
    root.tick // reactive dependency: the ticker below advances it
    var now = Date.now()
    if (root.seekTarget >= 0 && now - root.seekTargetAt < 2500) return root.seekTarget
    if (!root.playing || root.paused) return root.reportedPosition
    var upper = root.duration > 0 ? root.duration : root.reportedPosition + 3600
    return Math.min(upper, root.reportedPosition + (now - root.reportedAt) / 1000)
  }

  // Advances the interpolated position while music plays. The poll reports a position
  // once a second, so without this the bar only steps when an answer lands: a late poll
  // and the bar sits still, a track change watched at 250 ms and it jerks forward by
  // four seconds at a time. `displayPosition` reads it, which is why they are neighbours.
  Timer {
    interval: 250
    running: root.playing && !root.paused
    repeat: true
    onTriggered: root.tick++
  }

  // Every status document the panel takes — the poll, or the answer to a command that
  // returns one (`next`, `previous`, a like, an account switch) — carries a position, and
  // the bar's position has to come from the same snapshot as its title. A document that
  // moved the track while the position stayed at the previous poll's value is a bar that
  // shows the new title over the old track's elapsed time; worse, a command's answer
  // applied while a poll was in flight could leave that mismatch standing for seconds.
  // One function, so the two never come from different snapshots.
  function applyStatus(doc) {
    if (!doc) return
    // The poll hands back a whole document each time, and a document that repeats the
    // last one is not a change: the panel plans the visible list from `history` and
    // `people`, so a new array identity rebuilds every row on screen — once a poll,
    // under a pointer that then waits for the rows it was over to exist again.
    var adopted = StatusShape.adopt(root.status, doc)
    if (adopted !== root.status) root.status = adopted
    root.reportedPosition = Number(doc.position || 0)
    root.reportedAt = Date.now()
    root.tick++
    if (root.seekTarget >= 0 && Math.abs(root.reportedPosition - root.seekTarget) < 2) {
      root.seekTarget = -1
    }
  }

  // A drag asks the backend to follow the hand, but not on every mouse move: one seek
  // per 150 ms is enough to hear the position and cheap for a local file.
  Timer {
    id: liveSeek
    interval: 150
    repeat: false
    onTriggered: {
      if (root.pendingSeek < 0) return
      var target = root.pendingSeek
      root.pendingSeek = -1
      api.request("seek", { value: Math.round(target) })
    }
  }

  // Volume is optimistic for the same reason as the position: the backend
  // reports it once per poll, and a drag must not be dragged back by that.
  property real volumeTarget: -1
  property double volumeTargetAt: 0
  property real pendingVolume: -1
  property real lastAudibleVolume: 70

  readonly property real displayVolume: {
    if (root.volumeTarget >= 0 && Date.now() - root.volumeTargetAt < 2000) return root.volumeTarget
    return root.volume
  }

  // A drag asks the backend to follow the hand. The transport is a Unix socket
  // write (about 0.4 ms), so this throttle is only here to keep the mpv commands
  // and the MPRIS updates from flooding: 50 ms is under the threshold where a
  // change feels detached from the hand.
  Timer {
    id: wheelWrite
    interval: 400
    repeat: false
    // A wheel notch is a whole action, unlike a drag: the volume is written down
    // once the wheel stops, so a restart does not lose it.
    onTriggered: if (root.volumeTarget >= 0) root.setVolume(root.volumeTarget, false)
  }

  Timer {
    id: liveVolume
    interval: 50
    repeat: false
    onTriggered: {
      if (root.pendingVolume < 0) return
      var target = root.pendingVolume
      root.pendingVolume = -1
      api.request("volume", { value: Math.round(target), live: true })
    }
  }

  // Search-as-you-type: the cheap suggestions call after a short pause, the
  // search itself after a longer one. Both are restarted by the next keystroke,
  // so a typed query costs a handful of calls and never a burst — and the search
  // also runs immediately on Enter or on a tap of a suggestion.
  Timer {
    id: suggestTimer
    interval: 250
    repeat: false
    onTriggered: root.loadSuggestions()
  }

  Timer {
    id: searchTimer
    interval: 700
    repeat: false
    onTriggered: root.runSearch(false)
  }

  function setVolume(value, live) {
    var clamped = Math.max(0, Math.min(100, value))
    root.volumeTarget = clamped
    root.volumeTargetAt = Date.now()
    if (clamped > 0) root.lastAudibleVolume = clamped
    if (live) {
      root.pendingVolume = clamped
      liveVolume.restart()
      return
    }
    root.pendingVolume = -1
    liveVolume.stop()
    api.request("volume", { value: Math.round(clamped) })
  }

  function toggleMute() {
    root.setVolume(root.displayVolume > 0 ? 0 : root.lastAudibleVolume, false)
  }

  // Settings live in the backend so the popup can change them; a shell.json
  // entry for the same name still wins, which is how the bar options stay
  // overridable by hand.
  function setPreference(name, value) {
    var settings = {}
    settings[String(name)] = value
    api.request("preferences", { set: settings }, function(answer) {
      if (answer && answer.ok) root.refresh()
    })
  }

  function isLiked(track) {
    return track ? track.is_liked === true : false
  }

  // Likes made from a row: a list keeps its own copy of the track, and a delegate is handed
  // a copy of that copy, so the heart cannot be flipped by editing the track in the list —
  // only by handing the rows a new list. `Likes.js` does that rebuild and says why; which
  // lists need it is the session's answer, not this file's, and a fifth list of tracks
  // would otherwise join the four that were named here by being forgotten.
  function markLiked(key, liked) {
    session.like(key, liked)
  }

  function toggleLikeFor(track) {
    if (!track || String(track.key || "") === "") return
    var key = String(track.key)
    var liked = root.isLiked(track)
    api.request("like", { key: key, liked: !liked }, function(answer) {
      if (!answer || !answer.ok || !answer.data) return
      root.markLiked(key, answer.data.liked === true)
      root.applyStatus(answer.data.status)
      root.refreshMyMusic()
    })
  }

  function toggleLike() {
    if (!root.hasTrack) return
    var key = root.trackValue("key", "")
    if (key === "") return
    api.request("like", { key: key, liked: !root.liked }, function(answer) {
      if (!answer || !answer.ok || !answer.data) return
      // The answer carries the refreshed status, so the heart flips in one round
      // trip instead of waiting for the next poll.
      root.applyStatus(answer.data.status)
      // Every list holds its own copy of the track, and this key is in one of them:
      // the player's heart and the row of the very same track are one fact, so the
      // row flips with it instead of waiting for the list to be fetched again.
      root.markLiked(key, answer.data.liked === true)
      root.refreshMyMusic()
    })
  }

  function megabytes(bytes) {
    return Math.round(Number(bytes || 0) / 1048576) + " МБ"
  }

  function seekTo(target) {
    var upper = root.duration > 0 ? root.duration : target
    var clamped = Math.max(0, Math.min(upper, target))
    root.seekTarget = clamped
    root.seekTargetAt = Date.now()
    root.reportedPosition = clamped
    root.reportedAt = Date.now()
    root.tick++
    return clamped
  }

  function seekLive(target) {
    var clamped = seekTo(target)
    if (root.streaming) return
    root.pendingSeek = clamped
    liveSeek.restart()
  }

  function seekFinal(target) {
    var clamped = seekTo(target)
    root.pendingSeek = -1
    liveSeek.stop()
    api.request("seek", { value: Math.round(clamped) })
  }

  function refresh() {
    // Quiet: the poll is the widget breathing, not a command the reader gave it.
    api.request("status", { quiet: true }, function(answer) {
      if (!answer || !answer.ok) return
      // The status and the position are one snapshot; `applyStatus` keeps them one.
      root.applyStatus(answer.data)
      if (root.volumeTarget >= 0 && Math.abs(Number(answer.data.volume || 0) - root.volumeTarget) < 1) {
        root.volumeTarget = -1
      }
      if (Number(answer.data.volume || 0) > 0) {
        root.lastAudibleVolume = Number(answer.data.volume)
      }
      // The queue is a hundred tracks: reload it when the track actually changes
      // rather than on every status poll, which during buffering is four a
      // second.
      if (root.opened && Number(answer.data.index) !== root._queueIndex) {
        root._queueIndex = Number(answer.data.index)
        root.loadQueue()
      }
      // One line per track so the widget's own view of the state can be checked
      // from the shell log instead of a screenshot.
      var key = String((answer.data.track || {}).key || "-")
      if (root._loggedTrack !== key) {
        root._loggedTrack = key
        // A track can also change without this widget asking — the media keys go
        // through MPRIS — so a change is worth watching closely for a moment.
        if (root._loggedTrack !== "") {
          root._watching = true
          watchTimer.restart()
        }
        console.log("[vk-music] widget state", JSON.stringify({
          signedIn: root.signedIn,
          playing: root.playing,
          loading: root.loading,
          buffering: root.buffering,
          percent: root.buffer.percent,
          title: root.hasTrack ? root.trackValue("title") : null,
          queue: answer.data.queueLength,
          error: api.errorText
        }))
      }
    }, true)
  }

  function loadQueue() {
    var token = session.begin("queue")
    api.request("queue", {}, function(answer) {
      if (!session.accept(token)) return
      if (answer && answer.ok) root.queue = answer.data
      // The other moment the list may move: the queue just arrived, or the track that is
      // playing is a different one and its row has to be found in a list that is drawn
      // from the first track and does not otherwise follow the player.
      Qt.callLater(root.revealPlayingRow)
    })
  }

  // The first Browse open after login should not wait on the sections: ask for them once
  // per plugin lifetime, as soon as the status says there is an account, and let the
  // ten-minute cache under `loadSources` serve the open. Called from `onStatusChanged`.
  // The warm-up is silent: a failure leaves the error line alone.
  function warmSources() {
    if (root._sectionsWarmed) return
    root._sectionsWarmed = true
    root.loadSources(true)
  }

  function loadSources(silent) {
    // Opening the popup used to ask for these every time, and each answer queued behind the
    // others; they barely change, so one answer serves ten minutes.
    //
    // Nothing here may be able to block the next ask for good. `sourcesLoadedAt` is stamped
    // by a successful answer only — a failure used to be remembered as if it had succeeded,
    // and the bar sat there with nothing in it but «Люди» for ten minutes — and the "in
    // flight" guard is a four-second window rather than a flag, because a reply that never
    // arrives (a process destroyed before its output was read) would leave that flag set
    // for the life of the shell. Together with the retry under `sectionsWatch` the bar fills
    // itself in, whatever went wrong.
    var now = Date.now()
    if (root.sources.length > 0 && now - session.sourcesLoadedAt < 600000) return
    if (now - session.sourcesAskedAt < 4000) return
    session.sourcesAskedAt = now
    api.request("sections", silent === true ? { silent: true } : {}, function(answer) {
      if (answer && answer.ok) {
        root.sources = answer.data || []
        session.sourcesLoadedAt = Date.now()
      }
    })
  }

  // Suggestions are the cheap call — VK's own player asks for them as you type —
  // so they come first. The search itself waits for a pause, and every keystroke
  // cancels both, so a typed query costs a handful of calls and never a burst.
  function loadSuggestions() {
    var text = root.query.trim()
    if (text.length < 2) {
      root.suggestions = []
      return
    }
    api.request("suggestions", { query: text }, function(answer) {
      // The user may have typed on while this was in flight.
      if (answer && answer.ok && root.query.trim() === text) root.suggestions = answer.data || []
    })
  }

  // Recent queries, most recent first, from the daemon's state file. A committed
  // search is what goes in: the debounce means only settled text is ever sent.
  readonly property var history: root.status.history || []
  // People whose playlists were opened before: the local stand-in for VK's
  // bookmarks, which its API no longer exposes.
  readonly property var people: root.status.people || []

  function runSearch(force) {
    var text = root.query.trim()
    if (text.length < 2) {
      session.put("results", [])
      root.resultsMore = false
      session.put("foundPlaylists", [])
      root.artists = []
      root.artistsMore = false
      root.searchState = "typing"
      session.setLoading("searchMore", false)
      return
    }
    // One box, three kinds of answer: a playlist search and an artist search are the
    // same request to different VK methods, so everything else about searching stays
    // the same.
    if (root.searchMode === "playlists") {
      if (!force && text === root._searchedQuery && root.foundPlaylists.length > 0) return
      root._searchedQuery = text
      root.searchState = "results"
      root.loadPlaylistSearch()
      return
    }
    if (root.searchMode === "artists") {
      if (!force && text === root._searchedQuery && root.searchState === "results") return
      root._searchedQuery = text
      root.searchState = "searching"
      // A page still on its way belongs to the query being replaced, and its flag has to go
      // with it: it would otherwise leave «Ещё» disabled for the new list.
      session.setLoading("searchMore", false)
      if (root.artistSearchScope === "artists") {
        root.loadArtistSearch()
        return
      }
      root.loadTrackSearch(text, true)
      return
    }
    // Typing a letter and deleting it again should not cost a second search, and
    // neither should the debounce firing while the same search is still in
    // flight. A search that failed leaves the state at "typing", so it can be
    // retried by typing again.
    if (!force && text === root._searchedQuery && root.searchState !== "typing") return
    root._searchedQuery = text
    // A page still on its way belongs to the query being replaced, and its flag has
    // to go with it: it would otherwise leave «Ещё» disabled for the new list.
    session.setLoading("searchMore", false)
    root.loadTrackSearch(text, true)
  }

  // The track search, shared by the track mode and by the artists box's songs scope.
  function loadTrackSearch(text, remember) {
    var token = session.begin("search")
    api.request("search", { query: text, remember: remember === true }, function(answer) {
      if (!session.accept(token)) return
      if (answer && answer.ok) {
        session.put("results", answer.data.tracks || [])
        root.resultsMore = answer.data.more === true
        root.searchState = "results"
      } else {
        root.searchState = "typing"
      }
    })
  }

  // «Ещё»: VK answers 300 results per search page (its maximum), and a page that came
  // back full is the only sign that another one is worth asking for. The rows append
  // to the list the user is already looking at, as a section page does.
  function searchMoreTracks() {
    if (!root.resultsMore || session.loading("searchMore")) return
    var text = root._searchedQuery
    var offset = root.results.length
    // The same guard as the search itself: a new query cancels this answer, and this
    // answer cancels nothing else, because only one of the two is in flight with a
    // list on screen.
    var token = session.begin("search", "searchMore")
    api.request("search", { query: text, offset: offset }, function(answer) {
      if (!session.accept(token)) return
      if (!answer || !answer.ok) return
      session.append("results", answer.data.tracks || [])
      root.resultsMore = answer.data.more === true
    })
  }

  // The artist search. `audio.searchArtists` answers with no total — its `count` is the
  // page it just returned — so, like the track search, a full page is the only sign that
  // «Ещё» is worth asking for.
  function loadArtistSearch() {
    var text = root.query.trim()
    if (text.length < 2) {
      root.artists = []
      root.artistsMore = false
      return
    }
    var token = session.begin("artists")
    api.request("artist_search", { query: text }, function(answer) {
      if (!session.accept(token)) return
      if (answer && answer.ok && answer.data) {
        root.artists = answer.data.artists || []
        root.artistsMore = answer.data.more === true
      } else {
        root.artists = []
        root.artistsMore = false
      }
      root.searchState = "results"
    })
  }

  function searchMoreArtists() {
    if (!root.artistsMore || session.loading("artistsMore")) return
    var text = root._searchedQuery
    var token = session.begin("artists", "artistsMore")
    api.request("artist_search", { query: text, offset: root.artists.length }, function(answer) {
      if (!session.accept(token)) return
      if (!answer || !answer.ok) return
      root.artists = root.artists.concat(answer.data.artists || [])
      root.artistsMore = answer.data.more === true
    })
  }

  // People and their playlists: the friend list, anyone opened by link or name,
  // and whatever the playlist search found. VK's own bookmarks API is gone, so
  // «Недавние» — the people opened before — stands in for «закладки».
  property alias friends: session.friends
  property var person: null
  property alias personPlaylists: session.personPlaylists
  // A person's own audio: the page opens with the first page of it, and the two
  // numbers say whether «Ещё» has a page behind it. VK's `audio.get` answers a real
  // total, so the button knows without a round trip that comes back empty.
  property bool personTracksMore: false
  property int personTracksTotal: 0
  // A person's page is two bands and one tab: their playlists, and their own audio. Only
  // the band on screen is the list the cursor walks, so a page never opens in the middle
  // of the other one — the scroll that used to land on the tracks under the playlists.
  // Both arrays arrive with the same answer, so switching needs no request. The page
  // opens on the playlists, the band VK puts first and the one the friends page is a way
  // into.
  property string personTab: "playlists"
  property string personQuery: ""
  // «/» filters the list in front of you rather than searching VK: vim's search
  // inside the open buffer. It applies to whatever the panel is showing, and it is
  // only a view of the same data, so clearing it costs nothing.
  property bool filtering: false
  property string filter: ""
  // The filter field lives inside the list component, where the root cannot reach
  // it: it takes the keyboard itself and reports back, which is also what the key
  // catcher needs to know before it decides who owns the keys.
  property bool filterFocused: false

  function startFilter() {
    root.filtering = true
  }

  function focusSearchField() {
    if (root.view !== "search" || root.openPlaylist !== null || root.filtering) return
    var field = root.activeList().searchField
    if (field && field.visible) field.forceActiveFocus()
  }

  function clearFilter() {
    root.cursor = -1
    root.filter = ""
    root.filtering = false
    root.filterFocused = false
    root.focusList()
  }

  function filterActive() {
    return root.filter.trim() !== ""
  }

  function indexOfItem(list, item) {
    return ListShape.indexOf(list, item)
  }

  // A playlist that was opened rather than started: what it holds, and where to
  // come back to.
  property var openPlaylist: null
  property alias playlistTracks: session.playlistTracks
  property string playlistBack: ""
  // Where the playlist was opened from. A playlist opened from a search must come
  // back to that search, with the query still in the field.
  property string playlistBackView: ""
  property alias foundPlaylists: session.foundPlaylists
  // «Треки», «Плейлисты» or «Исполнители»: one search box, three kinds of answer.
  property string searchMode: "tracks"
  // The «Исполнители» box answers in two scopes: `tracks` searches the songs of that name
  // with `audio.search`, `artists` searches the artist cards themselves. A name typed here
  // is usually a wish to hear the songs, so the songs are the default; the credit on a
  // track opens this scope.
  property string artistSearchScope: "tracks"
  // Which page of the settings is open. Three pages instead of one column with rules
  // between its groups: the rules were the only thing telling a reader where one group
  // ended, and a bar of cells says it without a line — the same bar that chooses a section
  // or the kind of search answer.
  property string settingsTab: "account"
  readonly property var settingsTabs: ["account", "bar", "playback"]

  // Which of the card's places the popup's bar offers, in the order they stand there. The
  // gear is not one of them: it is not a place in the card, and a bar that could hide the
  // way to the settings could not be put back. Read through a function and never cached —
  // a `readonly property` over a field of a `var` keeps its first value in this file, and a
  // bar that cannot be re-arranged until the shell restarts is exactly that bug.
  readonly property var panelTabOrder: ["queue", "browse", "search"]
  function panelTabs() {
    var stored = root.prefs.panelTabs
    var out = []
    if (stored && stored.length !== undefined) {
      for (var i = 0; i < stored.length; i++) {
        var name = String(stored[i])
        if (root.panelTabOrder.indexOf(name) >= 0 && out.indexOf(name) < 0) out.push(name)
      }
    }
    return out.length >= 2 ? out : ["queue", "browse", "search"]
  }

  // Which of VK's sections the browse bar's row of chips leaves out. The list it stores is
  // the hidden ones, so a section VK adds later appears by itself. «Люди» is not in it: it
  // is the way in to people, not a section, and it stands first for that reason.
  function hiddenSections() {
    var stored = root.prefs.hiddenSections
    var out = []
    if (stored && stored.length !== undefined) {
      for (var i = 0; i < stored.length; i++) out.push(String(stored[i]))
    }
    return out
  }

  function sectionShown(slug) {
    return root.hiddenSections().indexOf(String(slug)) < 0
  }

  function visibleSections() {
    var shown = []
    for (var i = 0; i < root.sources.length; i++) {
      if (root.sectionShown(root.sourceSlug(root.sources[i]))) shown.push(root.sources[i])
    }
    return shown
  }

  // Two sections stay, for the same reason two cells of the top bar stay: one is a bar you
  // cannot compare anything in. A chip already switched off can always come back.
  function canToggleSection(slug) {
    return !root.sectionShown(slug) || root.visibleSections().length > 2
  }

  function toggleSection(slug) {
    if (!root.canToggleSection(slug)) return
    var hidden = root.hiddenSections()
    var index = hidden.indexOf(String(slug))
    if (index >= 0) hidden.splice(index, 1)
    else hidden.push(String(slug))
    root.setPreference("hiddenSections", hidden)
    // The page on screen was the section just switched off: the bar no longer offers it, so
    // the panel moves to the first one it does rather than sitting on a page with no chip.
    if (!root.sectionShown(slug) && root.effectiveBrowse() === String(slug)) {
      var shown = root.visibleSections()
      root.scheduleBrowse(shown.length > 0 ? root.sourceSlug(shown[0]) : "friends")
    }
  }

  function panelTabShown(key) {
    return root.panelTabs().indexOf(key) >= 0
  }

  // Two cells are the floor: a bar with one cell is a bar you cannot leave, so the cell
  // that would take the count below two does nothing rather than the click being ignored
  // silently by the daemon.
  function canTogglePanelTab(key) {
    return !root.panelTabShown(key) || root.panelTabs().length > 2
  }

  function togglePanelTab(key) {
    if (!root.canTogglePanelTab(key)) return
    var chosen = root.panelTabs()
    var index = chosen.indexOf(key)
    if (index >= 0) chosen.splice(index, 1)
    else chosen.push(key)
    // Sent in the bar's own order, so switching a cell back on returns it to its place
    // rather than to the end.
    var ordered = []
    for (var i = 0; i < root.panelTabOrder.length; i++) {
      if (chosen.indexOf(root.panelTabOrder[i]) >= 0) ordered.push(root.panelTabOrder[i])
    }
    root.setPreference("panelTabs", ordered)
  }

  // Right-clicking a row offers what can be done with a track without throwing
  // away the queue you are listening to.
  property var pendingTrack: null
  property int pendingIndex: -1
  // Where the pointer asked for a menu, in the key catcher's own coordinates: the card
  // lands beside the point, and the point itself is past the title. A menu that spans the
  // panel instead is a second band of the list rather than a thing laid over it.
  property real pendingMenuX: 0
  property real pendingMenuY: 0

  // A row deep in a list counts its own pixels, and the card is placed in the panel's.
  // The row hands itself in — a component cannot reach the ids of this file — and the
  // mapping happens here, where `keys` is a name.
  function menuPoint(item, x, y) {
    if (!item) return { x: 0, y: 0 }
    var point = item.mapToItem(keys, Number(x || 0), Number(y || 0))
    return { x: point.x, y: point.y }
  }

  function openRowMenu(track, queueIndex, x, y) {
    if (!track || !track.key) return
    root.pendingTrack = track
    root.pendingIndex = queueIndex === undefined ? -1 : Number(queueIndex)
    root.pendingMenuX = Number(x || 0)
    root.pendingMenuY = Number(y || 0)
  }

  function closeRowMenu() {
    root.pendingTrack = null
    root.pendingIndex = -1
  }

  // The two things a track row can do without opening it: the row under the pointer is
  // either somewhere in the queue or somewhere a list is offering.
  function trackMenuRows() {
    var at = root.pendingIndex >= 0
    return [
      {
        icon: at ? "play" : "list-plus",
        label: at ? root.t("Играть сейчас") : root.t("В очередь"),
        action: function() {
          if (at) root.jumpPending()
          else root.queuePendingTrack(false)
        }
      },
      {
        icon: at ? "trash-2" : "skip-forward",
        label: at ? root.t("Убрать") : root.t("Следующим"),
        action: function() {
          if (at) root.removePending()
          else root.queuePendingTrack(true)
        }
      }
    ]
  }

  // A playlist's own menu, for the hand that wants «скопировать ссылку» rather than a
  // click that opens the list. It is the track menu's card with other rows in it, and it
  // opens where the pointer asked for it.
  property var pendingPlaylist: null
  // What the status line says for a moment after a link is copied: a copy leaves no other
  // trace on screen, and a menu that closes with nothing to show reads as a miss.
  property string copiedHint: ""

  function openPlaylistMenu(playlist, x, y) {
    if (!playlist) return
    root.pendingPlaylist = playlist
    root.pendingMenuX = Number(x || 0)
    root.pendingMenuY = Number(y || 0)
  }

  function closePlaylistMenu() {
    root.pendingPlaylist = null
  }

  // ----------------------------------------------------------------- sorting ---
  //
  // The order a list is drawn in, chosen from the bar. It is the list's own order, not the
  // plan's: `SessionLists.put()` sorts the array an answer lands in, so «Играть весь
  // плейлист», the queue it builds and «Ещё»'s offset all already agree with the screen —
  // the filter is the only thing that draws fewer rows than the list holds.
  property bool sortMenuOpen: false
  property real sortMenuX: 0
  property real sortMenuY: 0

  // What this page can order: the Plan's own answer. A family is offered exactly when a
  // non-empty segment of it is drawn, so the menu cannot re-derive the page from the View,
  // the Page slug, the artist tab, the My Music tab or the search mode the rows left behind.
  function sortScopes() {
    return root.listPlan().families
  }

  function sortMode(family) {
    return family === "playlists" ? session.playlistSort : session.trackSort
  }

  function sortActive() {
    var scopes = root.sortScopes()
    for (var i = 0; i < scopes.length; i++) {
      if (root.sortMode(scopes[i]) !== "vk") return true
    }
    return false
  }

  // Neutral while the list is in VK's own order, then the direction it runs in. Two lists
  // on one page may disagree, and a button cannot show two arrows: it stays neutral and
  // the menu says which is which.
  function sortGlyphName() {
    var scopes = root.sortScopes()
    if (scopes.length !== 1) return "arrow-up-down"
    var mode = root.sortMode(scopes[0])
    if (mode.indexOf("-asc") > 0) return "arrow-up-narrow-wide"
    if (mode.indexOf("-desc") > 0) return "arrow-down-wide-narrow"
    return "arrow-up-down"
  }

  function sortModeLabel(family, mode) {
    if (family === "playlists") {
      if (mode === "count-desc") return root.t("Сначала большие")
      if (mode === "count-asc") return root.t("Сначала маленькие")
      return root.t("Порядок VK")
    }
    if (mode === "duration-desc") return root.t("Сначала длинные")
    if (mode === "duration-asc") return root.t("Сначала короткие")
    return root.t("Порядок VK")
  }

  function sortTooltip() {
    var scopes = root.sortScopes()
    if (scopes.length !== 1) return root.t("Сортировка")
    return root.t("Сортировка") + ": " + root.sortModeLabel(scopes[0], root.sortMode(scopes[0]))
  }

  function sortMenuRows() {
    var rows = []
    var scopes = root.sortScopes()
    for (var s = 0; s < scopes.length; s++) {
      var family = scopes[s]
      var modes = Sort.modes(family)
      var current = root.sortMode(family)
      for (var i = 0; i < modes.length; i++) {
        var mode = modes[i]
        var label = root.sortModeLabel(family, mode)
        if (scopes.length > 1) {
          label = (family === "playlists" ? root.t("Плейлисты") : root.t("Треки")) + " · " + label
        }
        rows.push({
          icon: mode === current ? "check" : "",
          label: label,
          highlighted: mode === current,
          action: (function(chosenFamily, chosenMode) {
            return function() { root.changeSort(chosenFamily, chosenMode) }
          })(family, mode)
        })
      }
    }
    return rows
  }

  function openSortMenu(x, y) {
    if (root.sortScopes().length === 0) return
    root.sortMenuX = Number(x || 0)
    root.sortMenuY = Number(y || 0)
    root.sortMenuOpen = true
  }

  function closeSortMenu() {
    root.sortMenuOpen = false
  }

  // A different order moves every row of the page, and the keyboard's place is a row, not
  // an index: the item under the cursor is held by its `key` across the rebuild, so Enter
  // after `s` plays what it played before.
  function changeSort(family, mode) {
    root.sortMenuOpen = false
    var held = null
    var before = root.cursorItems()
    if (root.cursor >= 0 && root.cursor < before.length) held = before[root.cursor]
    session.setSort(family, mode)
    root.setPreference(family === "playlists" ? "playlistSort" : "trackSort", mode)
    if (held !== null) root.cursor = ListShape.indexOf(root.cursorItems(), held)
  }

  // The daemon's answer is the order's home: the choice outlives the panel, and every
  // account's session is told what it is. Only a difference is acted on — the status poll
  // hands the same values back every few seconds, and rebuilding a list under the pointer
  // for them would be a list that moves on its own.
  function syncSorts() {
    var playlists = Sort.sanitize("playlists", root.prefs.playlistSort)
    var tracks = Sort.sanitize("tracks", root.prefs.trackSort)
    if (playlists !== session.playlistSort) session.setSort("playlists", playlists)
    if (tracks !== session.trackSort) session.setSort("tracks", tracks)
  }

  onPrefsChanged: root.syncSorts()

  // What a playlist has that is not a way into it: whether it is in my music, the link to
  // share, and the page on VK. The save row is lit and picked when the list is already
  // saved, and the answer to the save comes back through `pendingPlaylist`, which rebuilds
  // this list — the row flips under the pointer that clicked it.
  function playlistMenuRows() {
    var playlist = root.pendingPlaylist
    if (!playlist) return []
    var rows = []
    // Only a list VK lets me save gets the row; on a generated one it would be a click that
    // cannot work, which is worse than no click.
    if (playlist.can_follow === true || playlist.is_following === true) {
      rows.push({
        icon: "heart",
        label: playlist.is_following === true ? root.t("Из моей музыки") : root.t("В мою музыку"),
        highlighted: playlist.is_following === true,
        action: function() { root.togglePlaylistFollow(playlist) }
      })
    }
    rows.push({
      icon: "copy",
      label: root.t("Скопировать ссылку"),
      action: function() {
        root.copyPlaylistLink(playlist)
        root.closePlaylistMenu()
      }
    })
    rows.push({
      icon: "external-link",
      label: root.t("Открыть в браузере"),
      action: function() {
        root.openPlaylistInBrowser(playlist)
        root.closePlaylistMenu()
      }
    })
    return rows
  }

  // The line under a playlist's name in its menu: how much is in it, which is what decides
  // whether opening it is worth the click.
  function playlistMenuDetail() {
    var playlist = root.pendingPlaylist
    if (!playlist) return ""
    var count = Number(playlist.count || 0)
    if (!(count > 0)) return ""
    return count + " " + I18n.plural(root.language, count,
      root.t("трек"), root.t("трека"), root.t("треков"))
  }

  // Saving a playlist to my music is VK's follow: the list comes back under my own ids as
  // a copy of the original, and the card that was an outline fills in. Unfollowing is the
  // same call with the copy removed, found by the service — the panel's answer may be a
  // search result that was never followed, so it cannot name the copy itself.
  //
  // Nothing on screen waits for the round trip: a heart that fills a second late reads as
  // a heart that did not hear the click. The answer is what corrects it.
  function setPlaylistFollowing(playlist, following) {
    if (!playlist) return
    var key = String(playlist.key || "")
    if (key === "") return
    session.follow(key, following === true,
      Number(playlist.copy_owner_id || 0), Number(playlist.copy_playlist_id || 0))
    if (root.openPlaylist !== null && String(root.openPlaylist.key || "") === key) {
      root.openPlaylist = Follows.mark([root.openPlaylist], key, following === true,
        Number(playlist.copy_owner_id || 0), Number(playlist.copy_playlist_id || 0))[0]
    }
    // The menu shows the state it is about to change: a button that still reads «В мою
    // музыку» after the heart filled is a second click that undoes the first.
    if (root.pendingPlaylist !== null && String(root.pendingPlaylist.key || "") === key) {
      root.pendingPlaylist = Follows.mark([root.pendingPlaylist], key, following === true,
        Number(playlist.copy_owner_id || 0), Number(playlist.copy_playlist_id || 0))[0]
    }
    api.request("playlist_follow", {
      ownerId: Number(playlist.owner_id || 0),
      playlistId: Number(playlist.playlist_id || 0),
      accessKey: String(playlist.access_key || ""),
      following: following === true
    }, function(answer) {
      // A refusal is the daemon's to explain, in `api.errorText`; the lists go back to what
      // was actually saved rather than staying on the optimistic guess.
      if (!answer || !answer.ok) {
        var saved = following !== true
        session.follow(key, saved, Number(playlist.copy_owner_id || 0),
          Number(playlist.copy_playlist_id || 0))
        return
      }
      var page = answer.data || {}
      var fresh = page.playlist || null
      var now = page.following === true
      session.follow(key, now,
        fresh ? Number(fresh.copy_owner_id || 0) : 0,
        fresh ? Number(fresh.copy_playlist_id || 0) : 0)
      if (fresh) {
        if (root.openPlaylist !== null && String(root.openPlaylist.key || "") === key) {
          root.openPlaylist = fresh
        }
        if (root.pendingPlaylist !== null && String(root.pendingPlaylist.key || "") === key) {
          root.pendingPlaylist = fresh
        }
      }
      // «Избранное» is the list of saved copies, so a save and a removal both change what
      // belongs on it: the page on screen is answered with the authoritative list.
      if (root.browseSlug === "favorites" && root.openPlaylist === null) {
        session.put("playlists", page.playlists || [])
      }
    })
  }

  function togglePlaylistFollow(playlist) {
    if (!playlist) return
    root.setPlaylistFollowing(playlist, playlist.is_following !== true)
  }

  // The address VK's own share button hands out, built by the service from the ids the
  // playlist is served under. Copied rather than opened: the panel has no room for a
  // browser, and the link is usually going into a chat.
  function copyPlaylistLink(playlist) {
    var link = playlist ? String(playlist.link || "") : ""
    if (link === "") return
    Quickshell.clipboardText = link
    root.closePlaylistMenu()
    root.copiedHint = root.t("Ссылка скопирована")
    copiedHintTimer.restart()
  }

  function openPlaylistInBrowser(playlist) {
    var link = playlist ? String(playlist.link || "") : ""
    if (link === "") return
    Qt.openUrlExternally(link)
    root.closePlaylistMenu()
  }

  // A queue row can be played now or dropped; anything else can be queued.
  function jumpPending() {
    var index = root.pendingIndex
    root.closeRowMenu()
    if (index < 0) return
    api.request("jump", { index: index }, function() { root.watchForTrack() })
  }

  function removePending() {
    var index = root.pendingIndex
    root.closeRowMenu()
    if (index < 0) return
    api.request("queue_remove", { index: index }, function() { root.refresh() })
  }

  function queuePendingTrack(next) {
    var track = root.pendingTrack
    root.closeRowMenu()
    if (!track || !track.key) return
    api.request(next ? "queue_next" : "queue_add", { keys: [String(track.key)] }, function() {
      root.refresh()
    })
  }

  function searchSuggestion(text) {
    if (!text) return
    root.query = text
    root.runSearch(true)
  }

  // A click on the artist is the way in to everything else by them: VK offers this client
  // no artist page, so the search for the name is the page. The request goes out at once
  // rather than through the debounce a keystroke would restart — a link that says nothing
  // for a second reads as a link that did nothing.
  function searchArtist(name) {
    var text = String(name || "").trim()
    if (text === "") return
    // A filter narrows the list in front of you, and a search brings its own.
    root.clearFilterQuiet()
    // An artist is searched among artists: left on «Плейлисты», the tab would open on a
    // list of playlists that mention the name, and on «Треки» on the songs of everyone who
    // shares it. The card it lands on is one click from the artist's albums.
    if (root.searchMode !== "artists") {
      session.cancel("foundPlaylists")
      session.cancel("search")
      root.searchMode = "artists"
    }
    // The credit on a track is a wish to hear its songs, and a credit line is often not an
    // artist VK knows at all («HOJI | CWH» is one) — so the box opens on the songs. The
    // cards are one cell away.
    root.artistSearchScope = "tracks"
    root.query = text
    root.enterSearch()
    root.runSearch(true)
  }

  // Every way in to the search tab, because one of them was a dead cell. An opened playlist
  // owns the card whichever tab is showing — that is what keeps its tracks and its «Назад»
  // when the tab beside it is pressed — so «Поиск» pressed from a playlist opened in the
  // section view put the tab up under a card that went on showing the playlist, and read as
  // a tab that does nothing. The tab that cannot show the page is the tab that ends it, and
  // the caret goes to the field last, because a field that is not on screen cannot take it.
  //
  // A person's page is left alone: it is the one page the other tabs show around, so the
  // friends list stays behind the search and comes back with the browse tab.
  function enterSearch() {
    root.cursor = -1
    if (root.openPlaylist !== null) root.closePlaylistView()
    root.view = "search"
    root.activeField().forceActiveFocus()
  }

  function focusList() {
    keys.forceActiveFocus()
  }

  // The cell of «Обзор» is two things: the way in to the tab, and — pressed from inside
  // the tab — the way back to the tab's own first page. A section is a page under this
  // tab, and so is a playlist opened on top of one, and a person's page; a cell that only
  // ever set `view` did nothing from any of them, and read as a dead button rather than as
  // the tab it is.
  function enterBrowse() {
    root.cursor = -1
    if (root.view !== "browse") {
      root.view = "browse"
      root.scheduleBrowse(root.browseSlug !== "" ? root.browseSlug : "friends")
      root.focusList()
      return
    }
    // Already here. A browse that was scheduled on the way through the tabs is dropped:
    // the page being asked for is the first one, and a section landing a moment later
    // would take it back.
    root._pendingBrowse = ""
    if (root.openPlaylist !== null) root.closePlaylistView()
    // The view is stated rather than left to `closePlaylistView`: that function returns to
    // the tab the playlist was opened from, and this cell is the browse tab whatever the
    // playlist recorded.
    root.view = "browse"
    // `browseFriends` clears what a person's page and a section left behind, so the
    // person whose page is up needs no step of its own.
    root.browseFriends()
  }

  // A filter belongs to the list it was typed in. Carrying it into a list the user did
  // not type it in hides rows they have every reason to expect: filtering a section
  // and then opening a playlist showed an empty playlist.
  function clearFilterQuiet() {
    root.filter = ""
    root.filtering = false
    root.filterFocused = false
  }

  // «[» and «]» walk the tabs, «⇧H» and «⇧L» walk the sources of the section view:
  // one pair for what is being looked at, one for where it comes from. The key catcher
  // turns h and l into cursor moves, but a shifted letter is not «h», so these arrive
  // as plain text keys and cannot be confused with navigation.
  // Running through the tabs must not fire a request per tab: the load waits until the
  // panel has settled on the section view for a moment. Short enough that stopping on
  // the tab feels instant, long enough that a burst of keypresses costs one request.
  property string _pendingBrowse: ""

  function scheduleBrowse(slug) {
    if (slug === "") return
    root._pendingBrowse = slug
    browseDelay.restart()
  }

  Timer {
    id: browseDelay
    // Long enough that passing through a tab never starts a request — a person pressing
    // the key again does it in 250-450 ms, so a shorter window let the load begin
    // between two presses and spend traffic on a tab that was already left. Short
    // enough that stopping on the tab still feels immediate, especially since the load
    // itself takes a couple of seconds.
    interval: 600
    repeat: false
    onTriggered: {
      var slug = root._pendingBrowse
      root._pendingBrowse = ""
      // The view may have moved on while the timer ran: a request for a list nobody is
      // looking at is exactly the traffic this exists to avoid.
      if (slug === "" || root.view !== "browse") return
      if (slug === "friends") root.browseFriends()
      else if (slug === "favorites") root.browseFavorites()
      else root.browseSource(slug)
    }
  }

  // The section the panel is on, counting a scheduled one: the chip lights up the
  // moment the key is pressed, even though the load waits.
  function effectiveBrowse() {
    return root._pendingBrowse !== "" ? root._pendingBrowse : root.browseSlug
  }

  function cycleSettingsTab(step) {
    var index = root.settingsTabs.indexOf(root.settingsTab)
    if (index < 0) index = 0
    var count = root.settingsTabs.length
    root.settingsTab = root.settingsTabs[(index + step + count) % count]
  }

  function cycleView(step) {
    // The cells on the bar, not all four: a key that lands on a view whose cell is off the
    // bar is a key that takes you somewhere you cannot see and cannot leave. The settings
    // are always there — the gear is not a cell that can be switched off.
    var views = root.panelTabs().concat(["settings"])
    var index = views.indexOf(root.view)
    if (index < 0) index = 0
    var next = views[(index + step + views.length) % views.length]
    // The same way in as the cells: a key that landed on the search from an opened playlist
    // found the playlist still there and read as a key that did nothing.
    if (next === "search") {
      root.enterSearch()
      return
    }
    root.view = next
    root.cursor = -1
    if (next === "browse" && root.browseSlug === "") root.scheduleBrowse("friends")
    root.focusList()
  }

  function cycleSource(step) {
    // The keys are about the section view, so they take the panel there instead of
    // doing nothing when it is on another tab — a key that silently ignores you reads
    // as a broken key.
    if (root.view !== "browse") {
      root.view = "browse"
      root.cursor = -1
      root.focusList()
    }
    var slugs = ["friends", "favorites"]
    var shown = root.visibleSections()
    for (var i = 0; i < shown.length; i++) slugs.push(root.sourceSlug(shown[i]))
    // Count from what is scheduled, not from what is loaded: the load is delayed by
    // 600 ms, and with the loaded slug a second press would ask for the same section
    // again — which is why the first press looked like it did nothing.
    var current = root._pendingBrowse !== ""
      ? root._pendingBrowse
      : (root.browseSlug === "person" || root.browseSlug === "playlist" ? "friends" : root.browseSlug)
    var index = slugs.indexOf(current)
    if (index < 0) index = 0
    var next = slugs[(index + step + slugs.length) % slugs.length]
    root.scheduleBrowse(next)
  }

  function setSearchMode(mode) {
    root.clearFilterQuiet()
    if (root.searchMode === mode) return
    root.cursor = -1
    session.cancel("search")
    session.cancel("foundPlaylists")
    session.cancel("artists")
    session.setLoading("searchMore", false)
    root.resultsMore = false
    root.artistsMore = false
    root.searchMode = mode
    // The query is the same text but the answer is a different kind of thing: the next
    // run must not be skipped as «already searched».
    root._searchedQuery = ""
    root.cursor = -1
    if (root.query.trim().length >= 2) root.runSearch(true)
  }

  // The two scopes of the artists box. Both answer the same query, and the switch is a new
  // page: the list, its cursor and its «Ещё» belong to the scope that just left.
  function setArtistSearchScope(scope) {
    var next = scope === "artists" ? "artists" : "tracks"
    if (root.artistSearchScope === next) return
    root.artistSearchScope = next
    root.cursor = -1
    session.cancel("search")
    session.cancel("artists")
    session.setLoading("searchMore", false)
    root.resultsMore = false
    root.artistsMore = false
    root._searchedQuery = ""
    if (root.query.trim().length >= 2) root.runSearch(true)
  }

  function clearSearch() {
    root.query = ""
    session.put("results", [])
    root.resultsMore = false
    root.suggestions = []
    root.artists = []
    root.artistsMore = false
    root.searchState = "typing"
    root._searchedQuery = ""
    session.cancel("search")
    session.cancel("artists")
    session.setLoading("searchMore", false)
  }

  // What is on screen, in one answer: `ListShape.plan()` returns the lists the filter left,
  // the segments the cursor walks, the walls among them, and the two switches that depend on
  // their shape. Read through a function, not a cached property, for the reason `onAir` and
  // `activeList` are: a `readonly property var` that reads a field inside a `var` keeps its
  // first value, and a panel whose plan is stale is a panel whose keys act on the previous
  // page.
  //
  // Every field is read here, in this file, rather than inside the module: QML captures a
  // binding's dependencies through the reads it makes, and these are the reads.
  function listPlan() {
    // The page's own state is the panel's, the lists are the session's, and the plan reads
    // both under the names it returns them by: nothing is translated on the way in.
    var state = session.state()
    state.view = root.view
    state.browseSlug = root.browseSlug
    state.openPlaylist = root.openPlaylist
    state.searchMode = root.searchMode
    state.artistScope = root.artistSearchScope
    state.searchState = root.searchState
    state.queryLength = root._queryLength
    state.extended = root.isExtended()
    state.columns = root.galleryColumns
    state.gridView = root.gridView
    state.browseLoading = session.loading("browse") || session.loading("favorites")
    state.artistTab = root.artistTab
    state.myMusicTab = root.myMusicTab
    state.personTab = root.personTab
    state.filter = root.filter
    // The recent queries and the recent people arrive with the status rather than from a
    // fetch, so they are not the store's to keep.
    state.history = root.history
    state.people = root.people
    return ListShape.plan(state)
  }

  // The list models a body draws. The plan answers what the page draws; the card has two
  // bodies and only one of them is on screen, so the hidden shape gets the empty answer.
  // Every model inside a `TrackList` reads this helper, which is why no repeater carries
  // a view guard of its own and the shape that is not showing builds no rows.
  function listsFor(list) {
    return ListShape.listsFor(root.listPlan(), list === root.activeList())
  }

  // The list the keyboard walks through: the plan's segments joined, so an index the cursor
  // holds and a row the panel draws are the same array's element.
  function cursorItems() {
    return root.listPlan().items
  }

  function cursorCount() {
    return root.listPlan().items.length
  }

  // Where the section's tracks start in the cursor's list: the playlists come first, in the
  // list view and above the tracks in the gallery alike, so one offset describes both.
  function browseCursorOffset() {
    return Math.max(0, ListShape.offsetOf(root.listPlan(), "tracks"))
  }

  // `step` walks the list a line at a time, `rows` walks a gallery a row at a time.
  // Only one of them is given: a gallery's row is not a line, and a line is not a card.
  function moveCursor(step, rows) {
    var planned = root.listPlan()
    var count = planned.items.length
    if (count === 0) return
    // Every other list is one column, where a row and a line are the same thing.
    var byRow = (rows || 0) !== 0 && planned.gallery
    if ((rows || 0) !== 0 && !byRow) step = rows
    var next
    if (byRow) {
      // With nothing picked yet, the first j or k starts where the list is already
      // scrolled: the same honest starting point a flat step uses.
      next = GalleryWalk.step(planned.bands,
        root.cursor < 0 ? root.firstVisibleIndex() : root.cursor, 0, rows)
    } else {
      next = root.cursor < 0
        ? root.firstVisibleIndex() + (step > 0 ? 0 : -1)
        : root.cursor + step
    }
    root.cursor = Math.max(0, Math.min(count - 1, next))
    root.revealCursor()
    // The last row of a search is the other way to the end: the viewport may already
    // be pinned there, so no `contentY` change would ask for the next page.
    if (root.cursor >= count - 1) {
      var list = root.activeList()
      if (list && typeof list.maybeLoadMore === "function") Qt.callLater(list.maybeLoadMore)
    }
    // Again once the layout has settled: the list's height is still changing while
    // the panel opens, and a scroll computed against the old height lands short.
    Qt.callLater(root.revealCursor)
  }

  // Which repeater draws the row of a segment. The plan names a scope and a kind — the
  // thing a row holds and where it came from — and the ids below are this file's business:
  // a test of the plan never has to know one, and a repeater that moves inside `TrackList`
  // changes this table and nothing else.
  function repeaterForSlot(planned, slot) {
    var list = root.activeList()
    // The four track bands are the scroller's own model, not a repeater: they have no
    // delegate to hand out, and the reveal finds them by index instead.
    if (root.virtualTrack(slot.kind)) return null
    if (slot.scope === "playlist") return null
    if (slot.scope === "queue") return null
    if (slot.scope === "person") {
      return root.gridView ? list.browseGrid : list.browsePlaylistRows
    }
    if (slot.scope === "friends") {
      // The two walls of the friends page answer for themselves: one of them can be a wall
      // of cards while the other is a row of one.
      if (slot.kind === "friends") return planned.friendsGallery ? list.friendsGrid : list.friendRepeater
      return planned.recentGallery ? list.recentGrid : list.recentPeopleRepeater
    }
    if (slot.scope === "radio") return list.stationRepeater
    if (slot.scope === "section") {
      return root.gridView ? list.browseGrid : list.browsePlaylistRows
    }
    if (slot.scope === "search") {
      if (slot.kind === "playlists") return root.gridView ? list.searchGrid : list.searchPlaylistRows
      if (slot.kind === "artists") return root.gridView ? list.searchArtistGrid : list.searchArtistRows
      if (slot.kind === "history") return list.historyRepeater
      return list.suggestionRepeater
    }
    return null
  }

  // The four bands a page hands to the scroller as its model. They are the only rows
  // the card does not build whole, so they are also the only ones whose reveal is an
  // index into that model.
  function virtualTrack(kind) {
    return ListShape.isTrackKind(kind)
  }

  // The delegate item the cursor sits on, so the list can be scrolled to it: rows
  // are not a fixed height, and arithmetic on an index would drift. Separate from the
  // cursor so that the panel can also ask about rows the cursor is not on.
  //
  // Which segment an index falls in is the plan's answer, so a section's playlist index can
  // no longer come back as a track row — the mismatch that once scrolled the reveal to the
  // far end of the list and left the highlighted row above the viewport.
  function rowAt(index) {
    var planned = root.listPlan()
    var slot = ListShape.slotAt(planned, index)
    if (slot === null) return null
    var repeater = root.repeaterForSlot(planned, slot)
    return repeater ? repeater.itemAt(slot.index) : null
  }

  // The first row of the cursor's list that is inside the viewport: where the eye
  // already is, and the honest place to start from.
  function firstVisibleIndex() {
    var list = root.activeList()
    // The page's rows are the scroller's model; the bands above them are the header and
    // still have a delegate each. Walk the header first, then let the model answer: the
    // first visible row of a thousand-track band is arithmetic, not a scan.
    var track = ListShape.trackSegment(root.listPlan())
    var start = track ? track.offset : -1
    var end = start >= 0 ? start : root.cursorCount()
    for (var i = 0; i < end; i++) {
      var row = root.rowAt(i)
      if (row && row.mapToItem(list.contentRoot, 0, 0).y + row.height > list.contentY) return i
    }
    return start >= 0 ? start + list.firstVisibleTrack() : 0
  }

  // The row of a model index, in the scroller that owns that model, or nothing when the
  // row is a header band drawn by its own repeater.
  function revealIndex(index) {
    var planned = root.listPlan()
    var slot = ListShape.slotAt(planned, index)
    if (slot === null) return
    if (root.virtualTrack(slot.kind)) {
      root.activeList().revealTrack(slot.index)
      return
    }
    root.revealRow(root.rowAt(index))
  }

  function revealCursor() {
    root.revealIndex(root.cursor)
    // Again once the layout has settled: the list's height is still changing while
    // the panel opens, and a scroll computed against the old height lands short.
    Qt.callLater(root.revealCursor)
  }

  // The queue that is playing can be far below the fold: the list is scrolled to it when
  // the queue comes into view and when the track changes, and never between those,
  // because a list that moves while it is being read is exactly what a list that drew
  // every row was meant to avoid.
  function revealPlayingRow() {
    if (root.view !== "queue" || !root.hasTrack) return
    var key = root.trackValue("key", "")
    if (key === "") return
    var items = root.cursorItems()
    for (var i = 0; i < items.length; i++) {
      if (items[i] && String(items[i].key) === key) {
        root.revealIndex(i)
        Qt.callLater(root.revealIndex, i)
        return
      }
    }
  }

  function revealRow(row) {
    if (!row) return
    var list = root.activeList()
    // A row's own `y` is the y its parent block gave it, not a position in the
    // content: a card sits in a grid, the grid in a column, and the column under the
    // section chips. Mapping the row into the content item is what contentY counts
    // in; using the raw y landed the reveal short by every block above the row, which
    // is why the last card of a gallery kept its caption below the bottom edge.
    var top = row.mapToItem(list.contentRoot, 0, 0).y
    if (root.listPlan().gallery) {
      // A gallery puts the cursor's row on the row boundary the viewport ends with,
      // not at the nearest edge of it: the viewport is a whole number of rows tall,
      // and the content above the grid is what those rows start after. Scrolling just
      // far enough instead cut the row above the cursor in half, which is what the
      // gallery kept showing.
      var rowsAbove = list.galleryRowOffset
      list.scrollTo(top - rowsAbove)
      return
    }
    var margin = Style.space(6)
    var bottom = top + row.height
    // The reveal compares what the eye sees: `contentY` counts from the first row, and
    // the header above it is at negative y, so the row's screen y is its mapped
    // position minus the scroll.
    var screenTop = top - list.contentY
    var target = list.contentY
    if (screenTop < margin) target = top - margin
    else if (screenTop + row.height + margin > list.viewHeight)
      target = bottom + margin - list.viewHeight
    list.scrollTo(target)
  }

  // What a row means, as a table: the plan names the list and the intent, and each entry
  // below is one call. There is no branch here on which page is open — that answer is the
  // plan's, and a list it does not know cannot be drawn.
  readonly property var rowActions: ({
    playQueue: function(action) { root.playQueueAt(action.index) },
    playPlaylist: function(action) { root.playPlaylistTrack(action.index) },
    playSection: function(action) { root.playBrowseTrack(action.index) },
    playSearch: function(action) { root.playSearchResult(action.index) },
    openPlaylist: function(action) { root.openPlaylistView(action.item) },
    openPerson: function(action) { root.openPerson(String(action.item.id)) },
    openArtist: function(action) {
      root.openArtist(String(action.item.id), String(action.item.name || ""))
    },
    playStation: function(action) { root.playStation(action.item) },
    query: function(action) { root.searchSuggestion(action.text) }
  })

  // One row, one action, whichever road got here: a click names the list it drew and the
  // index it drew it at, Enter names the segment the cursor is in. Both end here, so a
  // click and Enter cannot mean two different tracks.
  function rowAction(list, drawnIndex) {
    return root.runRowAction(ListShape.actionAt(root.listPlan(), list, drawnIndex))
  }

  function runRowAction(action) {
    if (!action) return false
    var run = root.rowActions[action.kind]
    if (!run) return false
    run(action)
    return true
  }

  // Enter: play what the cursor points at. Returns false when there is nothing to
  // activate, which is when Enter keeps its old meaning.
  //
  // The segment knows the list it was cut from and its own index inside it, and that index
  // counts the drawn rows — the same thing a delegate holds. `actionAt` turns it into the
  // position the command reads, which is not the same number once a filter is on.
  function activateCursor() {
    var planned = root.listPlan()
    if (planned.items.length === 0) return false
    var index = root.cursor < 0 ? 0 : Math.min(root.cursor, planned.items.length - 1)
    var slot = ListShape.slotAt(planned, index)
    if (slot === null) return false
    return root.runRowAction(ListShape.actionAt(planned, slot.list, slot.index))
  }

  // Any command that can start a track opens a short watch window: the widget
  // then polls four times a second instead of once, because a download lasts
  // about three seconds and the first poll at one second would land near its end.
  function watchForTrack() {
    root._watching = true
    watchTimer.restart()
    root.refresh()
  }

  // Where the queue in the player came from, asked before a command replaces it. The
  // daemon reports the place with the queue (`source`), so a cell, a card or a station can
  // answer «you are already there» instead of rebuilding what is playing. Playback has to
  // still be going for that answer: a queue that ended or was stopped is a queue to start
  // again, and a pause is a pause, not an invitation to begin a hundred tracks over.
  function playingFrom(kind, id) {
    if (String(id) === "") return false
    if (String(kind) === "radio") {
      return root.onAir() && String(root.radioValue("id", 0)) === String(id)
    }
    if (!(root.playing || root.paused || root.loading)) return false
    var source = root.status.source || ({})
    return String(source.kind || "") === String(kind) && String(source.id || "") === String(id)
  }

  // A section cell in the queue's bar is a way into that section's list, not a request to
  // start it. Both cells used to build the queue from the section's first track, so the
  // hand that pressed «Обновления» to see what is new in it began playing it instead of
  // showing it, and the list it opened was the queue rather than the section. The cell is
  // about the list; playing the whole section is still one click on its «Играть» header.
  function openSection(slug) {
    if (String(slug) === "") return
    root.cursor = -1
    // The section is what the click asked for, so the playlist goes: it would keep the card
    // and the cell would look like it had done nothing.
    if (root.openPlaylist !== null) root.closePlaylistView()
    root.view = "browse"
    root.browseSource(slug)
    root.focusList()
  }

  // A click on a track queues the list it belongs to, and the queue has to BE that list:
  // the same rows, in the same order, with the clicked row where the click landed. The
  // click used to travel as VK keys and come back through `audio.getById`, which is a
  // second answer rather than the one on screen: a track VK no longer serves quietly left
  // the queue (one of a hundred here), every row after it shifted by one — so the queue
  // and the list disagreed about which row was which — and past a hundred keys the tail
  // was cut off. The widget already holds the list, so it sends it whole: no call, no
  // second answer, order and content untouched. `kind` and `id` name the place it came
  // from, which is what `playingFrom` reads.
  function playList(tracks, index, kind, id, title) {
    if (!tracks || tracks.length === 0) return
    if (!(index >= 0)) return
    api.request("play_tracks", {
      tracks: tracks,
      index: index,
      kind: String(kind || ""),
      id: String(id || ""),
      title: String(title || "")
    }, function() { root.watchForTrack() })
  }

  // What the list is showing, and what it is doing: the header is the one place
  // that says both, so the list itself never has to claim anything false.
  // What the sticky row above the list says, and what its right button does: one
  // place per view instead of one header per list.
  function listHeading() {
    // A playlist that is open owns the heading, whichever view it was opened from.
    if (root.openPlaylist !== null) {
      if (session.loading("playlist")) return root.openPlaylistTitle + root.t(" · загрузка…")
      var held = root.playlistTracks.length
      if (held === 0) return root.openPlaylistTitle + root.t(" · пусто")
      var span = I18n.tracksSpan(root.language, root.playlistTracks)
      return root.openPlaylistTitle + " · " + held + " "
        + I18n.plural(root.language, held, root.t("трек"), root.t("трека"), root.t("треков")) + (span === "" ? "" : " · " + span)
    }
    if (root.view === "queue") {
      if (root.queue.length === 0) return ""
      var summary = I18n.summary(root.language, root.upcoming, root.t("трек"), root.t("трека"), root.t("треков"))
      return summary === "" ? root.t("Дальше в очереди") : root.t("Дальше в очереди · ") + summary
    }
    var base = ""
    if (root.view === "browse") base = root.browseHeader
    else if (root.view === "search") base = root.searchHeaderVisible ? root.searchHeader : ""
    if (root.filterActive()) {
      return (base === "" ? "" : base + " · ") + root.t("фильтр: ") + root.filter.trim()
    }
    return base
  }

  // What can be done with the list on screen, as a key rather than a sentence: the cell's
  // label and the cell's click are one decision, and telling them apart by comparing
  // translated strings was one language away from doing the wrong thing.
  function listActionKey() {
    if (root.view === "browse" && root.openPlaylist !== null) return "play"
    if (root.view === "queue" && root.queue.length > 0) return "clearQueue"
    // The recent queries are a list too, and it has exactly one thing to do with them.
    if (root.view === "search" && root.openPlaylist === null && root.tracksSearch()
        && root._queryLength < 2 && root.history.length > 0) return "clearHistory"
    return ""
  }

  function listAction() {
    var key = root.listActionKey()
    if (key === "play") return root.t("Играть")
    if (key === "clearQueue" || key === "clearHistory") return root.t("Очистить")
    return ""
  }

  function runListAction() {
    var key = root.listActionKey()
    if (key === "play") root.playPlaylistTrack(0)
    else if (key === "clearQueue") root.clearQueue()
    else if (key === "clearHistory") root.clearHistory()
  }

  // The list empties now and the daemon forgets it a moment later: a cell that waits for a
  // round trip before doing anything reads as a dead button. `status` is the document the
  // history is read from, so the empty answer is put there — mutating the object cannot
  // wake the binding that reads it.
  function clearHistory() {
    var doc = JSON.parse(JSON.stringify(root.status || ({})))
    doc.history = []
    root.status = doc
    api.request("history_clear", {}, function(answer) {
      if (answer && answer.ok && answer.data) root.status = answer.data
    })
  }

  // What the artist's page holds, in the line under its name: the records and the tracks
  // the page knows of. It counts the tracks on screen, so «Все треки» grows it; the bar's
  // own line names only the band the tab has up, which is why this line says both.
  readonly property string artistCounts: {
    if (!root.artist) return ""
    var records = root.playlists.length
    var albums = records === 0 ? "" : records + " "
      + I18n.plural(root.language, records, root.t("альбом"), root.t("альбома"), root.t("альбомов"))
    var rows = root.tracks.length
    var tracks = rows === 0 ? "" : rows + " "
      + I18n.plural(root.language, rows, root.t("трек"), root.t("трека"), root.t("треков"))
    if (albums !== "" && tracks !== "") return albums + " · " + tracks
    return albums !== "" ? albums : tracks
  }

  readonly property string browseHeader: {
    if (root.browseSlug === "") return ""
    if (root.browseSlug === "person") {
      if (session.loading("person")) return root.t("Открываю…")
      var mine = root.personPlaylists.length
      if (!root.person) return root.t("Человек не найден")
      // Both bands, because both are on the page now: the audio behind «Ещё» is
      // thousands of tracks long, and a header counting only playlists would keep
      // saying «73 плейлиста» over a page that holds more than that.
      var audio = root.personTracksTotal
      return String(root.person.name || root.t("Человек"))
        + (mine === 0 ? root.t(" · пусто") : " · " + mine + " " + I18n.plural(root.language, mine, root.t("плейлист"), root.t("плейлиста"), root.t("плейлистов")))
        + (audio === 0 ? "" : " · " + audio + " " + I18n.plural(root.language, audio, root.t("трек"), root.t("трека"), root.t("треков")))
    }
    if (root.browseSlug === "artist") {
      if (session.loading("artist")) return root.t("Открываю…")
      if (!root.artist) return root.t("Исполнитель не найден")
      var name = String(root.artist.name || root.t("Исполнитель"))
      var records = root.playlists.length
      // The bar names the tab that is on screen: the popular thirty, then the whole list
      // once «Все треки» has been asked for; the records count belongs to the other tab.
      if (root.artistTab === "tracks") {
        if (root.tracks.length === 0) return name + root.t(" · пусто")
        return name + " · " + I18n.summary(root.language, root.tracks,
          root.t("трек"), root.t("трека"), root.t("треков"))
      }
      return name + (records === 0 ? root.t(" · пусто") : " · " + records + " "
        + I18n.plural(root.language, records,
          root.t("альбом"), root.t("альбома"), root.t("альбомов")))
    }
    if (root.browseSlug === "friends") {
      if (session.loading("friends")) return root.t("Друзья · загрузка…")
      var count = root.friends.length
      return root.t("Друзья · ") + count + " " + I18n.plural(root.language, count, root.t("человек"), root.t("человека"), root.t("человек"))
    }
    if (root.browseSlug === "radiostations") {
      if (session.loading("browse")) return root.t("Радио · загрузка…")
      var stations = root.stations.length
      return root.t("Радио · ") + (stations === 0
        ? root.t("пусто")
        : stations + " " + I18n.plural(root.language, stations, root.t("станция"), root.t("станции"), root.t("станций")))
    }
    var title = root.browseTitle !== "" ? root.browseTitle : (root.sectionTitle(root.browseSlug) || root.t("Раздел"))
    if (session.loading("browse") || session.loading("favorites")) return title + root.t(" · загрузка…")
    // «Моя музыка»'s two bands, each with its own count: the playlists tab must not
    // report the hundred tracks the other tab holds.
    if (root.browseSlug === "all" && root.myMusicTab === "playlists") {
      var mine = root.playlists.length
      return title + (mine === 0 ? root.t(" · пусто") : " · " + mine + " "
        + I18n.plural(root.language, mine, root.t("плейлист"), root.t("плейлиста"), root.t("плейлистов")))
    }
    var tracks = root.tracks.length
    var lists = root.playlists.length
    if (tracks === 0 && lists === 0) return title + root.t(" · пусто")
    if (tracks === 0) {
      return title + " · " + lists + " " + I18n.plural(root.language, lists, root.t("плейлист"), root.t("плейлиста"), root.t("плейлистов"))
    }
    return title + " · " + I18n.summary(root.language, root.tracks, root.t("трек"), root.t("трека"), root.t("треков"))
  }

  // The sections come as opaque ids with a friendly slug inside the url. The
  // backend accepts either, and the url is what lets the UI label them.
  // The section's own name, known from the section list before its page arrives:
  // root.t("Раздел · загрузка…") tells the user nothing about what is loading.
  // A section that is chosen but has nothing in it is a list nobody loaded. The widget's
  // state is cleared by a plugin reload or an account change while the choice of section
  // survives, and what is left is a page that says «пусто», a stray «Ещё» and a bar in which
  // every section looks empty. Opening the popup asks for it again.
  function reloadEmptySection() {
    if (root.view !== "browse") return
    var slug = root.browseSlug
    // «Избранное» is empty for as long as nothing is saved, and asking again cannot change
    // that: a saved list arrives with its own fetch, not with a section page.
    if (slug === "" || slug === "favorites" || slug === "friends" || slug === "person"
        || slug === "playlist" || slug === "artist") return
    if (root.tracks.length > 0 || root.playlists.length > 0) return
    if (session.emptySectionTries >= 3) return
    session.emptySectionTries = session.emptySectionTries + 1
    root.browseSource(slug, true)
  }

  // VK's section titles come in Russian: the slugs are stable, so the name shown is
  // translated by slug and VK's own title is only the fallback.
  function sectionName(slug) {
    var known = {
      general: "Главная",
      all: "Моя музыка",
      explore: "Обзор",
      radiostations: "Радио",
      updates: "Обновления",
      favorites: "Избранное"
    }
    var key = known[slug]
    return key ? root.t(key) : ""
  }

  function sectionTitle(slug) {
    var translated = root.sectionName(slug)
    if (translated !== "") return translated
    for (var i = 0; i < root.sources.length; i++) {
      if (root.sourceSlug(root.sources[i]) === slug) return String(root.sources[i].title || "")
    }
    return ""
  }

  function sourceSlug(section) {
    if (!section) return ""
    var match = String(section.url || "").match(/section=([a-z]+)/)
    return match ? match[1] : String(section.id || "")
  }

  // Browsing: a catalog section page by page, or the live stations.
  function browseSource(slug, force) {
    root.clearFilterQuiet()
    if (!slug || (root.browseSlug === slug && force !== true)) return
    root.cursor = -1
    // A section is a way in of its own: the person whose page we were on is behind us now,
    // and a page nobody is looking at must not keep the sections off the bar.
    root.person = null
    session.put("personPlaylists", [])
    root.personTracksMore = false
    root.personTracksTotal = 0
    if (force !== true) session.emptySectionTries = 0
    root.browseSlug = slug
    session.put("tracks", [])
    session.put("playlists", [])
    root.browseNext = ""
    root.browseTitle = ""
    // One guard for the page: a section, a person and an opened playlist answer into
    // different lists but cancel one another, because the user has moved on to another page.
    var token = session.begin("browse")
    if (slug === "favorites") {
      // Not a section, and not answered into `adoptSection`: the saved playlists come from
      // their own call, under a guard of their own.
      session.accept(token)
      root.loadFavorites()
      return
    }
    if (slug === "radiostations") {
      if (root.stations.length > 0) {
        session.accept(token)
        return
      }
      api.request("radio", {}, function(answer) {
        if (!session.accept(token)) return
        if (answer && answer.ok) root.stations = answer.data || []
      })
      return
    }
    api.request("section", { id: slug }, function(answer) {
      if (!session.accept(token)) return
      if (answer && answer.ok) root.adoptSection(answer.data)
    })
  }

  function adoptSection(page) {
    if (!page) return
    if ((page.tracks || []).length > 0 || (page.playlists || []).length > 0) {
      session.emptySectionTries = 0
    }
    root.browseTitle = root.sectionTitle(root.browseSlug) || String(page.title || "")
    session.put("tracks", page.tracks || [])
    session.put("playlists", page.playlists || [])
    root.browseNext = String(page.next || "")
  }

  // «Моя музыка» is ordered by when a track was liked, newest first, and a like changes
  // that list twice: the track belongs at the top of it, and an unlike takes it out of it.
  // A repainted heart cannot show either, so the section is asked again in place — the rows
  // that arrive are VK's own, including the copy a like is stored under. Asked even while
  // another tab is open: coming back to a section that is already loaded fetches nothing,
  // so a like made from the queue would otherwise leave the stale order on that page. A
  // switch to another page cancels the answer like any other fetch.
  function refreshMyMusic() {
    if (root.browseSlug !== "all" || root.openPlaylist !== null) return
    var token = session.begin("browse")
    api.request("section", { id: "all" }, function(answer) {
      if (!session.accept(token)) return
      if (!answer || !answer.ok) return
      root.adoptSection(answer.data)
      // The list just got shorter (an unlike) or was reordered under the cursor: a
      // cursor past the end would point at no row and swallow the next key.
      if (root.cursor >= root.tracks.length) root.cursor = root.tracks.length - 1
    })
  }

  // «Ещё»: the sections are paged by a cursor, the tracks are appended to the
  // list the user is already looking at.
  function browseMore() {
    if (root.browseNext === "" || session.loading("browseMore")) return
    var slug = root.browseSlug
    var cursor = root.browseNext
    // The same page guard, a flag of its own: «Ещё» appends to what is on screen and must
    // not be cancelled by the page it belongs to.
    var token = session.begin("browse", "browseMore")
    api.request("section", { id: slug, startFrom: cursor }, function(answer) {
      if (!session.accept(token)) return
      if (!answer || !answer.ok) return
      var page = answer.data || {}
      session.append("tracks", page.tracks || [])
      session.append("playlists", page.playlists || [])
      root.browseNext = String(page.next || "")
    })
  }

  function playBrowseTrack(index) {
    // The section page is the list; the queue becomes that page, in its own order. An
    // artist page is the same list with a different place behind it, so a playlist of the
    // popular tracks still knows where it came from. A person's tracks tab is their audio
    // and nothing else, and the queue starts from there.
    if (root.browseSlug === "artist" && root.artist) {
      root.playList(root.tracks, index, "artist", String(root.artist.id || ""),
        root.browseTitle !== "" ? root.browseTitle : root.t("Исполнитель"))
      return
    }
    if (root.browseSlug === "person" && root.person) {
      root.playList(root.tracks, index, "person", String(root.person.id || ""),
        root.browseTitle !== "" ? root.browseTitle : root.t("Человек"))
      return
    }
    root.playList(root.tracks, index, "section", root.browseSlug,
      root.browseTitle !== "" ? root.browseTitle : root.t("Обзор"))
  }

  function playStation(station) {
    if (!station || !station.id) return
    // A station is one stream: pressing the one that is on air would fetch it again,
    // from the beginning, for nothing.
    if (root.playingFrom("radio", station.id)) return
    api.request("play_radio", { id: Number(station.id) }, function() { root.watchForTrack() })
  }

  function playlistPlace(playlist) {
    if (!playlist) return ""
    return String(playlist.owner_id) + "_" + String(playlist.playlist_id)
  }

  readonly property string openPlaylistTitle: root.openPlaylist
    ? String(root.openPlaylist.title || root.t("Плейлист"))
    : ""

  // Opening a playlist is not the same as playing it: the tracks are fetched and
  // shown, and the click that plays one of them builds the queue from exactly
  // this list.
  function openPlaylistView(item) {
    root.clearFilterQuiet()
    root.focusList()
    if (!item) return
    var owner = Number(item.owner_id || 0)
    var list = Number(item.playlist_id || 0)
    // VK's own playlists carry a negative id — «Для вас» is owner 681411438, playlist -21 — and
    // a `list > 0` here dropped exactly those clicks: the card under the pointer, nothing
    // happening. Only zero is no playlist at all.
    if (!(owner !== 0 && list !== 0)) return
    var token = session.begin("browse", "playlist")
    root.cursor = -1
    root.playlistBackView = root.view
    root.playlistBack = root.browseSlug
    root.openPlaylist = item
    session.put("playlistTracks", [])
    root.browseSlug = "playlist"
    api.request("playlist_tracks", {
      ownerId: owner,
      playlistId: list,
      accessKey: String(item.access_key || ""),
      title: String(item.title || "")
    }, function(answer) {
      if (!session.accept(token)) return
      if (answer && answer.ok && answer.data) {
        session.put("playlistTracks", answer.data.tracks || [])
      } else {
      }
    })
  }

  // A playlist open in the list keeps its heart on the bar too: the list may have been
  // opened from a search result whose card is no longer on screen.
  readonly property bool openPlaylistFollowable: root.openPlaylist !== null
    && (root.openPlaylist.can_follow === true || root.openPlaylist.is_following === true)

  function closePlaylistView() {
    root.focusList()
    root.cursor = -1
    root.clearBrowseLoading()
    root.openPlaylist = null
    session.put("playlistTracks", [])
    root.view = root.playlistBackView !== "" ? root.playlistBackView : "browse"
    root.browseSlug = root.playlistBack !== "" ? root.playlistBack : "explore"
  }

  function playPlaylistTrack(index) {
    // «Играть» in the header is the same call with index 0: it says start from the top, so
    // it stays a command rather than a no-op when the playlist is already playing.
    root.playList(root.playlistTracks, index, "playlist", root.playlistPlace(root.openPlaylist),
      root.openPlaylistTitle)
  }

  function setPlaylistView(mode) {
    root.setPreference("playlistView", mode)
  }

  // The friends are fetched once and kept: the list barely changes and the panel is
  // opened far more often than it changes.
  function loadFriends() {
    if (root.friends.length > 0) return
    var token = session.begin("friends")
    api.request("friends", {}, function(answer) {
      if (!session.accept(token)) return
      root.friends = (answer && answer.ok && answer.data) ? answer.data : []
    })
  }

  // «Избранное»: the playlists saved to my music. It is a page of the browse view, but its
  // source is not a catalog section — VK keeps the saved lists in `audio.getPlaylists` on my
  // own id, and nothing in the catalog has a playlists block — so it fetches its own list
  // and has its own chip beside «Люди».
  function browseFavorites() {
    root.clearFilterQuiet()
    root.cursor = -1
    root.focusList()
    root.clearBrowseLoading()
    root.person = null
    session.put("personPlaylists", [])
    root.personTracksMore = false
    root.personTracksTotal = 0
    root.browseSlug = "favorites"
    root.browseTitle = root.t("Избранное")
    session.put("tracks", [])
    session.put("playlists", [])
    root.browseNext = ""
    root.loadFavorites()
  }

  function loadFavorites() {
    var token = session.begin("favorites")
    api.request("my_playlists", {}, function(answer) {
      if (!session.accept(token)) return
      if (!answer || !answer.ok) return
      var page = answer.data || {}
      session.put("playlists", page.playlists || [])
    })
  }

  function browseFriends() {
    root.clearFilterQuiet()
    root.cursor = -1
    root.focusList()
    root.clearBrowseLoading()
    // Everything a person's page left behind goes, but by clearing it here rather than
    // by calling closePerson: that function returns to this list, and two functions
    // that call each other are a loop, not a pair.
    root.person = null
    session.put("personPlaylists", [])
    root.personTracksMore = false
    root.personTracksTotal = 0
    root.browseSlug = "friends"
    root.browseTitle = root.t("Друзья")
    session.put("tracks", [])
    session.put("playlists", [])
    root.browseNext = ""
    root.loadFriends()
  }

  function openPerson(reference) {
    root.clearFilterQuiet()
    root.focusList()
    var text = String(reference || "").trim()
    if (text === "") return
    root.cursor = -1
    var token = session.begin("browse", "person")
    root.person = null
    session.put("personPlaylists", [])
    root.personTracksMore = false
    root.personTracksTotal = 0
    root.personTab = "playlists"
    // The previous person's playlists must not linger under the new name.
    session.put("playlists", [])
    root.browseSlug = "person"
    session.put("tracks", [])
    root.browseNext = ""
    root.browseTitle = root.t("Человек")
    api.request("person", { query: text }, function(answer) {
      if (!session.accept(token)) return
      if (answer && answer.ok && answer.data) {
        root.person = answer.data.person || null
        // The same answer feeds the gallery and the rows: one place decides what a
        // person's page shows. Each list keeps its own arrival ranks, so «Порядок VK»
        // returns each of them to the order it came in, not to the other one's sort.
        session.put("personPlaylists", answer.data.playlists || [])
        session.put("playlists", answer.data.playlists || [])
        session.put("tracks", answer.data.tracks || [])
        root.personTracksTotal = Number(answer.data.tracks_total || 0)
        root.personTracksMore = answer.data.tracks_more === true
        root.browseTitle = root.person ? String(root.person.name || root.t("Человек")) : root.t("Человек")
      } else {
      }
    })
  }

  // The next page of a person's own audio, for «Ещё» and for the list's own reaching
  // of its end. The page is appended, so the cursor and the scroll stay where they are;
  // opening another person begins a new «browse» token and a late page is dropped.
  function loadPersonTracks() {
    if (!root.person || String(root.person.id || "") === "") return
    if (session.loading("personTracksMore")) return
    var token = session.begin("browse", "personTracksMore")
    api.request("person_tracks", {
      personId: Number(root.person.id || 0),
      // The raw list, not the filtered one the plan draws: the offset counts the
      // person's tracks, not the rows a filter happened to leave on screen.
      offset: root.tracks.length
    }, function(answer) {
      if (!session.accept(token)) return
      if (!answer || !answer.ok || !answer.data) return
      session.append("tracks", answer.data.tracks || [])
      root.personTracksTotal = Number(answer.data.total || 0)
      root.personTracksMore = answer.data.more === true
    })
  }

  function openPersonFromField() {
    root.openPerson(root.personQuery)
  }

  function closePerson() {
    root.cursor = -1
    root.person = null
    session.put("personPlaylists", [])
    root.personTracksMore = false
    root.personTracksTotal = 0
    root.personTab = "playlists"
    // Back to the people the page was opened from. Leaving the slug on «person» with
    // nobody in it is what made the header say «Человек не найден» after a step back
    // instead of showing the list again — the page's own «Назад» button had the same
    // hole.
    session.put("playlists", [])
    session.put("tracks", [])
    root.browseNext = ""
    root.browseSlug = "friends"
    root.browseTitle = root.t("Друзья")
    root.loadFriends()
    root.focusList()
  }

  // One artist's page: the card, the popular thirty and the records. `id` comes from a
  // search card or from the artist links under the player; a name alone (a legacy track
  // with no artist ids) falls back to the search, which is what the links did before.
  function openArtist(id, name) {
    var artistId = String(id === undefined || id === null ? "" : id).trim()
    if (artistId === "") {
      root.searchArtist(name)
      return
    }
    root.clearFilterQuiet()
    // A playlist that was opened draws its tracks in every tab, so the artist page would
    // open behind the very list the link was clicked in: the click would answer with the
    // tracks already on screen. The playlist goes first, the way it does for a search, and
    // the artist page then opens on the tab the playlist left — the page «Назад» walks
    // back through.
    if (root.openPlaylist !== null) root.closePlaylistView()
    root.cursor = -1
    root.artistBackView = root.view
    root.artistBackSlug = root.view === "browse" ? root.browseSlug : ""
    root.artist = null
    root.artistAllTracks = false
    root.artistTracksMore = false
    root.artistTracksTotal = 0
    root.artistTab = "tracks"
    session.put("playlists", [])
    session.put("tracks", [])
    root.browseNext = ""
    root.browseSlug = "artist"
    root.browseTitle = name === undefined || String(name) === ""
      ? root.t("Исполнитель") : String(name)
    root.view = "browse"
    var token = session.begin("browse", "artist")
    api.request("artist", { id: artistId }, function(answer) {
      if (!session.accept(token)) return
      if (answer && answer.ok && answer.data) {
        root.artist = answer.data.artist || null
        session.put("playlists", answer.data.playlists || [])
        session.put("tracks", answer.data.tracks || [])
        root.browseTitle = root.artist
          ? String(root.artist.name || root.t("Исполнитель"))
          : root.t("Исполнитель не найден")
      } else {
        root.artist = null
        root.browseTitle = root.t("Исполнитель не найден")
      }
    })
    root.focusList()
  }

  // The artist page's tabs. One band is on screen at a time, and the plan draws only that
  // one, so the cursor moves off the band that just left rather than onto a row that is
  // no longer drawn. The scroll follows through `pageKey`, which carries the tab.
  function setArtistTab(tab) {
    var next = tab === "albums" ? "albums" : "tracks"
    if (root.artistTab === next) return
    root.artistTab = next
    root.cursor = -1
  }

  // «Моя музыка»'s two bands, by the same rule: the plan draws one, so the cursor leaves
  // the band that just went out of sight, and `pageKey` carries the choice to the scroll.
  // The counts need no request — an artist page fetches per tab, a section arrives with
  // both of its arrays.
  function setMyMusicTab(tab) {
    var next = tab === "playlists" ? "playlists" : "tracks"
    if (root.myMusicTab === next) return
    root.myMusicTab = next
    root.cursor = -1
  }

  // A person's two bands, by the same rule as «Моя музыка»'s: the tab that leaves the
  // screen takes the cursor with it, and `pageKey` resets the scroll for the one that
  // arrives. Both arrays came with the person, so a switch asks VK for nothing.
  function setPersonTab(tab) {
    var next = tab === "playlists" ? "playlists" : "tracks"
    if (root.personTab === next) return
    root.personTab = next
    root.cursor = -1
  }

  // A band's name with what it holds: «Плейлисты · 3», «Треки · 101». The tracks count
  // is VK's total for the person, not the rows fetched so far — the same number the tab
  // stands for while «Ещё» grows the list.
  function personTabLabel(tab) {
    var name = root.t(tab === "playlists" ? "Плейлисты" : "Треки")
    var count = tab === "playlists"
      ? root.personPlaylists.length
      : root.personTracksTotal
    return count > 0 ? name + " · " + count : name
  }

  // A band's name with what it holds, when it holds anything: «Плейлисты · 3». A count of
  // zero is left off rather than printed, because while the section is on its way there is
  // nothing to count yet and a made-up number is worse than none.
  function myMusicTabLabel(tab) {
    var name = root.t(tab === "playlists" ? "Плейлисты" : "Треки")
    var list = tab === "playlists" ? root.playlists : root.tracks
    var count = list ? list.length : 0
    return count > 0 ? name + " · " + count : name
  }

  // «Все треки» and the «Ещё» under the list: the track band opens on the popular
  // thirty, and each press asks for the page after the rows already on screen — offset
  // zero would replace the whole list with its first page and never grow past it.
  // `total` is what `audio.getAudiosByArtist` reports, so «Ещё» knows it has something
  // to fetch without an empty round trip.
  function loadArtistTracks() {
    if (!root.artist || String(root.artist.id || "") === "") return
    if (session.loading("artistTracks")) return
    var token = session.begin("browse", "artistTracks")
    api.request("artist_tracks", { artistId: String(root.artist.id), offset: root.tracks.length },
      function(answer) {
        if (!session.accept(token)) return
        if (!answer || !answer.ok || !answer.data) return
        var page = answer.data.tracks || []
        session.append("tracks", page)
        root.artistTracksTotal = Number(answer.data.total || 0)
        root.artistTracksMore = answer.data.more === true
        root.artistAllTracks = true
      })
  }

  function closeArtist() {
    root.cursor = -1
    var backView = root.artistBackView
    var backSlug = root.artistBackSlug
    root.artist = null
    root.artistAllTracks = false
    root.artistTracksMore = false
    root.artistTracksTotal = 0
    root.artistTab = "tracks"
    root.artistBackView = ""
    root.artistBackSlug = ""
    session.put("playlists", [])
    session.put("tracks", [])
    root.browseNext = ""
    // A search is still in the field with its results, so the cheapest way back is the
    // tab it was in. A section is asked for again: the rows are cheap, and carrying its
    // cursor across the artist page would put it on a row that moved.
    if (backView === "search") {
      root.browseSlug = backSlug !== "" && backSlug !== "artist" ? backSlug : "friends"
      root.browseTitle = ""
      root.view = "search"
      root.focusList()
      return
    }
    // Opened from the queue or another tab: that tab is still whole, and nothing about it
    // was touched by the artist page, so the step back is a switch, not a load.
    if (backView !== "browse") {
      if (backView !== "") root.view = backView
      if (root.browseSlug === "artist") {
        root.browseSlug = "friends"
        root.browseTitle = root.t("Друзья")
        root.loadFriends()
      }
      root.focusList()
      return
    }
    if (backSlug === "favorites") {
      root.scheduleBrowse("favorites")
    } else if (backSlug !== "" && backSlug !== "artist" && backSlug !== "friends") {
      root.scheduleBrowse(backSlug)
    } else {
      root.browseSlug = "friends"
      root.browseTitle = root.t("Друзья")
      root.loadFriends()
      root.focusList()
    }
  }

  function loadPlaylistSearch() {
    var text = root.query.trim()
    if (text.length < 2) {
      session.put("foundPlaylists", [])
      session.foundPlaylistsTotal = 0
      return
    }
    var token = session.begin("foundPlaylists")
    api.request("playlist_search", { query: text }, function(answer) {
      if (!session.accept(token)) return
      if (answer && answer.ok && answer.data) {
        session.put("foundPlaylists", answer.data.playlists || [])
        session.foundPlaylistsTotal = Number(answer.data.total || 0)
      } else {
        session.put("foundPlaylists", [])
        session.foundPlaylistsTotal = 0
      }
    })
  }

  function playSearchResult(index) {
    // The queue is the results the user is looking at, rather than whatever the same
    // query returns the second time.
    root.playList(root.results, index, "search", root.query.trim(),
      root.t("Поиск: ") + root.query.trim())
  }

  function playQueueAt(index) {
    api.request("jump", { index: index }, function() { root.watchForTrack() })
  }

  readonly property bool shuffled: root.status.shuffle === true
  readonly property string repeatMode: String(root.status.repeat || "off")
  // Repeat has three states and two faces: the queue repeating, and the one track.
  readonly property string repeatGlyph: root.repeatMode === "one" ? "󰑘" : "󰑖"

  function toggleShuffle() {
    api.request("shuffle", { enabled: !root.shuffled }, function() { root.refresh() })
  }

  function cycleRepeat() {
    var next = root.repeatMode === "off" ? "all" : (root.repeatMode === "all" ? "one" : "off")
    api.request("repeat", { mode: next }, function() { root.refresh() })
  }

  function removeCurrentTrack() {
    if (!root.hasTrack) return
    var index = Number(root.status.index)
    if (!(index >= 0)) return
    api.request("queue_remove", { index: index }, function() { root.watchForTrack() })
  }

  function clearQueue() {
    api.request("queue_clear", {}, function() { root.refresh() })
  }

  function togglePause() {
    api.request("pause", {}, function() { root.refresh() })
  }

  // The answer to a skip is the player's status after the switch, so the bar restarts on
  // the new track's zero in the same round trip the switch takes: waiting for the next
  // poll left the old track's elapsed time under the new track's title, which read as a
  // progress bar that never began again.
  function skipNext() {
    api.request("next", {}, function(answer) {
      if (answer && answer.ok) root.applyStatus(answer.data)
      root.watchForTrack()
    })
  }

  function skipPrevious() {
    api.request("previous", {}, function(answer) {
      if (answer && answer.ok) root.applyStatus(answer.data)
      root.watchForTrack()
    })
  }

  // ---------------------------------------------------------- accounts ---

  function loadAccounts() {
    api.request("accounts", {}, function(answer) {
      if (answer && answer.ok && answer.data) root.accounts = answer.data.accounts || []
    })
  }

  function accountById(id) {
    var wanted = String(id)
    for (var i = 0; i < root.accounts.length; i++) {
      if (root.accounts[i] && String(root.accounts[i].id) === wanted) return root.accounts[i]
    }
    return null
  }

  function accountName(account) {
    if (!account) return ""
    var name = String(account.name || "").trim()
    return name !== "" ? name : root.t("Аккаунт ") + String(account.id)
  }

  function removeAccountHint() {
    var account = root.accountById(root.pendingAccountRemove)
    var text = root.t("Удалить аккаунт") + " «" + root.accountName(account) + "»?"
    // Removing the active account is a sign-out, not just forgetting a list of
    // tokens; saying so is the difference between a confirmation and a surprise.
    if (account && account.active === true) text += " " + root.t("Сеанс завершится.")
    return text
  }

  // A switched account has its own queue, its own likes and its own people:
  // every list on screen belongs to the old session and must go, or the panel
  // keeps showing tracks the new account cannot play.
  function reloadAfterAccountChange(newStatus) {
    // Every list, every flag and every counter, in one call: a field added to the session
    // is forgotten by an account switch without anyone remembering to add it here.
    session.reset()
    root.openPlaylist = null
    root.playlistBack = ""
    root.playlistBackView = ""
    root.person = null
    root.personTracksMore = false
    root.personTracksTotal = 0
    root.pendingTrack = null
    root.pendingIndex = -1
    // A filter belongs to the list it was typed in, and every one of those lists
    // now belongs to another account.
    root.filter = ""
    root.filtering = false
    root.filterFocused = false
    root.query = ""
    root._searchedQuery = ""
    root.searchState = "typing"
    root.cursor = -1
    root._queueIndex = -2
    // The bar's sections are the one list the panel cannot leave to a retry: their ids
    // belong to the account that answered, so they go with the rest of the old session —
    // `reset()` cleared them — and the watchdog under `sectionsWatch` would leave the bar
    // with nothing but «Люди» for five seconds. So they are asked for in the same turn.
    var stale = root.browseSlug
    root.loadSources()
    // A person's page and an opened playlist were the old account's, and neither can be
    // asked for again on behalf of the new one: both step back to the people list.
    if (stale === "person" || stale === "playlist") {
      stale = "friends"
      root.browseSlug = "friends"
    }
    // The friend list is the one page the browse tab does not ask for on arrival, so it
    // is asked for here rather than left saying «Друзья · 0 человек» until a chip is
    // pressed. A section is re-fetched only while it is the page on screen: asking from
    // the settings tab would move the keyboard out of the form the user is standing in,
    // and off screen the page is asked for when the tab is opened.
    if (stale === "friends") root.loadFriends()
    else if (root.view === "browse" && stale !== "") root.browseSource(stale, true)
    // The answer already carries the new session's status; using it here keeps
    // the panel from flashing the signed-out form (or the old account's track)
    // while the follow-up status call is on its way.
    root.applyStatus(newStatus)
    root.refresh()
    root.loadQueue()
    root.loadAccounts()
  }

  function switchAccount(id) {
    root.pendingAccountRemove = ""
    root.accountNotice = ""
    root.accountError = ""
    api.request("account_switch", { user_id: Number(id) }, function(answer) {
      if (!answer || !answer.ok) return
      if (answer.data && answer.data.accounts) root.accounts = answer.data.accounts
      root.reloadAfterAccountChange(answer.data ? answer.data.status : null)
    })
  }

  function removeAccount(id) {
    if (String(id) === "") return
    root.pendingAccountRemove = ""
    root.accountNotice = ""
    root.accountError = ""
    api.request("account_remove", { user_id: Number(id) }, function(answer) {
      if (!answer || !answer.ok) return
      if (answer.data && answer.data.accounts) root.accounts = answer.data.accounts
      root.reloadAfterAccountChange(answer.data ? answer.data.status : null)
    })
  }

  function openAccountForm() {
    root.accountFormOpen = true
    root.accountNotice = ""
    root.accountError = ""
    root.accountMethod = ""
    root.accountStep = ""
    root.accountCode = ""
    root.accountSuccessToken = ""
  }

  function closeAccountForm() {
    // The daemon may be holding a password between the login and the code step,
    // and it may have a browser window open for this sign-in; closing the card
    // is how the panel says neither is needed any more.
    if (root.accountStep !== "" || root.accountBusy) {
      api.request("auth_mobile_cancel", {})
    }
    if (root.accountMethod === "browser") {
      api.request("auth_browser_close", {})
    }
    root.accountFormOpen = false
    root.accountBusy = false
    root.accountMethod = ""
    root.accountLogin = ""
    root.accountPassword = ""
    root.accountCode = ""
    root.accountSuccessToken = ""
    root.accountStep = ""
    root.accountValidationType = ""
    root.accountPhoneMask = ""
    root.accountRedirectUri = ""
    root.accountFieldFocus = 0
  }

  function accountFailure(answer) {
    if (!answer || !answer.error) return root.t("Не удалось войти")
    var text = I18n.failure(root.language, answer.error)
    return text !== "" ? text : root.t("Не удалось войти")
  }

  function accountNameFromAnswer(answer) {
    var session = answer && answer.data ? answer.data.session : null
    return session ? String(session.name || "") : ""
  }

  function accountAddedNotice(answer) {
    var name = root.accountNameFromAnswer(answer)
    return name !== "" ? root.t("Аккаунт добавлен: ") + name : root.t("Аккаунт добавлен.")
  }

  function accountAlreadyNotice(answer) {
    var name = root.accountNameFromAnswer(answer)
    return name !== ""
      ? root.t("Вы уже вошли как: ") + name
      : root.t("Этот аккаунт уже выбран.")
  }

  function chooseAccountMethod(method) {
    root.accountError = ""
    // Leaving the window step abandons the window it opened; the daemon only
    // closes the one this panel started, never the user's own browser.
    if (root.accountMethod === "browser" && method !== "browser") {
      api.request("auth_browser_close", {})
    }
    root.accountMethod = method
  }

  // The browser path has two steps. The first opens a Firefox profile of its own:
  // reading the everyday browser's session can only ever return the account it is
  // signed into, which is how «add account» re-added the active one. The second
  // step reads that profile once the user has signed in there.
  function startBrowserLogin() {
    root.accountError = ""
    root.accountBusy = true
    api.request("auth_browser_open", {}, function(answer) {
      root.accountBusy = false
      if (!answer || !answer.ok) {
        root.accountError = root.accountFailure(answer)
        return
      }
      root.accountMethod = "browser"
    })
  }

  function checkBrowserLogin() {
    root.accountError = ""
    root.accountBusy = true
    api.request("auth_web", { fromBrowser: false, source: "login-profile" }, function(answer) {
      root.accountBusy = false
      if (!answer || !answer.ok) {
        root.accountError = root.accountFailure(answer)
        return
      }
      var data = answer.data || ({})
      if (data.alreadyActive === true) {
        // Nothing changed: the window is still signed into the account the panel
        // already uses, so the card says so and stays open for another try.
        root.accountNotice = root.accountAlreadyNotice(answer)
        return
      }
      if (data.accounts) root.accounts = data.accounts
      root.accountNotice = root.accountAddedNotice(answer)
      // `closeAccountForm` stops the login window along with the card.
      root.closeAccountForm()
      root.reloadAfterAccountChange(data.status || null)
    })
  }

  function submitAccountLogin() {
    var login = root.accountLogin.trim()
    var password = root.accountPassword
    if (login === "" || password === "") {
      root.accountError = root.t("Нужны логин и пароль")
      return
    }
    root.accountError = ""
    root.accountBusy = true
    api.request("auth_mobile_start", { login: login, password: password }, function(answer) {
      // The password is not kept a moment longer than the request needs it.
      root.accountPassword = ""
      root.accountBusy = false
      root.handleAccountAuth(answer)
    })
  }

  function submitAccountCode() {
    var code = root.accountCode.trim()
    if (code === "") return
    root.accountError = ""
    root.accountBusy = true
    api.request("auth_mobile_step", { code: code }, function(answer) {
      root.accountBusy = false
      root.handleAccountAuth(answer)
    })
  }

  function submitAccountCaptcha() {
    var token = root.accountSuccessToken.trim()
    if (token === "") return
    root.accountError = ""
    root.accountBusy = true
    api.request("auth_mobile_step", { successToken: token }, function(answer) {
      root.accountBusy = false
      root.handleAccountAuth(answer)
    })
  }

  function handleAccountAuth(answer) {
    if (!answer || !answer.ok) {
      root.accountError = root.accountFailure(answer)
      return
    }
    var data = answer.data || ({})
    if (data.done === true) {
      if (data.accounts) root.accounts = data.accounts
      root.accountNotice = root.accountAddedNotice(answer)
      root.closeAccountForm()
      root.reloadAfterAccountChange(data.status || null)
      return
    }
    root.accountStep = String(data.step || "")
    root.accountValidationType = String(data.validationType || "")
    root.accountPhoneMask = String(data.phoneMask || "")
    root.accountRedirectUri = String(data.redirectUri || "")
    root.accountCode = ""
    root.accountSuccessToken = ""
  }

  // Reading a field of the current track always goes through here. The track is
  // null until the first status arrives, and a ternary on `hasTrack` is not
  // enough: QML still evaluates the other branch while the two properties settle.
  function trackValue(name, fallback) {
    if (!root.track) return fallback
    var value = root.track[name]
    return value === undefined || value === null ? fallback : value
  }

  // ---------------------------------------------------------------- bar ---

  // The height is the bar's own row height, not the content's: a taller widget
  // pushes its neighbours out of line, which is exactly what a padded Button
  // inside the row used to do.
  implicitWidth: barRow.implicitWidth + Style.space(12)
  implicitHeight: bar ? bar.barSize : Style.bar.sizeHorizontal

  // What the bar row shows. A shell.json entry wins for that instance; the popup
  // settings are the fallback, since they are the backend's preferences.
  // `setting()` is the shell.json override for this instance and nothing else: the value
  // that arrives from the daemon is already the default the schema names, already the type
  // the schema says and already inside the range the schema draws.
  // A preference, or nothing while the first status is on its way. A typed property cannot
  // hold "unknown", and the alternative was a warning per key on every start for a bar that
  // is about to be filled a second later; the row draws its idle glyph until then.
  function barPref(key) {
    var value = root.prefs[key]
    return value === undefined ? null : value
  }

  readonly property bool barShowArtwork: root.setting("showArtwork", root.barPref("showArtwork")) === true
  readonly property bool barShowTitle: root.setting("showTitle", root.barPref("showTitle")) === true
  readonly property bool barShowArtist: root.setting("showArtist", root.barPref("showArtist")) === true
  readonly property bool barShowControls: root.setting("showControls", root.barPref("showControls")) === true
  readonly property bool barShowProgress: root.setting("showProgress", root.barPref("showProgress")) === true
  readonly property bool barShowTime: root.setting("showTime", root.barPref("showTime")) === true
  readonly property bool barShowLike: root.setting("showLike", root.barPref("showLike")) === true
  readonly property string barCoverShape: String(root.setting("coverShape", root.barPref("coverShape") || ""))
  readonly property string barLongTitle: String(root.setting("longTitleMode", root.barPref("longTitleMode") || ""))
  readonly property int barInformationWidth: Number(root.setting("labelWidth", root.barPref("labelWidth") || 0))
  // The scrolling label: how long each end of the text rests, and how fast it
  // moves in pixels a second. Both are taste, so both live in the settings.
  readonly property int marqueePause: Number(root.setting("marqueePauseMs", root.barPref("marqueePauseMs") || 0))
  // Playlists look the same wherever they appear: covers in a gallery, or rows.
  // Three across the wide popup, two across the narrow one, so a cover is never
  // too small to recognise.
  readonly property string playlistView: String(root.setting("playlistView", root.barPref("playlistView") || ""))
  readonly property bool gridView: root.playlistView === "grid"
  // The height the card grows by so that a gallery ends where a row ends. The list asks
  // for it (`TrackList.alignGallery`) instead of the card computing it: the room the list
  // gets comes from this height, and a binding from one to the other is a loop. Zero
  // unless a gallery needs the extra row.
  property real galleryRoom: 0
  function setGalleryRoom(delta) {
    var value = delta > 1 ? delta : 0
    // A pixel of rounding is not worth a re-layout.
    if (Math.abs(root.galleryRoom - value) < 1) return
    root.galleryRoom = value
  }
  // How far the selected fill reaches past a card, and therefore how much room a grid
  // has to leave around its columns.
  readonly property real cardRim: Style.space(4)
  readonly property int galleryColumns: root.isExtended() ? 4 : 3
  // Whether the list on screen is a wall of cards, which of the friends page's two walls stand
  // across a card each, and whether the representation switch means anything there: all three
  // are the plan's answers, because all three are questions about the shape of the filtered
  // list. A gallery is a wall, and one person is not a wall — the friends list usually holds a
  // single friend, and a card in a row this wide is a poster standing next to nothing, so each
  // of the page's two sections answers for itself. The grid preference alone decides none of
  // this: a playlist's tracks and the queue are lists even when the gallery is on for
  // playlists, and stepping four at a time there is what made «j» land on the wrong track.

  readonly property int marqueeSpeed: Number(root.setting("marqueeSpeed", root.barPref("marqueeSpeed") || 0))
  // The colour of the row's label: urgent for a halt, dim for a complaint, the bar's own
  // foreground otherwise.
  readonly property color barLabelColor: root.halted !== "" ? Color.urgent
    : (api.errorText !== "" ? root.dim : root.fg)

  // The one line the row's tooltip carries. Built here because the panel is what knows an
  // error from a halt from a track; the row only shows it.
  readonly property string barMessage: api.errorText !== ""
    ? ("vk music: " + api.errorText)
    : (root.halted !== "" ? root.haltText : (root.hasTrack
      ? (String(root.trackValue("title", ""))
        + (root.trackValue("artist", "") ? " — " + root.trackValue("artist", "") : ""))
      : "vk music"))

  // The row in the bar is a component: it draws what the bar shows and answers the pointer,
  // and it knows nothing about queues, sections or commands. Everything below is the state
  // it needs and the six things it can ask for — a misspelt property here does not compile,
  // which an object of options would not have given us.
  BarRow {
    id: barRow
    language: root.language
    track: root.track
    radio: root.radio
    onAir: root.onAir()
    signedIn: root.signedIn
    loading: root.loading
    halted: root.halted !== ""
    playing: root.playing
    buffering: root.buffering
    bufferIndeterminate: root.bufferIndeterminate
    bufferProgress: root.bufferProgress
    position: root.displayPosition
    duration: root.duration
    liked: root.liked
    volume: root.displayVolume

    showArtwork: root.barShowArtwork
    showTitle: root.barShowTitle
    showArtist: root.barShowArtist
    showControls: root.barShowControls
    showProgress: root.barShowProgress
    showTime: root.barShowTime
    showLike: root.barShowLike
    coverShape: root.barCoverShape
    longTitleMode: root.barLongTitle
    labelWidth: root.barInformationWidth
    marqueePause: root.marqueePause
    marqueeSpeed: root.marqueeSpeed
    marqueeHold: root.opened

    barItem: root.bar
    foreground: root.fg
    dimmed: root.dim
    labelColor: root.barLabelColor
    message: root.barMessage
    complaint: api.errorText !== "" || root.halted !== ""

    onOpen: root.toggle()
    onNext: root.skipNext()
    onPrevious: root.skipPrevious()
    onPauseToggle: root.togglePause()
    onLikeToggle: root.toggleLike()
    onWheel: function(value) {
      root.setVolume(value, true)
      wheelWrite.restart()
    }
  }

  // Where the track is, along the bottom edge of the widget: the same line the
  // lists use while loading, with a length instead of a guess. It is a sibling of
  // the row, not a child — a Row cannot lay out an anchored item.
  ProgressLine {
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    visible: root.barShowProgress && barRow.hasProgress
    indeterminate: false
    progress: barRow.progress
    thickness: Math.max(2, Style.space(2))
    color: Color.accent
  }

  onOpenedChanged: {
    if (root.opened) {
      root._popupPainted = false
      root.refresh()
      root.loadPreferences()
      root._queueIndex = -2
      root.loadQueue()
      root.loadSources()
      root.loadAccounts()
      root.reloadEmptySection()
      afterOpen.restart()
      return
    }
    // A password must not outlive the popup that asked for it.
    primeTimer.stop()
    root.accountPassword = ""
    root.accountFieldFocus = 0
    // The player's menu row is not put away here: its state is a preference, and a card
    // that remembered nothing would fold it away under the reader on every close.
    // Neither does a sheet left open over a card that is closed again.
    root.hintsOpen = false
  }

  // After the panel is mapped, not at the moment it opens: the sizes only exist
  // once it has been laid out, and the keyboard focus only takes on a mapped
  // item. Opening the search view hands the keyboard straight to the field, so
  // typing works without a click.
  function afterOpen() {
    // A fallback for the first-frame flag the mask waits on: if the frame animation missed
    // its frame for any reason, the screen-wide dismissal region still comes up with the
    // card, a hair later.
    if (!root._popupPainted) {
      root._popupPainted = true
      primeTimer.restart()
    }
    console.log("[vk-music] popup layout", JSON.stringify({
      card: [panel.contentWidth, panel.contentHeight],
      body: root.activeBody().implicitHeight,
      available: [panel.availableCardWidth, panel.availableCardHeight],
      inset: panel.verticalContentInset,
      blocks: root.activeBody().children.length,
      // Widths as well as heights: a child wider than the body is what made every row
      // bleed past the card, and only this number showed it.
      widths: [root.activeBody().width, root.activeList().width],
      list: [root.activeList().viewHeight, root.activeList().contentHeight],
      shown: [root.listPlan().lists.suggestions.length, root.listPlan().lists.results.length]
    }))
    // The keyboard belongs to the list when the panel opens. A field of a view that is
    // not showing would otherwise keep it, and a hidden field eats every key it is
    // given — j, k and Backspace included, which is why the keys looked dead.
    if (root.view === "search") root.activeField().forceActiveFocus()
    else root.focusList()
  }

  Timer {
    id: afterOpen
    interval: 400
    repeat: false
    onTriggered: root.afterOpen()
  }

  // ------------------------------------------------------------ settings ---
  //
  // Fourteen preferences need a shape of their own, or the page turns into a wall
  // of rows. Three shapes are enough: a labelled switch, a chip that flips one
  // preference, and a row of chips that picks one value out of a list.

  component ToggleRow: Row {
    id: toggleRow
    property string label: ""
    property string key: ""
    property bool on: false
    property bool dim: false
    width: parent ? parent.width : 0
    spacing: Style.space(8)

    Text {
      width: parent.width - toggle.width - Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      wrapMode: Text.WordWrap
      text: toggleRow.label
      color: toggleRow.dim ? root.dim : root.textColor
      font.family: Style.font.family
      font.pixelSize: toggleRow.dim ? Style.font.caption : Style.font.bodySmall
    }

    ToggleSwitch {
      id: toggle
      anchors.verticalCenter: parent.verticalCenter
      checked: toggleRow.on
      onToggled: root.setPreference(toggleRow.key, !toggleRow.on)
    }
  }

  component ChipToggle: Button {
    property string key: ""
    property bool on: false
    foreground: root.textColor
    selected: on
    onClicked: root.setPreference(key, !on)
  }

  component ChoiceRow: Column {
    id: choiceRow
    property string label: ""
    property string key: ""
    property string value: ""
    property var options: []
    width: parent ? parent.width : 0
    spacing: Style.space(4)

    Text {
      text: choiceRow.label
      color: root.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }

    // One row of equal cells across the width, the way the switch over the search results
    // is drawn: the options of a preference are a choice, not a set of buttons.
    RowLayout {
      width: parent.width
      spacing: 0

      Repeater {
        model: choiceRow.options
        delegate: BarCell {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          Layout.preferredHeight: root.barCellHeight
          text: modelData ? String(modelData.label) : ""
          selected: choiceRow.value === (modelData ? modelData.value : "")
          onClicked: if (modelData) root.setPreference(choiceRow.key, modelData.value)
        }
      }
    }
  }

  // ------------------------------------------------------------ accounts ---
  //
  // Accounts are not a preference: they are sessions the daemon holds, and the
  // panel shows them in the settings page and on the signed-out screen. One
  // block, used in both places, keeps the two from drifting apart.

  component AccountRow: RowLayout {
    id: accountRow
    property var account: null
    width: parent ? parent.width : 0
    spacing: Style.space(8)

    // A Row positions its children, it does not align them: with the switch
    // button taller than the two text lines, the anchored column and the two
    // anchored buttons settled on different heights. A RowLayout aligns every
    // child on one centre line, which is the thing the screenshot was missing.
    CoverTile {
      id: accountAvatar
      Layout.preferredWidth: Style.space(28)
      Layout.preferredHeight: Style.space(28)
      Layout.alignment: Qt.AlignVCenter
      width: Style.space(28)
      height: width
      radius: width / 2
      inset: 0
      mark: "󰀄"
      decodeSize: Style.space(28)
      source: accountRow.account ? String(accountRow.account.photo || "") : ""
      title: accountRow.account ? root.accountName(accountRow.account) : ""
    }

    ColumnLayout {
      Layout.fillWidth: true
      Layout.preferredWidth: 0
      Layout.alignment: Qt.AlignVCenter
      spacing: Style.space(2)

      Text {
        Layout.fillWidth: true
        Layout.preferredWidth: 0
        textFormat: Text.PlainText
        elide: Text.ElideRight
        text: root.accountName(accountRow.account)
        color: root.textColor
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
      }

      Text {
        Layout.fillWidth: true
        Layout.preferredWidth: 0
        textFormat: Text.PlainText
        elide: Text.ElideRight
        text: accountRow.account && accountRow.account.active === true
          ? root.t("Активный") : root.t("Не выбран")
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }
    }

    Button {
      id: accountSwitch
      Layout.alignment: Qt.AlignVCenter
      visible: !(accountRow.account && accountRow.account.active === true)
      text: root.t("Переключить")
      foreground: root.textColor
      onClicked: if (accountRow.account) root.switchAccount(accountRow.account.id)
    }

    Button {
      id: accountRemove
      Layout.alignment: Qt.AlignVCenter
      iconText: "󰆴"
      tooltipText: root.t("Удалить")
      foreground: root.textColor
      onClicked: root.pendingAccountRemove = accountRow.account ? String(accountRow.account.id) : ""
    }
  }

  // The sign-in card: one surface with a heading, a sentence and one action at a
  // time. The signed-out screen and «Добавить аккаунт» ask the same question, so
  // they are the same block — they used to be two copies that drifted, and both
  // were a wall of instructions over a bare, borderless button.
  component AccountCard: BorderSurface {
    id: accountCard
    property string heading: ""
    property string caption: ""
    property bool allowCancel: true

    radius: Style.cornerRadius
    color: Util.alpha(root.textColor, 0.03)
    borderSpec: Border.controlSpec("normal", root.textColor, Color.accent)
    implicitHeight: cardBody.implicitHeight + Style.space(32)

    ColumnLayout {
      id: cardBody
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(16)
      anchors.rightMargin: Style.space(16)
      spacing: Style.spacing.controlGap

      Text {
        Layout.fillWidth: true
        Layout.preferredWidth: 0
        textFormat: Text.PlainText
        elide: Text.ElideRight
        text: accountCard.heading
        color: root.textColor
        font.family: Style.font.family
        font.pixelSize: Style.font.subtitle
        font.bold: true
      }

      Text {
        Layout.fillWidth: true
        Layout.preferredWidth: 0
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        visible: accountCard.caption !== ""
        text: accountCard.caption
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      // The offer: one real button, and the other way as a line under it. Two
      // stacked fields with a third, silent button between them was what made the
      // old screen read as broken: nothing said which of the two ways it was.
      Button {
        Layout.fillWidth: true
        visible: root.accountMethod === ""
        text: root.accountBusy ? root.t("Вход…") : root.t("Войти через браузер")
        bordered: true
        foreground: root.textColor
        enabled: !root.accountBusy
        onClicked: root.startBrowserLogin()
      }

      Button {
        Layout.fillWidth: true
        visible: root.accountMethod === ""
        text: root.t("Войти по логину и паролю")
        foreground: root.dim
        enabled: !root.accountBusy
        onClicked: root.chooseAccountMethod("password")
      }

      // The window step: what to do in the browser, then one check. Reading the
      // everyday browser can only return the account it is signed into, which is
      // why this now opens a window of its own.
      Text {
        Layout.fillWidth: true
        Layout.preferredWidth: 0
        visible: root.accountMethod === "browser"
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        text: root.t("В отдельном окне Firefox войдите в нужный аккаунт VK, затем нажмите «Проверить».")
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      RowLayout {
        Layout.fillWidth: true
        spacing: Style.space(6)
        visible: root.accountMethod === "browser"

        Button {
          text: root.accountBusy ? root.t("Проверяю…") : root.t("Проверить")
          bordered: true
          foreground: root.textColor
          enabled: !root.accountBusy
          onClicked: root.checkBrowserLogin()
        }

        Button {
          text: root.t("Закрыть окно")
          foreground: root.dim
          enabled: !root.accountBusy
          onClicked: root.closeAccountForm()
        }
      }

      Text {
        Layout.fillWidth: true
        Layout.preferredWidth: 0
        visible: root.accountError !== ""
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        text: root.accountError
        color: Color.urgent
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Text {
        Layout.fillWidth: true
        Layout.preferredWidth: 0
        visible: root.accountNotice !== ""
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        text: root.accountNotice
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      PanelSeparator {
        Layout.fillWidth: true
        foreground: root.textColor
        visible: root.accountMethod === "password"
      }

      TextField {
        id: accountLoginField
        Layout.fillWidth: true
        visible: root.accountMethod === "password"
        placeholderTextColor: root.dim
        placeholderText: root.t("Телефон, email или id")
        foreground: root.textColor
        accent: Color.accent
        enabled: !root.accountBusy && root.accountStep === ""
        text: root.accountLogin
        onTextChanged: if (text !== root.accountLogin) root.accountLogin = text
        onActiveFocusChanged: root.accountFieldFocus = Math.max(0,
          root.accountFieldFocus + (activeFocus ? 1 : -1))
        Keys.onEscapePressed: function(event) { root.focusList(); event.accepted = true }
        onAccepted: root.submitAccountLogin()
      }

      TextField {
        id: accountPasswordField
        Layout.fillWidth: true
        visible: root.accountMethod === "password"
        placeholderTextColor: root.dim
        placeholderText: root.t("Пароль")
        password: true
        foreground: root.textColor
        accent: Color.accent
        enabled: !root.accountBusy && root.accountStep === ""
        text: root.accountPassword
        onTextChanged: if (text !== root.accountPassword) root.accountPassword = text
        onActiveFocusChanged: root.accountFieldFocus = Math.max(0,
          root.accountFieldFocus + (activeFocus ? 1 : -1))
        Keys.onEscapePressed: function(event) { root.focusList(); event.accepted = true }
        onAccepted: root.submitAccountLogin()
      }

      RowLayout {
        Layout.fillWidth: true
        spacing: Style.space(6)
        visible: root.accountMethod === "password"

        Button {
          text: root.t("Войти")
          bordered: true
          foreground: root.textColor
          enabled: !root.accountBusy && root.accountStep === ""
            && root.accountLogin.trim() !== "" && root.accountPassword !== ""
          onClicked: root.submitAccountLogin()
        }

        Text {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          horizontalAlignment: Text.AlignRight
          textFormat: Text.PlainText
          elide: Text.ElideRight
          visible: root.accountBusy
          text: root.t("Вход…")
          color: root.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      Button {
        Layout.fillWidth: true
        visible: root.accountMethod === "password" && root.accountStep === ""
        text: root.t("Войти через браузер")
        foreground: root.dim
        enabled: !root.accountBusy
        onClicked: root.chooseAccountMethod("")
      }

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(4)
        visible: root.accountStep === "code"

        Text {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          textFormat: Text.PlainText
          wrapMode: Text.WordWrap
          text: root.t("Код из SMS или приложения") + (root.accountPhoneMask !== ""
            ? " · " + root.accountPhoneMask : "")
          color: root.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }

        TextField {
          id: accountCodeField
          Layout.fillWidth: true
          placeholderTextColor: root.dim
          placeholderText: root.t("Код подтверждения")
          foreground: root.textColor
          accent: Color.accent
          enabled: !root.accountBusy
          text: root.accountCode
          onVisibleChanged: if (visible) forceActiveFocus()
          onTextChanged: if (text !== root.accountCode) root.accountCode = text
          onActiveFocusChanged: root.accountFieldFocus = Math.max(0,
            root.accountFieldFocus + (activeFocus ? 1 : -1))
          Keys.onEscapePressed: function(event) { root.focusList(); event.accepted = true }
          onAccepted: root.submitAccountCode()
        }

        Button {
          text: root.t("Подтвердить")
          bordered: true
          foreground: root.textColor
          enabled: !root.accountBusy && root.accountCode.trim() !== ""
          onClicked: root.submitAccountCode()
        }
      }

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(4)
        visible: root.accountStep === "captcha"

        Text {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          textFormat: Text.PlainText
          wrapMode: Text.WordWrap
          text: root.t("VK просит капчу. Откройте ссылку, решите её и вставьте success_token.")
          color: root.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }

        Button {
          text: root.t("Открыть в браузере")
          foreground: root.textColor
          enabled: root.accountRedirectUri !== ""
          onClicked: if (root.accountRedirectUri !== "") Qt.openUrlExternally(root.accountRedirectUri)
        }

        TextField {
          id: accountCaptchaField
          Layout.fillWidth: true
          placeholderTextColor: root.dim
          placeholderText: "success_token"
          foreground: root.textColor
          accent: Color.accent
          enabled: !root.accountBusy
          text: root.accountSuccessToken
          onVisibleChanged: if (visible) forceActiveFocus()
          onTextChanged: if (text !== root.accountSuccessToken) root.accountSuccessToken = text
          onActiveFocusChanged: root.accountFieldFocus = Math.max(0,
            root.accountFieldFocus + (activeFocus ? 1 : -1))
          Keys.onEscapePressed: function(event) { root.focusList(); event.accepted = true }
          onAccepted: root.submitAccountCaptcha()
        }

        Button {
          text: root.t("Подтвердить")
          bordered: true
          foreground: root.textColor
          enabled: !root.accountBusy && root.accountSuccessToken.trim() !== ""
          onClicked: root.submitAccountCaptcha()
        }
      }

      Button {
        Layout.fillWidth: true
        visible: accountCard.allowCancel && root.accountMethod !== "browser"
        text: root.t("Отмена")
        foreground: root.dim
        enabled: !root.accountBusy
        onClicked: root.closeAccountForm()
      }
    }
  }

  component AccountsBlock: Column {
    id: accountsBlock
    width: parent ? parent.width : 0
    spacing: Style.spacing.controlGap

    Repeater {
      model: root.accounts
      delegate: AccountRow { account: modelData }
    }

    Text {
      width: parent.width
      visible: root.accounts.length === 0
      textFormat: Text.PlainText
      text: root.t("Аккаунтов пока нет")
      color: root.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }

    Text {
      width: parent.width
      visible: root.accountNotice !== "" && !root.accountFormOpen
      textFormat: Text.PlainText
      wrapMode: Text.WordWrap
      text: root.accountNotice
      color: root.textColor
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }

    Row {
      width: parent.width
      spacing: Style.space(6)
      visible: root.pendingAccountRemove !== ""

      Text {
        width: parent.width - removeAccountButton.width - cancelAccountButton.width
          - parent.spacing * 2
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        text: root.removeAccountHint()
        color: root.textColor
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Button {
        id: removeAccountButton
        anchors.verticalCenter: parent.verticalCenter
        text: root.t("Удалить")
        foreground: root.textColor
        onClicked: root.removeAccount(root.pendingAccountRemove)
      }

      Button {
        id: cancelAccountButton
        anchors.verticalCenter: parent.verticalCenter
        text: root.t("Отмена")
        foreground: root.textColor
        onClicked: root.pendingAccountRemove = ""
      }
    }

    Button {
      text: root.t("Добавить аккаунт")
      bordered: true
      foreground: root.textColor
      visible: !root.accountFormOpen
      onClicked: root.openAccountForm()
    }

    AccountCard {
      width: parent.width
      visible: root.accountFormOpen
      heading: root.t("Добавить аккаунт")
      caption: root.t("Подойдёт любой аккаунт VK — второй тоже.")
    }
  }

  // The popup's list: the queue, a catalog section, the search results or the
  // settings page. It is a component of its own because the extended popup shows
  // it beside the player rather than under it.
  // A playlist in the gallery: the cover, its name, how long it is. The accent
  // frame is the keyboard cursor, the way the fill is on a row.
  // The bar's control glyph, drawn to the same recipe the reference music widget uses:
  // a 24 px wide, full-height target with a 14 px icon, transparent at rest, a faint
  // fill under the pointer and an accent fill with an accent icon while pressed. That
  // is the whole vocabulary — in a 30 px bar a frame around every glyph competes with
  // every other widget for the same pixels.
  // A cover that may not be there. Loading and failure look the same on purpose: the
  // tile is drawn first and the picture fades in over it only once it is ready, so a
  // card never shows the surface colour where a cover belongs. A signed VK link that
  // has expired used to leave exactly that — a flat white square, with the glyph hidden
  // because the URL was not empty. What stays when there is no picture is a tint of the
  // item's own title and its first letters.
  component PlaylistCard: Item {
    id: card
    property var item: null
    property real cellWidth: 100
    property bool selected: false
    signal activated()
    // A right-click asks for the menu instead of opening the list: the link and the save
    // are things to do *with* the card, not ways into it. The card hands itself along with
    // the point, because a component is not allowed to map into the panel's own items.
    signal contextRequested(Item source, real x, real y)

    // VK says which of these a playlist may have: a generated list («Для вас») cannot be
    // saved and its cover has no room for a heart that would refuse the click.
    readonly property bool followable: card.item !== null
      && (card.item.can_follow === true || card.item.is_following === true)

    width: cellWidth
    // The Column lays itself out; the MouseArea sits beside it, because a
    // positioner refuses to lay out an anchored child.
    height: body.implicitHeight
    // The border says «the pointer is here», the cover steps back a little to say it
    // twice: a border alone is easy to miss under a bright picture.
    opacity: cardArea.containsMouse && !card.selected ? 0.82 : 1.0

    // The selected fill goes behind the whole card — cover and captions — which is
    // exactly what a row in a list does, so the same state looks the same in both
    // views. A rim of it shows around the picture, which is what makes the card read
    // as one thing rather than as a picture with a label under it.
    BorderSurface {
      anchors.fill: parent
      anchors.margins: -root.cardRim
      radius: 0
      color: Style.selectedFillFor(Color.foreground, Color.accent)
      borderSpec: Border.none()
      visible: card.selected
    }

    Column {
      id: body
      width: parent.width
      spacing: Style.space(3)

      // The accent frame is the keyboard cursor, the way the fill is on a row.
      CoverTile {
        width: parent.width
        height: width
        inset: Style.space(2)
        // The cover keeps only the hover border: selection is the fill behind the
        // card, and two marks for one state would say nothing extra.
        borderSpec: cardArea.containsMouse && !card.selected
          ? Border.controlSpec("hover", Color.foreground, Color.accent, Color.urgent)
          : Border.none()
        decodeSize: card.cellWidth
        source: card.item ? String(card.item.cover || "") : ""
        title: card.item ? String(card.item.title || "") : ""
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        elide: Text.ElideRight
        maximumLineCount: 1
        // Padding inside the card: text that touches the edge of the surface it sits
        // on reads as a layout accident, not as a caption.
        leftPadding: Style.space(6)
        rightPadding: Style.space(6)
        text: card.item ? String(card.item.title || "") : ""
        color: card.selected ? Color.accent : root.textColor
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        elide: Text.ElideRight
        leftPadding: Style.space(6)
        rightPadding: Style.space(6)
        text: card.item && card.item.count
          ? (Number(card.item.count) + " " + I18n.plural(root.language, Number(card.item.count), root.t("трек"), root.t("трека"), root.t("треков")))
          : ""
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }
    }

    // The heart sits on the cover, not under the caption: the caption is two lines of text
    // in a card that has no room for a third, and the cover is the part of the card a
    // pointer reaches for. It is a target of its own, above the card's MouseArea — without
    // it a press on the heart opens the playlist the heart belongs to.
    Item {
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: Style.space(2)
      width: Style.space(22)
      height: width
      visible: card.followable
      z: 1

      BarGlyph {
        anchors.fill: parent
        barItem: root.bar
        loading: false
        name: "heart"
        fillOnHover: true
        filled: card.item !== null && card.item.is_following === true
        iconColor: card.item !== null && card.item.is_following === true ? Color.accent : root.textColor
        tooltip: card.item !== null && card.item.is_following === true
          ? root.t("Убрать из моей музыки")
          : root.t("В мою музыку")
        onClicked: root.togglePlaylistFollow(card.item)
      }
    }

    MouseArea {
      id: cardArea
      anchors.fill: parent
      acceptedButtons: Qt.LeftButton | Qt.RightButton
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: function(mouse) {
        if (mouse.button === Qt.RightButton) card.contextRequested(card, mouse.x, mouse.y)
        else card.activated()
      }
    }
  }

  // A person in the gallery: their picture and their name. The picture is a
  // circle, the way every VK profile is, and the name sits under it.
  component PersonCard: Item {
    id: personCard
    property var item: null
    property real cellWidth: 100
    property bool selected: false
    signal activated()

    width: cellWidth
    height: body.implicitHeight
    // A border alone is easy to miss under a bright picture: the card steps back a
    // little as well when the pointer is on it.
    opacity: personCardArea.containsMouse && !personCard.selected ? 0.82 : 1.0

    // The same selected fill as a playlist card, for the same reason.
    BorderSurface {
      anchors.fill: parent
      anchors.margins: -root.cardRim
      radius: 0
      color: Style.selectedFillFor(Color.foreground, Color.accent)
      borderSpec: Border.none()
      visible: personCard.selected
    }

    Column {
      id: body
      width: parent.width
      spacing: Style.space(3)

      CoverTile {
        width: parent.width
        height: width
        radius: width / 2
        // Flush with the frame: an inset shows the surface colour as a ring around the
        // portrait, which reads as a white gap in a light theme.
        inset: 0
        mark: "󰀄"
        // No hover border: the frame is a circle and the picture a square that fills it,
        // so the border of the frame is drawn across the portrait as a faint ring. The
        // card's own step back is the pointer's mark.
        decodeSize: personCard.cellWidth
        source: personCard.item ? String(personCard.item.photo || "") : ""
        title: personCard.item ? String(personCard.item.name || "") : ""
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        elide: Text.ElideRight
        maximumLineCount: 2
        wrapMode: Text.WordWrap
        horizontalAlignment: Text.AlignHCenter
        leftPadding: Style.space(6)
        rightPadding: Style.space(6)
        text: personCard.item ? String(personCard.item.name || "") : ""
        color: personCard.selected ? Color.accent : root.textColor
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
      }
    }

    MouseArea {
      id: personCardArea
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: personCard.activated()
    }
  }

  // The same people as a grid: choosing a person is picking a face, which is what
  // a gallery is for.
  component PeopleGrid: Grid {
    id: peopleGrid
    property var items: []
    // Where this grid starts in the cursor's list: the recent people come after the
    // friends, so their cards must not light up for the friends' indices.
    property int baseOffset: 0
    // The captions under a portrait are two known lines of known fonts, and their
    // height is what turns a picture into a card. Measured from the fonts rather than
    // from a delegate: a card's width would otherwise feed back into the height that
    // decides that width, and the binding would settle wherever the loop was broken.
    TextMetrics {
      id: personTitleLine
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
      text: "Ag"
    }
    TextMetrics {
      id: personCountLine
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
      text: "Ag"
    }
    readonly property real captionBlock:
      personTitleLine.height + personCountLine.height + 2 * Style.space(3)
    // How many cards across and how wide each of them is: both come from
    // `GalleryFit.plan`, where the arithmetic is tested. The cards fill the width the
    // column count gives them — including the three friends that are the whole list.
    readonly property real usable: peopleGrid.width - 2 * peopleGrid.rim
    readonly property var plan: GalleryFit.plan(usable, root.galleryColumns,
      spacing, captionBlock, items.length)
    readonly property real cellWidth: plan.cellWidth
    readonly property real tableWidth: plan.columns * plan.cellWidth
      + Math.max(0, plan.columns - 1) * spacing
    signal picked(int index)

    function itemAt(index) { return cardRepeater.itemAt(index) }

    width: parent ? parent.width : 0
    columns: plan.columns
    spacing: Style.space(6)
    // The selected fill reaches a few pixels past its card, so the grid keeps a rim of
    // its own — otherwise the first column's fill is cut by the edge of the list.
    // The rim keeps a selected card's fill from being cut by the list's edge. The card's
    // own inset is on top of it now that the list runs edge to edge: the gallery is not a
    // row, and a wall of covers flush with the card reads as a crop, not as a gallery.
    readonly property real rim: root.cardRim
    leftPadding: Math.max(rim, Math.round((width - tableWidth) / 2))
    rightPadding: leftPadding

    Repeater {
      id: cardRepeater
      model: peopleGrid.items
      delegate: PersonCard {
        item: modelData
        cellWidth: peopleGrid.cellWidth
        selected: (peopleGrid.baseOffset + index) === root.cursor
        onActivated: peopleGrid.picked(index)
      }
    }
  }

  // A person in a list: their picture, their name, and a click that opens their
  // playlists. The selected fill is the keyboard cursor, as everywhere else.
  // One line of the search: a suggestion while typing, or a query that was searched
  // before. The same row language as a track — square, as wide as the card, the cursor's
  // fill reaching both edges — with its text where a track's title starts.
  component SuggestionRow: Item {
    id: suggestionRow
    property string text: ""
    property bool selected: false
    signal clicked()

    width: parent ? parent.width : 0
    height: Style.space(30)

    BorderSurface {
      anchors.fill: parent
      anchors.leftMargin: -root.cardInset
      anchors.rightMargin: -root.cardInset
      radius: 0
      color: suggestionRow.selected
        ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.18)
        : Style.normalFillFor(Color.foreground, Color.accent)
      borderSpec: Border.none()
      visible: suggestionRow.selected || suggestionArea.containsMouse
    }

    Text {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      elide: Text.ElideRight
      text: suggestionRow.text
      color: root.textColor
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
    }

    MouseArea {
      id: suggestionArea
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: suggestionRow.clicked()
    }
  }

  component PersonRow: Item {
    id: person
    property var item: null
    property bool selected: false
    signal activated()

    width: parent ? parent.width : 0
    height: Style.space(30)

    BorderSurface {
      anchors.fill: parent
      anchors.leftMargin: -root.cardInset
      anchors.rightMargin: -root.cardInset
      radius: 0
      color: person.selected
        ? Style.selectedFillFor(Color.foreground, Color.accent)
        : Style.normalFillFor(Color.foreground, Color.accent)
      borderSpec: Border.none()
      visible: person.selected || personArea.containsMouse
    }

    CoverTile {
      id: avatar
      width: Style.space(24)
      height: width
      radius: width / 2
      anchors.left: parent.left
      anchors.leftMargin: Style.space(4)
      anchors.verticalCenter: parent.verticalCenter
      // Flush with the frame: an inset shows the surface colour as a ring around the
      // portrait, which reads as a white gap in a light theme.
      inset: 0
      mark: "󰀄"
      decodeSize: Style.space(24)
      source: person.item ? String(person.item.photo || "") : ""
      title: person.item ? String(person.item.name || "") : ""
    }

    Text {
      anchors.left: avatar.right
      anchors.leftMargin: Style.space(8)
      anchors.right: parent.right
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      elide: Text.ElideRight
      text: person.item ? String(person.item.name || "") : ""
      color: root.textColor
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
    }

    MouseArea {
      id: personArea
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: person.activated()
    }
  }

  // A track in a list: its place, its name and its artist on two lines, and its
  // length on the right. No cover — three hundred thumbnails is a slow list, and
  // the album art is one line higher in the player. The number is left out where
  // it means nothing (a search result has no place in a playlist), and the playing
  // row says so in the accent colour while the cursor keeps the fill.
  component TrackRow: Item {
    id: trackRow
    property var track: null
    property int position: 0
    property bool selected: false
    signal activated()
    signal contextRequested(Item source, real x, real y)

    width: parent ? parent.width : 0
    height: Style.space(48)

    readonly property bool playing: trackRow.track !== null
      && root.isPlayingTrack(trackRow.track.key)

    // The row that is playing sits on a plain rounded pill, the way the players people
    // come from do it, and the play glyph in its number column says why. The keyboard
    // cursor takes the accent tint instead: two facts, two marks, no confusion.
    BorderSurface {
      anchors.fill: parent
      anchors.leftMargin: -root.cardInset
      anchors.rightMargin: -root.cardInset
      radius: 0
      color: Style.selectedFillFor(Color.foreground, Color.accent)
      borderSpec: Border.none()
      visible: trackRow.playing && !trackRow.selected
    }

    BorderSurface {
      anchors.fill: parent
      anchors.leftMargin: -root.cardInset
      anchors.rightMargin: -root.cardInset
      radius: 0
      color: trackRow.selected
        ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.18)
        : Style.normalFillFor(Color.foreground, Color.accent)
      borderSpec: Border.none()
      // A row lit while the heart is under the pointer too: the heart is above the row's
      // own MouseArea, so the pointer leaves it the moment it reaches the heart.
      visible: trackRow.selected || trackArea.containsMouse || heartGlyph.under
    }

    Text {
      id: positionText
      // Always the same width, so the cover never moves when a track starts playing and
      // the glyph has to appear. The right side of the row is inset by the same total, so
      // the two paddings match without either side depending on what the row contains.
      width: Style.space(20)
      anchors.left: parent.left
      anchors.leftMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      // Flush left, not centred: a centred glyph sits ten pixels deeper than a flush one,
      // and the row's two side paddings then look nothing alike. The column is a fixed
      // width, so the cover stays on its line whatever the number is.
      horizontalAlignment: Text.AlignLeft
      textFormat: Text.PlainText
      // A playing row shows the play glyph where its number would be.
      text: trackRow.playing ? "▶" : (trackRow.position > 0 ? String(trackRow.position) : "")
      color: root.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }

    Text {
      id: durationText
      width: Style.space(42)
      anchors.right: parent.right
      // Twelve pixels to the heart's box, not six: at six a length and a heart read as
      // one cluster, and the eye could not tell whether the heart belonged to the number
      // or to the row.
      anchors.rightMargin: Style.space(34)
      anchors.verticalCenter: parent.verticalCenter
      horizontalAlignment: Text.AlignRight
      textFormat: Text.PlainText
      text: trackRow.track ? I18n.clock(Number(trackRow.track.duration || 0)) : ""
      color: root.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }

    // A cover per row: the list is browsed with the eye, and a wall of text is harder
    // to scan than a column of pictures. It is VK's own thumbnail, so it costs no
    // extra request the panel has not already made.
    CoverTile {
      id: rowCover
      width: Style.space(32)
      height: width
      anchors.left: positionText.right
      anchors.leftMargin: Style.space(4)
      anchors.verticalCenter: parent.verticalCenter
      radius: Style.space(3)
      inset: Style.space(1)
      decodeSize: Style.space(32)
      source: trackRow.track ? String(trackRow.track.thumb || "") : ""
      title: trackRow.track ? String(trackRow.track.title || "") : ""
    }

    Column {
      anchors.left: rowCover.right
      anchors.leftMargin: Style.space(8)
      anchors.right: durationText.left
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)

      Text {
        width: parent.width
        textFormat: Text.PlainText
        elide: Text.ElideRight
        maximumLineCount: 1
        text: trackRow.track ? String(trackRow.track.title || "") : ""
        color: root.textColor
        font.bold: trackRow.playing
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        elide: Text.ElideRight
        maximumLineCount: 1
        text: {
          if (!trackRow.track) return ""
          var artist = String(trackRow.track.artist || "")
          var more = String(trackRow.track.subtitle || "")
          return more !== "" ? (artist !== "" ? artist + " · " + more : more) : artist
        }
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }
    }

    // A heart on every row: the same glyph the player uses, filled when the track is in
    // «Моя музыка». Right-click on the row still opens the queue menu, so the heart is
    // a plain left-click target of its own.
    // The glyph is 14 px wide inside a 26 px target, so its painted right edge sits six
    // pixels in from the target's. A 14 px wrapper makes the edge of the icon the edge of
    // the box: the row's right padding is then exactly Style.space(8), the same as the
    // number's left padding, and nothing depends on how a control centres its icon.
    Item {
      // The right padding mirrors the left one: eight, the glyph column's twenty and the
      // four before the cover, so 32 on both sides. Symmetry is worth the width here —
      // the alternative was a cover that jumps when the play glyph appears.
      anchors.right: parent.right
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(14)
      height: trackRow.height
      // Above the row's MouseArea, which fills the row and is declared after this heart:
      // siblings stack in declaration order, so without this the whole row's target wins
      // the left click over the heart and a press on it restarts the track instead.
      z: 1

      BarGlyph {
        id: heartGlyph
        anchors.fill: parent
        barItem: root.bar
        loading: root.loading
        name: "heart"
        fillOnHover: true
        filled: root.isLiked(trackRow.track)
        iconColor: root.isLiked(trackRow.track) ? Color.accent : (trackRow.playing ? Color.accent : root.dim)
        tooltip: root.isLiked(trackRow.track) ? root.t("Убрать из моей музыки") : root.t("В мою музыку")
        onClicked: root.toggleLikeFor(trackRow.track)
      }
    }

    MouseArea {
      id: trackArea
      anchors.fill: parent
      acceptedButtons: Qt.LeftButton | Qt.RightButton
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: function(mouse) {
        if (mouse.button === Qt.RightButton) trackRow.contextRequested(trackRow, mouse.x, mouse.y)
        else trackRow.activated()
      }
    }
  }

  // A playlist as a row: its cover, its name, and how long it is. The cover is the
  // small one VK keeps for exactly this, so a list of thirty rows costs thirty
  // thumbnails rather than thirty covers, and the text sits on two lines so a long
  // name has somewhere to go instead of being cut off after the first few words.
  component PlaylistRows: Column {
    id: rows
    property var items: []
    signal picked(int index)

    function itemAt(index) { return rowRepeater.itemAt(index) }

    width: parent ? parent.width : 0
    spacing: Style.space(2)

    Repeater {
      id: rowRepeater
      model: rows.items
      delegate: Item {
        id: row
        // The same name the other rows use, so the state can be read rather than
        // inferred from the fill.
        property bool selected: index === root.cursor
        // VK decides which lists may be saved; the others get no heart to click.
        readonly property bool followable: modelData !== null
          && (modelData.can_follow === true || modelData.is_following === true)

        width: rows.width
        height: Style.space(44)

        // The cursor's fill, the same language as a filled row anywhere else.
        BorderSurface {
          anchors.fill: parent
          anchors.leftMargin: -root.cardInset
          anchors.rightMargin: -root.cardInset
          radius: 0
          color: row.selected
            ? Style.selectedFillFor(Color.foreground, Color.accent)
            : Style.normalFillFor(Color.foreground, Color.accent)
          borderSpec: Border.none()
          visible: row.selected || rowArea.containsMouse
        }

        // On the track rows' grid, not next to it: the cover stands where a track's cover
        // stands, which means after the width of the number column the numbers do not use
        // here. A page that lists its playlists and then its tracks is one column of rows,
        // and a row that starts four pixels further left reads as a different kind of thing.
        CoverTile {
          id: rowCover
          width: Style.space(32)
          height: width
          anchors.left: parent.left
          anchors.leftMargin: Style.space(32)
          anchors.verticalCenter: parent.verticalCenter
          inset: Style.space(1)
          decodeSize: Style.space(32)
          source: modelData
            ? String(modelData.cover_small || modelData.cover || "")
            : ""
          title: modelData ? String(modelData.title || "") : ""
        }

        Column {
          anchors.left: rowCover.right
          anchors.leftMargin: Style.space(8)
          anchors.right: rowTools.left
          anchors.rightMargin: Style.space(6)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(1)

          Text {
            width: parent.width
            textFormat: Text.PlainText
            elide: Text.ElideRight
            maximumLineCount: 1
            text: modelData ? (root.sectionName(root.sourceSlug(modelData)) || String(modelData.title || "")) : ""
            color: root.textColor
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
          }

          Text {
            width: parent.width
            textFormat: Text.PlainText
            elide: Text.ElideRight
            text: modelData && modelData.count
              ? (Number(modelData.count) + " "
                 + I18n.plural(root.language, Number(modelData.count), root.t("трек"), root.t("трека"), root.t("треков")))
              : ""
            color: root.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }
        }

        // Two ways into what a playlist can be *made* rather than opened: the heart saves it
        // to my music, the dots open the menu with the link and the same save spelled out.
        // Above the row's MouseArea, which fills the row: without the stacking order a press
        // here would open the playlist instead.
        Row {
          id: rowTools
          anchors.right: parent.right
          anchors.rightMargin: Style.space(6)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(2)
          z: 1

          BarGlyph {
            width: Style.space(22)
            height: width
            barItem: root.bar
            loading: false
            name: "heart"
            fillOnHover: true
            visible: row.followable
            filled: modelData !== null && modelData.is_following === true
            iconColor: modelData !== null && modelData.is_following === true ? Color.accent : root.dim
            tooltip: modelData !== null && modelData.is_following === true
              ? root.t("Убрать из моей музыки")
              : root.t("В мою музыку")
            onClicked: root.togglePlaylistFollow(modelData)
          }

          BarGlyph {
            id: dotsGlyph
            width: Style.space(22)
            height: width
            barItem: root.bar
            loading: false
            name: "ellipsis"
            fillOnHover: true
            iconColor: root.dim
            tooltip: root.t("Ещё")
            onClicked: {
              var point = root.menuPoint(dotsGlyph, dotsGlyph.width / 2, dotsGlyph.height)
              root.openPlaylistMenu(modelData, point.x, point.y)
            }
          }
        }

        MouseArea {
          id: rowArea
          anchors.fill: parent
          acceptedButtons: Qt.LeftButton | Qt.RightButton
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: function(mouse) {
            if (mouse.button === Qt.RightButton) {
              var point = root.menuPoint(rowArea, mouse.x, mouse.y)
              root.openPlaylistMenu(modelData, point.x, point.y)
            } else rows.picked(index)
          }
        }
      }
    }
  }

  // And the gallery: the same items, as covers.
  component PlaylistGrid: Grid {
    id: grid
    property var items: []
    // The same two lines of caption as a person card, for the same reason: the card's
    // height decides how many rows fit, and the width must not feed back into it.
    TextMetrics {
      id: cellTitleLine
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
      text: "Ag"
    }
    TextMetrics {
      id: cellCountLine
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
      text: "Ag"
    }
    readonly property real captionBlock:
      cellTitleLine.height + cellCountLine.height + 2 * Style.space(3)
    // How many cards across and how wide each of them is: both come from
    // `GalleryFit.plan`, where the arithmetic is tested. A gallery with fewer playlists
    // than columns stretches its cards to the width it has instead of leaving a hole at
    // the right edge.
    // Measured against the rim, not against the padding the table ends up with: the
    // padding is derived from the plan below, and a plan derived from the padding that
    // depends on it is a binding loop.
    readonly property real usable: grid.width - 2 * grid.rim
    readonly property var plan: GalleryFit.plan(usable, root.galleryColumns,
      spacing, captionBlock, items.length)
    readonly property real cellWidth: plan.cellWidth
    // What the columns actually take, and then the same air on both sides of them. Left to
    // the grid, the leftover of the column arithmetic all landed on the right, so a
    // gallery had a wider margin on one side than on the other.
    readonly property real tableWidth: plan.columns * plan.cellWidth
      + Math.max(0, plan.columns - 1) * spacing
    signal picked(int index)

    function itemAt(index) { return cellRepeater.itemAt(index) }

    width: parent ? parent.width : 0
    columns: plan.columns
    spacing: Style.space(6)
    // The selected fill reaches a few pixels past its card, so the grid keeps a rim of
    // its own — otherwise the first column's fill is cut by the edge of the list.
    // The rim keeps a selected card's fill from being cut by the list's edge. The card's
    // own inset is on top of it now that the list runs edge to edge: the gallery is not a
    // row, and a wall of covers flush with the card reads as a crop, not as a gallery.
    readonly property real rim: root.cardRim
    leftPadding: Math.max(rim, Math.round((width - tableWidth) / 2))
    rightPadding: leftPadding

    Repeater {
      id: cellRepeater
      model: grid.items
      delegate: PlaylistCard {
        item: modelData
        cellWidth: grid.cellWidth
        selected: index === root.cursor
        onActivated: grid.picked(index)
        onContextRequested: function(source, x, y) {
          var point = root.menuPoint(source, x, y)
          root.openPlaylistMenu(modelData, point.x, point.y)
        }
      }
    }
  }

  // One row of a menu: the shape, the words, and the whole row as the target. A row that
  // has to be hit on its words is the thing people miss, so the pointer lights the row and
  // the shape follows it — the glyph draws no box of its own.
  component MenuRow: Item {
    id: menuRow
    // Lucide's name, as the rest of the panel asks for its shapes.
    property string name: ""
    property string label: ""
    // Lit: the state this row would put the thing into, drawn in the accent — a heart that
    // is already full for a playlist that is already saved.
    property bool highlighted: false
    signal picked()

    implicitHeight: Style.space(30)

    Rectangle {
      anchors.fill: parent
      radius: Style.space(4)
      color: rowArea.containsMouse ? Color.menu.selectedBackground : "transparent"
    }

    BarGlyph {
      anchors.left: parent.left
      anchors.leftMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(16)
      height: width
      name: menuRow.name
      filled: menuRow.highlighted
      iconSize: Style.space(15)
      iconColor: (rowArea.containsMouse || menuRow.highlighted) ? Color.menu.selectedText : Color.menu.text
    }

    Text {
      anchors.left: parent.left
      anchors.leftMargin: Style.space(30)
      anchors.right: parent.right
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      elide: Text.ElideRight
      color: rowArea.containsMouse ? Color.menu.selectedText : Color.menu.text
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
      text: menuRow.label
    }

    MouseArea {
      id: rowArea
      anchors.fill: parent
      z: 2
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: menuRow.picked()
    }
  }

  // A menu laid over the card where the pointer asked for it. The rows are handed in, so
  // the track menu and the playlist menu are the same card with different lists in it.
  component ContextMenu: Item {
    id: menu
    property var rows: []
    property string title: ""
    property string detail: ""
    // The point the menu belongs to, in the key catcher's coordinates.
    property real anchorX: 0
    property real anchorY: 0
    signal dismissed()

    // The card and the panel are the same colour: without something between them the menu
    // reads as one more band of the list rather than as a thing laid over it.
    Rectangle {
      anchors.fill: parent
      color: Color.menu.scrim
    }

    MouseArea {
      anchors.fill: parent
      onClicked: menu.dismissed()
    }

    BorderSurface {
      id: menuCard
      radius: Style.space(6)
      color: Color.menu.background
      borderSpec: Border.localOrSurfaceSpec("menu", "border",
        Color.menu.border, Color.menu.border, Math.max(1, Style.space(2)))
      padding: Style.spacing.controlGap
      width: Style.space(260)
      height: menuContent.implicitHeight
        + menuCard.contentTopInset + menuCard.contentBottomInset
      // Beside the point rather than under it: a card whose first row sits where the click
      // landed is a click that picks that row. Kept inside the panel by its own size.
      x: Math.round(Math.max(Style.space(8),
        Math.min(menu.anchorX + Style.space(4), menu.width - menuCard.width - Style.space(8))))
      y: Math.round(Math.max(Style.space(8),
        Math.min(menu.anchorY + Style.space(4), menu.height - menuCard.height - Style.space(8))))

      ColumnLayout {
        id: menuContent
        x: menuCard.contentLeftInset
        y: menuCard.contentTopInset
        width: menuCard.width - menuCard.contentLeftInset - menuCard.contentRightInset
        spacing: 0

        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          elide: Text.ElideRight
          color: Color.menu.text
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          text: menu.title
        }

        Text {
          Layout.fillWidth: true
          Layout.topMargin: Style.space(2)
          Layout.bottomMargin: Style.space(6)
          visible: text !== ""
          textFormat: Text.PlainText
          elide: Text.ElideRight
          color: Color.menu.text
          opacity: 0.6
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          text: menu.detail
        }

        Repeater {
          model: menu.rows
          delegate: MenuRow {
            Layout.fillWidth: true
            name: modelData && modelData.icon ? String(modelData.icon) : ""
            label: modelData && modelData.label ? String(modelData.label) : ""
            highlighted: modelData && modelData.highlighted === true
            onPicked: if (modelData && typeof modelData.action === "function") modelData.action()
          }
        }
      }
    }
  }

  // One line of key hints under the list, above the loading line, which stays the
  // bottom edge of the card.
  component TrackList: ColumnLayout {
    id: view

    // The keyboard cursor scrolls the selected row into view, and a component
    // cannot see the ids of the file around it: the delegates are handed out here.
    // The four track bands are not handed out: their rows are the scroller's own
    // delegates, and the reveal reaches them by index.
    // These ids live in the scroller's header now, so they are reached through it rather
    // than through an alias, which the header's own scope does not let a component see.
    readonly property var stationRepeater: headerPart("stations")
    readonly property var suggestionRepeater: headerPart("suggestions")
    readonly property var historyRepeater: headerPart("history")
    readonly property var browseGrid: headerPart("browseGrid")
    readonly property var friendsGrid: headerPart("friendsGrid")
    readonly property var recentGrid: headerPart("recentGrid")
    // The rows as well as the cards: with the gallery off the people are rows, and
    // the cursor needs to find them by index.
    readonly property var friendRepeater: headerPart("friends")
    readonly property var recentPeopleRepeater: headerPart("recentPeople")
    readonly property var browsePlaylistRows: headerPart("browsePlaylistRows")
    readonly property var searchGrid: headerPart("searchGrid")
    readonly property var searchPlaylistRows: headerPart("searchPlaylistRows")
    readonly property var searchArtistGrid: headerPart("searchArtistGrid")
    readonly property var searchArtistRows: headerPart("searchArtistRows")

    function headerPart(name) {
      return scroller.headerItem ? scroller.headerItem.parts[name] : null
    }
    // The two fields of the status bar, which is this component's own bottom edge: the
    // panel reaches them through `activeList()`, because two bodies exist and only the
    // visible one may hold the keyboard.
    property alias searchField: searchField
    property alias filterField: filterField
    // The parts of a Flickable the cursor and the diagnostics use, so the list can
    // be a column with a header that does not scroll.
    property alias contentY: scroller.contentY
    property alias contentHeight: scroller.contentHeight
    // The item contentY counts in. Delegates are grandchildren of it at best — a
    // card in a grid, a track row in a block — so their own y is not a scroll
    // position and the reveal has to map into this before comparing.
    property Item contentRoot: scroller.contentItem
    property Item scrollerItem: scroller
    // The scrolling viewport is the inner Flickable, which is shorter than this
    // component by the sticky row above it. Scrolling maths that used the component's
    // own height was off by exactly that much and left the last row half hidden.
    property alias viewHeight: scroller.height

    Layout.fillWidth: true
    Layout.fillHeight: true
    visible: root.signedIn
    spacing: Style.space(4)

    // A gallery fills the list across, and it fills it down as well: the cards take the
    // width the columns give them and the gap between rows grows until a whole number
    // of rows fits the room. Nothing is cut by the bottom edge, and no strip of
    // background is left over to be filled with nothing.
    property bool isTrackList: true
    // The lists this body draws: the plan's while it is the shape on screen, the empty
    // answer while it is the hidden one. Every model below reads this, so the hidden body
    // builds no rows and the visible body is not built twice.
    readonly property var lists: root.listsFor(view)
    // The one band of rows a page hands to the scroller: the queue on the queue page,
    // the catalog page's tracks, an open playlist's tracks, or the search's results.
    // Everything else on the page is the scroller's header, so the list builds only the
    // rows the viewport shows and a thousand-track queue costs the same as ten.
    readonly property string trackKind: ListShape.trackKindOf(root.listPlan())
    readonly property var trackModel: view.trackKind === ""
      ? []
      : (view.lists[view.trackKind] || [])
    // The first row the viewport shows, asked of the list itself: the header's height and
    // the row's pitch are the list's business, and a partially visible top row is still
    // visible. Arithmetic skipped that row and had to know the gap between header and rows.
    function firstVisibleTrack() {
      if (scroller.count <= 0 || scroller.contentY <= 0) return 0
      var index = scroller.indexAt(0, scroller.contentY + 0.5)
      // A viewport that starts inside the gap between two rows has no item at that
      // point, and the row that is actually visible is the one after the gap.
      if (index < 0) index = scroller.indexAt(0, scroller.contentY + scroller.spacing + 0.5)
      return index < 0 ? 0 : index
    }
    // Where the list can scroll: contentY is the header's top at its lowest, negative
    // by the header's height — the view lays the header out above the content origin,
    // so the top of the page is `-headerHeight`, not zero. Clamping at zero scrolled
    // the header off on the first wheel notch upwards; Qt's own bounds stop at that
    // negative end, and so does this.
    function scrollTo(y) {
      // `originY` is the header's top — negative by the header's height; the content
      // ends a viewport above `contentHeight`, measured from that same origin, so the
      // bottom is `contentHeight - height + originY`, and anything past it is a strip of
      // background under the last row.
      var minY = scroller.originY
      var maxY = Math.max(minY, scroller.contentHeight - scroller.height + minY)
      scroller.contentY = Math.max(minY, Math.min(maxY, y))
    }
    // A row of the model, not a delegate built by a repeater: the scroller is asked to
    // show it, the row it built is nudged inside the margin, and the scroll is clamped
    // into the range the header gives it.
    function revealTrack(index) {
      if (index < 0 || index >= scroller.count) return
      scroller.positionViewAtIndex(index, ListView.Contain)
      var row = scroller.itemAtIndex(index)
      if (!row) return
      var margin = Style.space(6)
      var target = scroller.contentY
      var screenTop = row.y - target
      if (screenTop < margin) target = row.y - margin
      else if (screenTop + row.height + margin > scroller.height)
        target = row.y + row.height + margin - scroller.height
      scrollTo(target)
    }
    // What sits in the scroll above the grid: the air under the heading. The grid's own
    // `y` is its parent's, not a scroll position, so it is mapped into the content item
    // — the same mapping the cursor reveal does. The sections used to stand here, and
    // at a hundred pixels they were the reason a gallery could not align with either
    // edge of the scroll.
    readonly property real galleryRowOffset: {
      var gallery = activeGallery()
      if (!gallery) return 0
      // From the header's own top: the air under the heading is the distance down
      // from there to the grid. Not the content item — the header sits at a negative
      // y inside it, so every band in the header maps below zero there and this answer
      // would be a constant zero. The header is its own component, so its id is not in
      // this scope: ask the scroller for the item it created.
      var header = scroller.headerItem
      if (!header) return 0
      var top = gallery.mapToItem(header, 0, 0).y
      return top > 0 ? top : 0
    }
    // The height the scroller would take if it simply filled the column: what is left
    // of the column after the sticky heading, its separator and the section chips.
    readonly property real roomHeight: {
      var used = 0
      var chrome = 0
      for (var i = 0; i < children.length; i++) {
        var child = children[i]
        if (!child.visible || child === scroller) continue
        // The measured height, not the implicit one: a Flickable has no implicit height
        // at all, and the section chips are exactly that — a row of buttons that scroll
        // sideways. Counting it as zero made the room a row too big.
        used += Math.max(child.implicitHeight, child.height)
        chrome++
      }
      // One gap between each of those and its neighbour, the scroller included.
      return Math.max(0, view.height - used - chrome * spacing)
    }
    // The gallery's size, as a value that changes when there is something new to align.
    readonly property string gallerySignature: {
      var gallery = activeGallery()
      if (!gallery) return ""
      return [gallery.plan.columns, gallery.plan.cellRows,
        Math.round(gallery.plan.cellWidth), Math.round(gallery.captionBlock)].join(":")
    }
    // Infinite scroll for search and for a person's audio: when the viewport comes
    // within half a screen of the end, ask for the next offset page. The «Ещё» button
    // under the list is the same call, kept for a click that does not need a scroll. A
    // person's playlists are not paged — the backend walks VK's offsets and answers with
    // all of them — so the only thing growing here is their tracks. Only the active body
    // may answer: the other one is a full copy of this list with the same aliases.
    function maybeLoadMore() {
      if (view !== root.activeList()) return
      if (root.openPlaylist !== null) return
      var person = root.view === "browse" && root.browseSlug === "person"
      if (person) {
        // The playlists band arrives whole, so only the tracks tab has more to fetch.
        if (root.personTab !== "tracks") return
        if (!root.personTracksMore || session.loading("personTracksMore")) return
      } else {
        if (root.view !== "search") return
        if (!root.tracksSearch() || root.searchState !== "results") return
        if (!root.resultsMore || session.loading("searchMore")) return
      }
      // The end of the scroll, in the same origin `contentY` counts from: the header
      // sits above it, so a limit that ignored `originY` was a header too far away and
      // a page with a tall gallery never came within half a screen of it.
      var limit = scroller.contentHeight - scroller.height + scroller.originY
      if (limit > 0 && limit - scroller.contentY > Math.max(Style.space(48), scroller.height / 2)) return
      if (person) {
        root.loadPersonTracks()
        return
      }
      root.searchMoreTracks()
    }

    // The card is a fixed height, and a gallery wants it to end where a row ends. The
    // height is nudged by the leftover, once, from here — a binding from the card's
    // height to the room it gives the list would be a loop, and QML would break it at
    // the wrong moment.
    //
    // Upwards, never down: a card one row taller shows one row more, while a card cut
    // down to the rows of a short gallery would change height for every section the user
    // looks at. What does not fit is left under the last row, where it reads as air.
    function alignGallery() {
      // The room the card grows by belongs to the popup, and the popup has one list on
      // screen: the other body's copy of this list would reset it to zero every frame.
      if (view !== root.activeList()) return
      var gallery = activeGallery()
      if (!gallery || !gallery.plan.cellWidth) {
        root.setGalleryRoom(0)
        return
      }
      var block = gallery.plan.cellWidth + gallery.captionBlock
      var gap = gallery.spacing
      // Counted without what the card already grew by: asked from the current room, every
      // answer would find the next row worth asking for, and the card would climb to the
      // height of the screen one row at a time.
      var space = roomHeight - galleryRowOffset - root.galleryRoom
      var rows = gallery.plan.cellRows
      var now = GalleryFit.wholeRoom(space, block, gap, rows)
      if (now.rows < 1 || now.rows >= rows) {
        root.setGalleryRoom(0)
        return
      }
      // One row more is worth asking for: the next row needs a card and a gap, and what
      // it does not use is the height the card is missing today.
      var next = GalleryFit.wholeRoom(space + block + gap, block, gap, rows)
      root.setGalleryRoom(next.rows > now.rows ? next.height - space : 0)
    }
    onGallerySignatureChanged: Qt.callLater(alignGallery)
    onRoomHeightChanged: Qt.callLater(alignGallery)
    onGalleryRowOffsetChanged: Qt.callLater(alignGallery)
    Component.onCompleted: Qt.callLater(alignGallery)
    // A grid is on screen only when every block it sits in is: the popup holds two
    // bodies, and the one that is not showing keeps its own copy of the same ids. Only
    // an ancestor that is drawn has a row to leave whole.
    function effectiveVisible(item) {
      var node = item
      while (node && node !== root) {
        if (!node.visible) return false
        node = node.parent
      }
      return true
    }
    // The gallery that is on screen, if the list is showing one: the cursor walks one
    // list at a time, and only a grid that is drawn has a row to leave whole.
    function activeGallery() {
      var grids = [browseGrid, searchGrid, friendsGrid, recentGrid]
      for (var i = 0; i < grids.length; i++) {
        var gallery = grids[i]
        // Visibility, not size: the gallery's own width comes from the room this list
        // gives it, and asking for that width here would make the two bindings a loop.
        if (gallery && effectiveVisible(gallery)) return gallery
      }
      return null
    }

    // The sections are a way around the catalog, not part of what the list holds. Kept
    // in the scroll they scrolled away, and their hundred pixels stood between the top
    // of the list and the first card — which is what made a gallery align with neither
    // edge of the scroll once the cursor moved. Out here they are always reachable, and
    // the grid starts at the same place whatever the section shows.
    //
    // It is a bar of cells like the one at the top of the card: flush, square, from the
    // card's edge to its edge, with no inset of its own — and the two cells that choose
    // how a list of playlists is drawn at its right end. They belong here rather than up
    // there: they say how THIS list is drawn, and they sit where the list starts.
    // The bar over the list, framed by the same rule that closes the player: one line
    // above the cells and one under them, both flush with them. A gap between a rule and
    // the cells it separates makes the rule look like the bottom border of the block
    // above rather than the top of this one.
    ColumnLayout {
      id: sectionBand
      Layout.fillWidth: true
      spacing: 0

      PanelSeparator { Layout.fillWidth: true; foreground: root.textColor }

      RowLayout {
        id: sectionBar
        Layout.fillWidth: true
        spacing: 0
        // The catalog's sections in the browse view, the two kinds of answer a search can
        // give in the search view, and at the right either way the two cells that choose how
        // a list of playlists is drawn. Both kinds of content are cells of this one bar, so
        // the bar is flush with the card and neither of them carries a margin of its own.
        //
        // The bar does not go away when a playlist is opened: it is where this list says
        // what it is, so it is also where the list says how to leave, and a bar that
        // disappears leaves the reader looking for the way out in a corner.
        visible: root.view === "browse" || root.view === "search" || root.view === "queue"
          || root.view === "settings"

        // The way out of a playlist or a person's page, at the bar's own left end. A
        // playlist opened from the search results is a playlist all the same: the search
        // field steps aside while it is up, so a bar that left the cell to the browse view
        // left the search with no field and no way out of it — which reads as a search
        // that has lost its own field rather than as a playlist that is open.
        readonly property bool backShown: (root.view === "browse"
          && (root.openPlaylist !== null || root.browseSlug === "person"
            || root.browseSlug === "artist"))
          || (root.view === "search" && root.openPlaylist !== null)

        BarCell {
          visible: sectionBar.backShown
          iconText: "󰁍"
          text: root.t("Назад")
          // Where the cell lands, not which tab is showing it: a playlist opened from the
          // search comes back to the search even when it is the browse tab under it.
          tooltipText: root.browseSlug === "artist"
            ? (root.artistBackView === "search" ? root.t("К поиску")
              : (root.artistBackView === "browse" ? root.t("К разделу") : root.t("Назад")))
            : (root.openPlaylist !== null && root.playlistBackView === "search"
              ? root.t("К поиску")
              : (root.openPlaylist !== null
                ? root.t("К плейлистам")
                : root.t("К списку людей")))
          onClicked: {
            if (root.openPlaylist !== null) {
              root.closePlaylistView()
              return
            }
            if (root.browseSlug === "artist") {
              root.closeArtist()
              return
            }
            root.closePerson()
            root.browseFriends()
          }
        }

        BarDivider {
          visible: sectionBar.backShown
            && (sectionChips.visible || root.listPlan().showsPlaylists || root.view === "search")
          Layout.preferredHeight: root.barCellHeight
        }

        Flickable {
          id: sectionChips
          // Inside a playlist or on somebody's page the sections are not what this bar is
          // about: the way back is, and the chips beside it were cut off by the tools at
          // the other end — a row of section names with its tail missing reads as a
          // broken bar, not as a way in.
          visible: root.view === "browse" && root.openPlaylist === null
            && root.browseSlug !== "person" && root.browseSlug !== "artist"
          Layout.fillWidth: true
          Layout.preferredHeight: sectionChipRow.height
          contentWidth: sectionChipRow.width
          clip: true
          boundsBehavior: Flickable.StopAtBounds

          // The sections as cells of a bar, the way the views at the top of the card are
          // drawn — square, flush, the one in use filled — and without icons, because a
          // section's name is the whole of it.
          Row {
            id: sectionChipRow
            spacing: 0

            // The chips share the bar between them, and the row always ends on the card's
            // edge: the division itself is `BarShares.widths`, where the arithmetic is tested.
            //
            // Measured on the cells themselves: `implicitWidth` is what a label asks for, and
            // it is the same number the cell would take if nothing shared the bar. The row's
            // Repeater is a child of this row too, and asks for nothing — the division keeps
            // its share out of the bar, so the chips take the whole width.
            readonly property var needs: {
              var out = []
              for (var i = 0; i < children.length; i++) out.push(children[i].implicitWidth)
              return out
            }
            readonly property var shares: BarShares.widths(sectionChipRow.needs, sectionChips.width)
            function cellWidth(index) {
              return index < shares.length ? Math.max(1, shares[index]) : 1
            }

            // First, and deliberately: choosing a person is a way in, not a
            // section, and it must not hide behind a scrolling row.
            BarCell {
              width: sectionChipRow.cellWidth(0)
              text: root.t("Люди")
              selected: root.effectiveBrowse() === "friends" || root.effectiveBrowse() === "person"
              tooltipText: root.t("Друзья и любой человек по ссылке — их плейлисты")
              onClicked: root.browseFriends()
            }

            // The saved playlists, beside «Люди» and for the same reason: a way in of the
            // panel's own, not a catalog section that the «Разделы» settings may hide.
            BarCell {
              width: sectionChipRow.cellWidth(1)
              text: root.t("Избранное")
              selected: root.effectiveBrowse() === "favorites"
              tooltipText: root.t("Плейлисты, сохранённые в мою музыку")
              onClicked: root.browseFavorites()
            }

            Repeater {
              model: root.visibleSections()
              delegate: BarCell {
                width: sectionChipRow.cellWidth(index + 2)
                text: modelData ? (root.sectionName(root.sourceSlug(modelData)) || String(modelData.title || "")) : ""
                selected: modelData ? root.sourceSlug(modelData) === root.effectiveBrowse() : false
                onClicked: if (modelData) {
                  root.browseSource(root.sourceSlug(modelData))
                  root.focusList()
                }
              }
            }
          }
        }

        // What fills the queue, drawn as cells of this bar like everything else that is a
        // choice: two stretched cells with their labels in the middle, flush with the card
        // and with nothing above or below them. As buttons in the scrolled column they were
        // rounded pills inset from the card, in a panel where nothing else is.
        BarCell {
          visible: root.view === "queue"
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          Layout.preferredHeight: root.barCellHeight
          text: root.t("Моя музыка")
          tooltipText: root.t("Список раздела, без воспроизведения")
          onClicked: root.openSection("all")
        }

        Repeater {
          model: root.view === "queue"
            ? root.sources.filter(function(s) { return s.url.indexOf("section=updates") !== -1 })
            : []
          delegate: BarCell {
            Layout.fillWidth: true
            Layout.preferredWidth: 0
            Layout.minimumWidth: 0
            Layout.preferredHeight: root.barCellHeight
            text: modelData ? modelData.title : ""
            tooltipText: root.t("Список раздела, без воспроизведения")
            // The slug, not the catalog id: the section this cell opens has to be the same
            // one its chip in the browse bar opens, or the two ways in give two pages.
            onClicked: if (modelData) root.openSection(root.sourceSlug(modelData))
          }
        }

        // The tools keep to the bar's far end when there are no chips to push them there:
        // a bar whose contents hug its left edge and stop reads as a bar with a hole in it.
        Item {
          // Only when nothing else in the bar fills it: inside a playlist or on somebody's
          // page, where the way back is the whole of the left side. In the queue and in the
          // search view the cells themselves are what fills the width, and a spacer among
          // them would squeeze them into a third each. In the search view the way out of
          // a playlist shares the bar with those two cells, and the spacer would take the
          // width the switch needs.
          Layout.fillWidth: root.view === "browse" && sectionBar.backShown
          Layout.preferredWidth: 0
          Layout.preferredHeight: 1
        }

        // What a search can answer with: equal thirds of what the tools leave, because
        // a switch of equal cells reads as a choice between things, where cells hugging
        // their labels read as buttons.
        BarCell {
          visible: root.view === "search"
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          Layout.preferredHeight: root.barCellHeight
          text: root.t("Треки")
          selected: root.searchMode === "tracks"
          onClicked: root.setSearchMode("tracks")
        }

        BarCell {
          visible: root.view === "search"
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          Layout.preferredHeight: root.barCellHeight
          text: root.t("Плейлисты")
          selected: root.searchMode === "playlists"
          tooltipText: root.t("Искать плейлисты других людей")
          onClicked: root.setSearchMode("playlists")
        }

        BarCell {
          visible: root.view === "search"
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          Layout.preferredHeight: root.barCellHeight
          text: root.t("Исполнители")
          selected: root.searchMode === "artists"
          tooltipText: root.t("Искать треки исполнителя или его карточку")
          onClicked: root.setSearchMode("artists")
        }

        // The three pages of the settings, as cells of the same bar that chooses a section:
        // the rule between groups is gone with its job, and the cell in use is the fill the
        // rest of the panel uses for «this is where you are».
        BarCell {
          visible: root.view === "settings"
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          Layout.preferredHeight: root.barCellHeight
          text: root.t("Аккаунт")
          selected: root.settingsTab === "account"
          onClicked: root.settingsTab = "account"
        }

        BarCell {
          visible: root.view === "settings"
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          Layout.preferredHeight: root.barCellHeight
          text: root.t("Бар")
          selected: root.settingsTab === "bar"
          onClicked: root.settingsTab = "bar"
        }

        BarCell {
          visible: root.view === "settings"
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          Layout.preferredHeight: root.barCellHeight
          text: root.t("Воспроизведение")
          selected: root.settingsTab === "playback"
          onClicked: root.settingsTab = "playback"
        }

        // Only where something has two representations: «Моя музыка» is a hundred tracks
        // and no playlists, so neither these two cells nor their keys may claim otherwise.
        BarDivider {
          visible: root.listPlan().showsPlaylists
          Layout.preferredHeight: root.barCellHeight
        }

        BarCell {
          visible: root.listPlan().showsPlaylists
          Layout.preferredWidth: root.barCellHeight
          Layout.preferredHeight: root.barCellHeight
          horizontalPadding: 0
          iconText: "󰕳"
          selected: root.gridView
          tooltipText: root.t("Галерея обложек")
          onClicked: root.setPlaylistView("grid")
        }

        BarCell {
          visible: root.listPlan().showsPlaylists
          Layout.preferredWidth: root.barCellHeight
          Layout.preferredHeight: root.barCellHeight
          horizontalPadding: 0
          iconText: "󰉹"
          selected: !root.gridView
          tooltipText: root.t("Список")
          onClicked: root.setPlaylistView("list")
        }
      }

      // «Моя музыка» holds two bands — the user's playlists and the liked tracks — and
      // these two cells choose which one the list below shows. They sit in the band rather
      // than in the scroll for the reason the sections do: the choice is how this list is
      // drawn, and it stays where it is while the rows move. Equal widths, the way the
      // artist page's two tabs and the settings' three are drawn.
      PanelSeparator {
        Layout.fillWidth: true
        foreground: root.textColor
        visible: myMusicBar.visible
      }

      RowLayout {
        id: myMusicBar
        Layout.fillWidth: true
        spacing: 0
        // Only on the page's own band, and only when no playlist is open over it: an
        // opened playlist replaces this list, and a tab for a band that is not there is a
        // control that does nothing.
        visible: root.view === "browse" && root.browseSlug === "all"
          && root.openPlaylist === null

        BarCell {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          Layout.preferredHeight: root.barCellHeight
          text: root.myMusicTabLabel("playlists")
          selected: root.myMusicTab === "playlists"
          onClicked: root.setMyMusicTab("playlists")
        }

        BarCell {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          Layout.preferredHeight: root.barCellHeight
          text: root.myMusicTabLabel("tracks")
          selected: root.myMusicTab === "tracks"
          onClicked: root.setMyMusicTab("tracks")
        }
      }

      // A person's page holds two bands — their playlists and their own audio — and these
      // two cells choose which one the list under them shows. The counts are in the labels,
      // the way VK draws the same choice: «Плейлисты · 3», «Треки · 101».
      PanelSeparator {
        Layout.fillWidth: true
        foreground: root.textColor
        visible: personTabs.visible
      }

      RowLayout {
        id: personTabs
        Layout.fillWidth: true
        spacing: 0
        // Only on a person's page, and only when no playlist is open over it: an opened
        // playlist replaces this list, and a tab for a band that is not there is a control
        // that does nothing.
        visible: root.view === "browse" && root.browseSlug === "person"
          && root.openPlaylist === null

        BarCell {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          Layout.preferredHeight: root.barCellHeight
          text: root.personTabLabel("playlists")
          selected: root.personTab === "playlists"
          onClicked: root.setPersonTab("playlists")
        }

        BarCell {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.minimumWidth: 0
          Layout.preferredHeight: root.barCellHeight
          text: root.personTabLabel("tracks")
          selected: root.personTab === "tracks"
          onClicked: root.setPersonTab("tracks")
        }
      }

      // Closing the band, and only when the cells are there to close:
      // the rule above is the player's own edge in every other view.
      PanelSeparator {
        Layout.fillWidth: true
        foreground: root.textColor
        visible: sectionBar.visible
      }
    }

    // The friends page's way in, in the shape the search's field has: one line of the card
    // with a field at its left end and the cell that acts on it at its right.
    RowLayout {
      id: personBar
      Layout.fillWidth: true
      spacing: 0
      visible: root.view === "browse" && root.openPlaylist === null
        && root.browseSlug === "friends" && !root.filtering

      TextField {
        id: personField
        Layout.fillWidth: true
        Layout.preferredHeight: root.topBarHeight
        Layout.alignment: Qt.AlignVCenter
        background: null
        horizontalPadding: root.cardInset
        verticalPadding: 0
        foreground: root.textColor
        placeholderTextColor: root.dim
        placeholderText: root.t("Ссылка, id или имя друга")
        text: root.personQuery
        onTextChanged: root.personQuery = text
        onAccepted: root.openPersonFromField()
      }

      BarDivider {
        visible: root.personQuery.trim() !== ""
        Layout.preferredHeight: root.topBarHeight
      }

      BarCell {
        id: personGo
        visible: root.personQuery.trim() !== ""
        Layout.preferredHeight: root.topBarHeight
        text: root.t("Открыть")
        onClicked: root.openPersonFromField()
      }
    }

    PanelSeparator {
      Layout.fillWidth: true
      foreground: root.textColor
      visible: personBar.visible
    }

    // The query field, directly under the bar that chooses what it searches within. The
    // search is the one view whose own text belongs at the top of the list rather than in
    // the line that describes it: every other view's line is a filter over somebody else's
    // answer, this one's is the answer's question.
    RowLayout {
      id: queryBar
      Layout.fillWidth: true
      spacing: 0
      visible: root.view === "search" && root.openPlaylist === null && !root.filtering

      TextField {
        id: searchField
        Layout.fillWidth: true
        Layout.preferredHeight: root.topBarHeight
        Layout.alignment: Qt.AlignVCenter
        background: null
        horizontalPadding: root.cardInset
        verticalPadding: 0
        foreground: root.textColor
        placeholderTextColor: root.dim
        placeholderText: root.t("Артист, трек, альбом")
        text: root.query
        // Two-way in one direction only: the field follows the query, and a keystroke
        // writes it back. The stored query is what the commands use, which is why the
        // missing half of this pair left searching silently doing nothing.
        onTextChanged: {
          if (text !== root.query) root.query = text
          suggestTimer.restart()
          searchTimer.restart()
        }
        // Enter is not handled here: the panel's key catcher owns it, and two handlers meant
        // the field re-ran the search first, which reset the list selection before Enter
        // could play it. Esc drops the focus and nothing else.
        Keys.onEscapePressed: function(event) {
          root.focusList()
          event.accepted = true
        }
        // The field takes the keyboard when the tab opens, so the two keys that walk the
        // tabs must keep working from an empty one: a field with nothing in it is a place to
        // type, not a mode, and a `]` that types itself into the query traps the keyboard
        // here for good. Tab hands the keyboard to the list.
        Keys.onPressed: function(event) {
          if (root.query.length === 0 && (event.text === "]" || event.text === "[")) {
            root.cycleView(event.text === "]" ? 1 : -1)
            event.accepted = true
            return
          }
          if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
            root.focusList()
            event.accepted = true
          }
        }
      }

      BarDivider {
        visible: root.query.length > 0
        Layout.preferredHeight: root.topBarHeight
      }

      BarCell {
        visible: root.query.length > 0
        Layout.preferredWidth: root.topBarHeight
        Layout.preferredHeight: root.topBarHeight
        horizontalPadding: 0
        iconText: "󰅖"
        tooltipText: root.t("Очистить")
        onClicked: {
          root.clearSearch()
          root.activeField().forceActiveFocus()
        }
      }
    }

    PanelSeparator {
      Layout.fillWidth: true
      foreground: root.textColor
      visible: queryBar.visible
    }

    // The artists box answers in two things, and the switch says which: the songs of the
    // name (usually what a credit is clicked for), or the artist cards themselves. Two equal
    // cells, the shape the artist page's «Альбомы»/«Треки» already uses for a choice.
    RowLayout {
      id: artistScopeBar
      Layout.fillWidth: true
      spacing: 0
      visible: root.view === "search" && root.openPlaylist === null && !root.filtering
        && root.searchMode === "artists"

      BarCell {
        Layout.fillWidth: true
        Layout.preferredWidth: 0
        Layout.minimumWidth: 0
        Layout.preferredHeight: root.barCellHeight
        text: root.t("Треки")
        selected: root.artistSearchScope === "tracks"
        tooltipText: root.t("Треки этого исполнителя")
        onClicked: root.setArtistSearchScope("tracks")
      }

      BarCell {
        Layout.fillWidth: true
        Layout.preferredWidth: 0
        Layout.minimumWidth: 0
        Layout.preferredHeight: root.barCellHeight
        text: root.t("Исполнители")
        selected: root.artistSearchScope === "artists"
        tooltipText: root.t("Сами исполнители: карточки и их альбомы")
        onClicked: root.setArtistSearchScope("artists")
      }
    }

    PanelSeparator {
      Layout.fillWidth: true
      foreground: root.textColor
      visible: artistScopeBar.visible
    }

    // A page with nothing to search yet. The hint cannot be anchored to the viewport —
    // this component is a layout, and an anchored child of a layout is undefined
    // behaviour — so the room above it is a spacer, measured against the viewport the
    // scroller reports. It puts the hint in the middle of the list rather than at its
    // top-left corner, where it read as the first row of a list that had failed to load.
    Item {
      Layout.fillWidth: true
      Layout.preferredHeight: searchHint.visible
        ? Math.max(0, Math.round((scroller.height - searchHint.implicitHeight) / 2) - root.topBarHeight)
        : 0
    }

    Column {
      id: searchHint
      Layout.alignment: Qt.AlignHCenter
      width: Math.min(scroller.width - 2 * root.cardInset, Style.space(300))
      spacing: Style.space(8)
      visible: root.view === "search" && root.openPlaylist === null
        && root._queryLength < 2 && root.listPlan().lists.history.length === 0

      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: "\u{f0349}"
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.space(34)
      }

      Text {
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        textFormat: Text.PlainText
        text: root.t("Начни печатать")
        color: root.textColor
        font.family: Style.font.family
        font.pixelSize: Style.font.body
      }

      Text {
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
        text: root.t("подсказки ВК придут после паузы")
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }
    }

    ListView {
      id: scroller
      Layout.fillWidth: true
      Layout.fillHeight: true
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      spacing: Style.space(4)
      // One band of rows per page is the model; every other band of that page —
      // headings, the playlist wall, an artist card, the friends — is the header. The
      // pages used to instantiate every row of their track band through a repeater, so
      // a 200-track playlist built 200 covers before the first one was looked at.
      model: view.trackModel
      // The view owns a delegate's x and pins it to its own left edge: a row that
      // insets itself through `x` ends up flush left and short on the right, because
      // the fill's bleed is clipped at the left edge but not at the right one. So the
      // delegate spans the viewport and the row is inset inside it.
      delegate: Item {
        width: scroller.width
        height: row.height
        TrackRow {
          id: row
          width: scroller.width - 2 * root.cardInset
          x: root.cardInset
          track: modelData
          // The number of a row is its place in the queue, not in what is left of it
          // after a filter; an open playlist numbers its tracks.
          position: view.trackKind === "queue"
            ? root.indexOfItem(root.queue, modelData) + 1
            : (view.trackKind === "playlistTracks" ? index + 1 : 0)
          selected: view.trackKind === "tracks"
            ? (root.browseCursorOffset() + index) === root.cursor
            : index === root.cursor
          onActivated: root.rowAction(view.trackKind, index)
          onContextRequested: function(source, x, y) {
            var point = root.menuPoint(source, x, y)
            root.openRowMenu(modelData,
              view.trackKind === "queue" ? root.indexOfItem(root.queue, modelData) : -1,
              point.x, point.y)
          }
        }
      }
      // The wheel and the cursor both reach the end through `contentY`; a row appended
      // while the viewport is still near the end reaches it through `contentHeight`.
      onContentYChanged: view.maybeLoadMore()
      onContentHeightChanged: view.maybeLoadMore()

      // The wheel scrolls the list, a row a notch. A bare view takes the wheel with a
      // one-or-two-pixel default, which is indistinguishable from a list that does not
      // scroll at all — and the handler has to be its direct child, or Qt keeps that
      // default and never calls this one.
      WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        orientation: Qt.Vertical
        grabPermissions: PointerHandler.CanTakeOverFromAnything
        onWheel: function(event) {
          var notches = Number(event.angleDelta.y) / 120
          if (!notches) return
          view.scrollTo(scroller.contentY - notches * Style.space(48))
          event.accepted = true
        }
      }

      // A page opens at the top of its own list. The view keeps its scroll offset when
      // the content under it is replaced, and Qt clamps that offset to the bottom as soon
      // as the new page is shorter than the old one — a person's page of 73 playlists
      // opened on its last rows, which read as a list with eight. The cursor reveal still
      // wins when it has a row to show: it runs after the page has changed.
      Connections {
        target: root
        function onPageKeyChanged() { scroller.positionViewAtBeginning() }
      }

      header: Column {
      id: listColumn
      // The header's parts by slot name, for the cursor: repeaters and grids, the
      // delegates and the cards, handed out from here because a component cannot alias
      // an id it does not own.
      property var parts: ({
        stations: stationRepeater,
        suggestions: suggestionRepeater,
        history: historyRepeater,
        browseGrid: browseGrid,
        friendsGrid: friendsGrid,
        recentGrid: recentGrid,
        friends: friendRepeater,
        recentPeople: recentPeopleRepeater,
        browsePlaylistRows: browsePlaylistRows,
        searchGrid: searchGrid,
        searchPlaylistRows: searchPlaylistRows,
        searchArtistGrid: searchArtistGrid,
        searchArtistRows: searchArtistRows
      })
      // Air above the first row even when the heading above is empty: otherwise a
      // selected row's fill touches the selected tab's fill and the two read as one.
      Item { width: 1; height: Style.space(10) }

      // The scroller is the width of the card and the column inside it is inset by
      // `cardInset`: text, headings, grids and switches keep the card's own margin, and a
      // row's FILL is the one thing allowed to bleed wider than its parent — out to the
      // card's edge, which is where a selected row has to end. The bleed is paint: the
      // row itself, with its MouseArea, stays inside its parent like every other control.
      x: root.cardInset
      width: scroller.width - 2 * root.cardInset
      spacing: Style.space(4)

      // Queue: its rows are the scroller's model; only the empty answer is a band.
      Column {
        width: parent.width
        spacing: Style.space(4)
        visible: root.view === "queue"

        Text {
          visible: root.queue.length === 0 && !session.loading("queue")
          textFormat: Text.PlainText
          text: root.t("Очередь пуста. Начни с «Моя музыка».")
          color: root.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
        }
      }

      // Browsing the catalog: choose a section, then look at what it
      // holds. Sections come page by page, so «Ещё» appends the next page
      // to the list instead of replacing what is already on screen.
      Column {
        width: parent.width
        spacing: Style.space(4)
        visible: root.view === "browse" && root.openPlaylist === null

        // One artist's page. The card is the artist VK returned for the id, so the page
        // says the same thing for a click from the search and one from the player. VK's
        // artist picture is a square, so the band is one: the same picture would be a
        // crop twice as wide as it is tall, and the face would go with it.
        Column {
          width: parent.width
          spacing: Style.space(4)
          visible: root.browseSlug === "artist" && root.artist !== null

          // The picture and the name in one line. A 96 px square alone at the left edge
          // left two thirds of the card empty and said nothing: the page never named its
          // own artist outside the status line. 56 px is the header, and the name and the
          // numbers are what the rest of the line is for.
          RowLayout {
            width: parent.width
            spacing: Style.space(8)

            CoverTile {
              Layout.preferredWidth: Style.space(56)
              Layout.preferredHeight: Style.space(56)
              // Square like every other cover in the panel: the picture is the shape, and a
              // rounded frame would only be a border the image covers anyway.
              radius: 0
              inset: 0
              mark: "󰀄"
              decodeSize: Style.space(56)
              source: String(root.artist ? (root.artist.photo || "") : "")
              title: String(root.artist ? (root.artist.name || "") : "")
            }

            Column {
              Layout.fillWidth: true
              Layout.alignment: Qt.AlignVCenter
              spacing: Style.space(2)

              Text {
                width: parent.width
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                text: String(root.artist ? (root.artist.name || "") : "")
                color: root.textColor
                font.family: Style.font.family
                font.pixelSize: Style.font.heading
                font.bold: true
              }

              Text {
                width: parent.width
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                text: root.artistCounts
                color: root.dim
                font.family: Style.font.family
                font.pixelSize: Style.font.bodySmall
              }
            }
          }

          // An artist page holds two bands and shows one: the records are a wall of
          // covers, the tracks are rows. Two equal cells the way a choice is drawn
          // elsewhere in the panel — as a button, «Все треки» looked like a section that
          // was already open, and the records stayed between the click and the list.
          RowLayout {
            width: parent.width
            spacing: 0

            BarCell {
              Layout.fillWidth: true
              Layout.preferredWidth: 0
              Layout.minimumWidth: 0
              Layout.preferredHeight: root.barCellHeight
              text: root.t("Альбомы")
              selected: root.artistTab === "albums"
              tooltipText: root.t("Все альбомы и появления исполнителя")
              onClicked: root.setArtistTab("albums")
            }

            BarCell {
              Layout.fillWidth: true
              Layout.preferredWidth: 0
              Layout.minimumWidth: 0
              Layout.preferredHeight: root.barCellHeight
              text: root.t("Треки")
              selected: root.artistTab === "tracks"
              tooltipText: root.t("Популярные треки и весь список")
              onClicked: root.setArtistTab("tracks")
            }
          }

          // «Все треки» swaps the popular thirty for the whole list and carries no count,
          // because the page has not asked for the total and a made-up number is worse
          // than none. The rest of the list pages through the «Ещё» under its last row.
          Button {
            width: parent.width
            leftAlign: true
            visible: root.artistTab === "tracks" && !root.artistAllTracks
              && root.tracks.length > 0
            enabled: !session.loading("artistTracks")
            opacity: enabled ? 1.0 : 0.5
            text: root.t("Все треки")
            foreground: root.textColor
            onClicked: root.loadArtistTracks()
          }
        }

        // A person's page holds two bands under two tabs, so this heading belongs to the
        // playlists tab: on the tracks tab it would name a wall that is not there.
        PanelSectionHeader {
          text: root.t("Плейлисты")
          foreground: root.dim
          visible: root.browseSlug === "person" && root.personTab === "playlists"
            && root.playlists.length > 0
        }

        // The sections are out of the scroll (see above): the list starts with what the
        // section holds, so the gallery's first row is the list's first row.
        PlaylistGrid {
          id: browseGrid
          items: lists.playlists
          visible: root.gridView && items.length > 0
          onPicked: function(index) { root.rowAction("playlists", index) }
        }

        PlaylistRows {
          id: browsePlaylistRows
          items: root.gridView ? [] : lists.playlists
          onPicked: function(index) { root.rowAction("playlists", index) }
        }

        // A RowLayout rather than a Row: a caption in a plain Row sits at the top
        // of the line while the buttons sit in the middle of it, and the two never
        // look aligned. The caption takes the free width, so whatever follows it
        // ends up against the right edge.
        Text {
          width: parent.width
          textFormat: Text.PlainText
          wrapMode: Text.WordWrap
          visible: root.browseSlug === ""
          text: root.t("Выбери раздел: подборки, новинки, эфир.")
          color: root.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
        }

        // Friends: a photo and a name each. The field for anyone else is not in this
        // column — it is a band of the card, above the scroll, where the search's own
        // field is: one kind of field looks the same wherever the panel asks for text.
        Column {
          width: parent.width
          spacing: Style.space(4)
          visible: root.browseSlug === "friends"

          PanelSectionHeader {
            text: root.t("Друзья")
            foreground: root.dim
            visible: root.friends.length > 0
          }

          // The cards are the filtered list: with a filter on, the keyboard cursor counts
          // the cards that are drawn, so a card that is not drawn must not be in the list.
          PeopleGrid {
            id: friendsGrid
            items: root.listPlan().friendsGallery ? lists.friends : []
            visible: items.length > 0
            onPicked: function(index) { root.rowAction("friends", index) }
          }

          Repeater {
            id: friendRepeater
            model: root.listPlan().friendsGallery ? [] : lists.friends
            delegate: PersonRow {
              item: modelData
              selected: index === root.cursor
              onActivated: root.rowAction("friends", index)
            }
          }

          PanelSectionHeader {
            text: root.t("Недавние")
            foreground: root.dim
            visible: root.people.length > 0
          }

          PeopleGrid {
            id: recentGrid
            baseOffset: lists.friends.length
            items: root.listPlan().recentGallery ? lists.people : []
            visible: items.length > 0
            onPicked: function(index) { root.rowAction("people", index) }
          }

          Repeater {
            id: recentPeopleRepeater
            model: root.listPlan().recentGallery ? [] : lists.people
            delegate: PersonRow {
              item: modelData
              selected: (lists.friends.length + index) === root.cursor
              onActivated: root.rowAction("people", index)
            }
          }

          Text {
            width: parent.width
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            visible: !session.loading("friends") && root.friends.length === 0 && root.people.length === 0
            text: root.t("Список друзей пуст. Вставь ссылку на человека — например vk.com/id213706100.")
            color: root.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
          }
        }

        Repeater {
          id: stationRepeater
          // The cursor walks the filtered list, so the rows must be the same list: a raw
          // model under a filtered cursor plays the station above the one that was clicked.
          model: lists.stations
          delegate: Button {
            width: listColumn.width
            leftAlign: true
            // The accent fill is the keyboard selection; what is playing is
            // marked with a glyph, so the two never look alike.
            selected: index === root.cursor
            text: modelData
              ? ((root.onAir() && root.radioValue("id", 0) === modelData.id ? "▶  " : "")
                 + String(modelData.name || ""))
              : ""
            foreground: root.onAir() && modelData && root.radioValue("id", 0) === modelData.id
              ? Color.accent : root.textColor
            onClicked: root.rowAction("stations", index)
          }
        }

        PanelSectionHeader {
          text: root.browseSlug === "artist" && root.artistAllTracks
            ? root.t("Все треки")
            : root.browseSlug === "person"
              ? root.t("Треки")
              : root.t("Популярные треки")
          foreground: root.dim
          // The band's name is the tab's second line: «Популярные треки» until «Все
          // треки» widens it, and on a person's or an artist's page only while the
          // tracks tab is up.
          visible: ((root.browseSlug === "person" && root.personTab === "tracks")
            || (root.browseSlug === "artist" && root.artistTab === "tracks"))
            && root.tracks.length > 0
        }

      }

      // One playlist, opened: its tracks, with a way back and a way to play the
      // whole thing. Clicking a track queues the playlist from that track.
      Column {
        width: parent.width
        spacing: Style.space(4)
        // Opened from a search or from a section: the tracks replace whatever the
        // view was showing, so a click always has something to show for itself.
        visible: (root.view === "browse" || root.view === "search") && root.openPlaylist !== null

        Text {
          width: parent.width
          textFormat: Text.PlainText
          wrapMode: Text.WordWrap
          visible: session.loading("playlist") && root.playlistTracks.length === 0
          text: root.t("Открываю плейлист…")
          color: root.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
        }
      }

      // Search: suggestions while typing, results once a search has run.
      Column {
        width: parent.width
        spacing: Style.space(4)
        visible: root.view === "search" && root.openPlaylist === null

        // What was searched before, offered back while the field is empty.
        PanelSectionHeader {
          text: root.t("Недавние запросы")
          foreground: root.dim
          visible: root._queryLength < 2 && root.history.length > 0
        }

        Repeater {
          id: historyRepeater
          model: lists.history
          delegate: SuggestionRow {
            text: modelData ? String(modelData) : ""
            selected: index === root.cursor
            onClicked: root.rowAction("history", index)
          }
        }

        PanelSectionHeader {
          text: root.searchHeader
          foreground: root.dim
          visible: root.searchHeaderVisible
        }

        PlaylistGrid {
          id: searchGrid
          items: lists.foundPlaylists
          visible: root.gridView && items.length > 0
          onPicked: function(index) { root.rowAction("foundPlaylists", index) }
        }

        PlaylistRows {
          id: searchPlaylistRows
          items: root.gridView ? [] : lists.foundPlaylists
          onPicked: function(index) { root.rowAction("foundPlaylists", index) }
        }

        // The artist search answers in faces: the same cards as the friends page, for the
        // same reason - choosing an artist is picking a portrait.
        PeopleGrid {
          id: searchArtistGrid
          items: root.gridView ? lists.artists : []
          visible: items.length > 0
          onPicked: function(index) { root.rowAction("artists", index) }
        }

        Repeater {
          id: searchArtistRows
          model: root.gridView ? [] : lists.artists
          delegate: PersonRow {
            item: modelData
            selected: index === root.cursor
            onActivated: root.rowAction("artists", index)
          }
        }

        Button {
          width: listColumn.width
          leftAlign: true
          visible: root.searchMode === "artists" && root.artistSearchScope === "artists"
            && root.searchState === "results" && root.artistsMore
          enabled: !session.loading("artistsMore")
          opacity: enabled ? 1.0 : 0.5
          text: root.t("Ещё")
          foreground: root.textColor
          onClicked: root.searchMoreArtists()
        }

        Repeater {
          id: suggestionRepeater
          model: lists.suggestions
          delegate: SuggestionRow {
            text: modelData ? String(modelData) : ""
            selected: index === root.cursor
            onClicked: root.rowAction("suggestions", index)
          }
        }

      }

      // Settings. Every preference here lives in the backend: the widget only
      // sends the new value and re-reads the status, so the daemon stays the
      // one place that knows how the plugin behaves. The account block above
      // the preferences is not a preference — it reads and changes sessions.
      //
      // Three pages rather than one column with a rule between each group: the rules were
      // the only thing saying where a group ended, and the bar of cells says it without a
      // line — the same bar that chooses a section or the kind of search answer. «Аккаунт»
      // reads and changes sessions, «Бар» is what the row shows, and «Воспроизведение» is
      // what happens between one track and the next.
      // Without the daemon there is no schema and no place to write a value to, so the page
      // says so rather than drawing controls over empty ranges. The status line already
      // carries the refusal; this is the page's own answer.
      Text {
        width: parent.width
        visible: root.view === "settings" && !root.schemaReady
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        text: root.t("Настройки недоступны: нет ответа от сервиса")
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
      }

      Column {
        width: parent.width
        spacing: Style.spacing.controlGap
        visible: root.view === "settings" && root.schemaReady

        Column {
          width: parent.width
          spacing: Style.spacing.controlGap
          visible: root.settingsTab === "account"

          PanelSectionHeader { text: root.t("Аккаунты"); foreground: root.dim }

          AccountsBlock { width: parent.width }

          // Eight names never fit one row, and a row that scrolls is a row nobody scrolls.
          // One line with the current language, the rest behind a click.
          Dropdown {
            width: parent.width
            label: root.t("setting:language")
            value: root.language
            options: root.choiceOptions("language")
            foreground: root.textColor
            onChanged: function(value) { root.setPreference("language", value) }
          }
        }

        Column {
          width: parent.width
          spacing: Style.spacing.controlGap
          visible: root.settingsTab === "bar"

          // The bar's own cells, before what they show: which places the popup can be in.
          // Two at the least, and a cell that is already in use cannot take the count below
          // two — it greys out rather than swallowing the click.
          PanelSectionHeader { text: root.t("setting:panelTabs"); foreground: root.dim }

          Row {
            spacing: Style.space(6)

            Repeater {
              model: [
                { key: "queue", label: root.t("Очередь") },
                { key: "browse", label: root.t("Обзор") },
                { key: "search", label: root.t("Поиск") }
              ]
              delegate: ChipToggle {
                text: modelData.label
                on: root.panelTabShown(modelData.key)
                enabled: root.canTogglePanelTab(modelData.key)
                opacity: enabled ? 1.0 : 0.4
                onClicked: root.togglePanelTab(modelData.key)
              }
            }
          }

          // The same idea one bar down: which of VK's sections the browse bar offers. The
          // chips are the catalogue's, so they arrive with it — and «Люди» is not among
          // them, because it is the way in to people rather than a section.
          PanelSectionHeader { text: root.t("setting:hiddenSections"); foreground: root.dim }

          Text {
            visible: root.sources.length === 0
            text: root.t("Разделы ещё не загружены")
            color: root.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }

          Flow {
            width: parent.width
            spacing: Style.space(6)

            Repeater {
              model: root.sources
              delegate: ChipToggle {
                property string slug: modelData ? root.sourceSlug(modelData) : ""
                text: modelData
                  ? (root.sectionName(slug) || String(modelData.title || ""))
                  : ""
                on: root.sectionShown(slug)
                enabled: root.canToggleSection(slug)
                opacity: enabled ? 1.0 : 0.4
                onClicked: root.toggleSection(slug)
              }
            }
          }

          PanelSectionHeader { text: root.t("Строка в баре"); foreground: root.dim }

          ToggleRow { label: root.t("setting:showArtwork"); key: "showArtwork"; on: root.prefs.showArtwork !== false }
          ToggleRow { label: root.t("setting:showTitle"); key: "showTitle"; on: root.prefs.showTitle !== false }
          ToggleRow { label: root.t("setting:showArtist"); key: "showArtist"; on: root.prefs.showArtist !== false }
          ToggleRow { label: root.t("setting:showControls"); key: "showControls"; on: root.prefs.showControls !== false }
          ToggleRow { label: root.t("setting:showProgress"); key: "showProgress"; on: root.prefs.showProgress !== false }
          ToggleRow { label: root.t("setting:showTime"); key: "showTime"; on: root.prefs.showTime === true }
          ToggleRow { label: root.t("setting:showLike"); key: "showLike"; on: root.prefs.showLike === true }

          ChoiceRow {
            label: root.t("setting:coverShape")
            key: "coverShape"
            value: String(root.prefs.coverShape || "rounded")
            options: root.choiceOptions("coverShape")
          }

          ChoiceRow {
            label: root.t("setting:longTitleMode")
            key: "longTitleMode"
            value: String(root.prefs.longTitleMode || "scroll")
            options: root.choiceOptions("longTitleMode")
          }

          Column {
            width: parent.width
            spacing: Style.space(4)
            // Both matter only while the label scrolls.
            opacity: root.barLongTitle === "scroll" ? 1.0 : 0.4

            Text {
              text: root.t("setting:marqueePauseMs")
              color: root.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            Row {
              id: pauseRow
              width: parent.width
              spacing: Style.space(8)

              PanelSlider {
                width: parent.width - pauseLabel.width - Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                minimum: root.spec("marqueePauseMs").min
                maximum: root.spec("marqueePauseMs").max
                step: root.spec("marqueePauseMs").step
                integer: true
                enabled: root.barLongTitle === "scroll"
                value: root.marqueePause
                bar: root.bar
                onReleased: function(value) { root.setPreference("marqueePauseMs", Math.round(value)) }
              }

              Text {
                id: pauseLabel
                width: 62
                text: root.marqueePause + " мс"
                horizontalAlignment: Text.AlignRight
                anchors.verticalCenter: parent.verticalCenter
                color: root.dim
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }
            }
          }

          Column {
            width: parent.width
            spacing: Style.space(4)
            opacity: root.barLongTitle === "scroll" ? 1.0 : 0.4

            Text {
              text: root.t("setting:marqueeSpeed")
              color: root.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            Row {
              id: speedRow
              width: parent.width
              spacing: Style.space(8)

              PanelSlider {
                width: parent.width - speedLabel.width - Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                minimum: root.spec("marqueeSpeed").min
                maximum: root.spec("marqueeSpeed").max
                step: root.spec("marqueeSpeed").step
                integer: true
                enabled: root.barLongTitle === "scroll"
                value: root.marqueeSpeed
                bar: root.bar
                onReleased: function(value) { root.setPreference("marqueeSpeed", Math.round(value)) }
              }

              Text {
                id: speedLabel
                width: 62
                text: root.marqueeSpeed + " px/с"
                horizontalAlignment: Text.AlignRight
                anchors.verticalCenter: parent.verticalCenter
                color: root.dim
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }
            }
          }

          Column {
            width: parent.width
            spacing: Style.space(4)

            Text {
              text: root.t("setting:labelWidth")
              color: root.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            RowLayout {
              width: parent.width
              spacing: 0

              Repeater {
                model: [
                  { value: 120, label: root.t("Узкая") },
                  { value: 180, label: root.t("Обычная") },
                  { value: 260, label: root.t("Широкая") }
                ]
                delegate: BarCell {
                  Layout.fillWidth: true
                  Layout.preferredWidth: 0
                  Layout.minimumWidth: 0
                  Layout.preferredHeight: root.barCellHeight
                  text: modelData ? String(modelData.label) : ""
                  selected: (Number(root.prefs.labelWidth) || 180) === (modelData ? modelData.value : -1)
                  onClicked: if (modelData) root.setPreference("labelWidth", modelData.value)
                }
              }
            }

            Row {
              width: parent.width
              spacing: Style.space(8)

              PanelSlider {
                width: parent.width - widthLabel.width - Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                minimum: root.spec("labelWidth").min
                maximum: root.spec("labelWidth").max
                step: root.spec("labelWidth").step
                integer: true
                value: Number(root.prefs.labelWidth) || 180
                bar: root.bar
                onReleased: function(value) { root.setPreference("labelWidth", Math.round(value)) }
              }

              Text {
                id: widthLabel
                width: 46
                text: (Number(root.prefs.labelWidth) || 180) + " px"
                horizontalAlignment: Text.AlignRight
                anchors.verticalCenter: parent.verticalCenter
                color: root.dim
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }
            }
          }

          // Out of the column's inset and across the card: see the heading separator.

          PanelSectionHeader { text: root.t("Попап"); foreground: root.dim }

          ChoiceRow {
            label: root.t("setting:popupView")
            key: "popupView"
            value: String(root.prefs.popupView || "compact")
            options: root.choiceOptions("popupView")
          }

          // Out of the column's inset and across the card: see the heading separator.
        }

        Column {
          width: parent.width
          spacing: Style.spacing.controlGap
          visible: root.settingsTab === "playback"

          PanelSectionHeader { text: root.t("Воспроизведение"); foreground: root.dim }

          ToggleRow {
            label: root.t("setting:prefetchEnabled")
            key: "prefetchEnabled"
            on: root.prefs.prefetchEnabled !== false && root.prefs.cacheEnabled !== false
            dim: root.prefs.cacheEnabled === false
          }

          Text {
            text: root.t("setting:restoreQueue")
            color: root.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }

          Row {
            spacing: Style.space(6)

            ChipToggle { text: root.t("setting:restoreQueue"); key: "restoreQueue"; on: root.prefs.restoreQueue !== false }
            ChipToggle { text: root.t("setting:restorePosition"); key: "restorePosition"; on: root.prefs.restorePosition !== false }
            ChipToggle { text: root.t("setting:restoreVolume"); key: "restoreVolume"; on: root.prefs.restoreVolume !== false }
          }

          // Out of the column's inset and across the card: see the heading separator.

          PanelSectionHeader { text: root.t("Уведомления"); foreground: root.dim }

          ChoiceRow {
            label: root.t("setting:notifications")
            key: "notifications"
            value: String(root.prefs.notifications || "off")
            options: root.choiceOptions("notifications")
          }

          // Out of the column's inset and across the card: see the heading separator.

          PanelSectionHeader { text: root.t("Кеш"); foreground: root.dim }

          ToggleRow {
            label: root.t("setting:cacheEnabled")
              + root.megabytes(root.status.cache ? root.status.cache.bytes : 0)
              + " из " + root.megabytes(root.status.cache ? root.status.cache.limit_bytes : 0)
              + (root.status.cache && root.status.cache.files ? root.t(" · файлов ") + root.status.cache.files : "")
            key: "cacheEnabled"
            on: root.prefs.cacheEnabled !== false
          }

          Row {
            width: parent.width
            spacing: Style.space(8)
            visible: root.prefs.cacheEnabled !== false

            Text {
              text: root.t("setting:cacheLimitMb")
              anchors.verticalCenter: parent.verticalCenter
              color: root.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            PanelSlider {
              width: parent.width - 150
              anchors.verticalCenter: parent.verticalCenter
              minimum: root.spec("cacheLimitMb").min
              maximum: root.spec("cacheLimitMb").max
              step: root.spec("cacheLimitMb").step
              integer: true
              value: Number(root.prefs.cacheLimitMb) || 256
              bar: root.bar
              onReleased: function(value) { root.setPreference("cacheLimitMb", Math.round(value)) }
            }

            Text {
              text: (Number(root.prefs.cacheLimitMb) || 256) + " МБ"
              anchors.verticalCenter: parent.verticalCenter
              color: root.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }
          }

          Row {
            width: parent.width
            spacing: Style.space(8)
            visible: root.prefs.cacheEnabled !== false

            Text {
              width: parent.width - clearButton.width - Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              wrapMode: Text.WordWrap
              text: root.t("Освободить место прямо сейчас")
              color: root.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            Button {
              id: clearButton
              text: root.t("Очистить кеш")
              foreground: root.textColor
              onClicked: api.request("cache", { action: "clear" }, function() { root.refresh() })
            }
          }
        }
      }

    }

    // The page's last row: the way to the next page of the band the scroller holds. It
    // belongs under the rows it describes, not in the header above them.
    footer: Column {
      width: scroller.width
      spacing: Style.space(4)

      Button {
        x: root.cardInset
        width: scroller.width - 2 * root.cardInset
        leftAlign: true
        // A section pages by the cursor VK handed back; a person's tracks tab pages by the
        // offset of the audio it already holds, and the counts say whether a page is
        // left. A person's playlists arrive whole, so this button never speaks for them
        // and stays away from their playlists tab.
        // An artist's whole list pages here too: under the last row it belongs to, not
        // in the header above a band it does not describe. So does «Моя музыка»'s track
        // page — but not while its playlists tab is on: pressed there, it would fetch
        // rows nobody asked for and that the plan then hides. A section whose page came
        // back with playlists and no rows yet still pages, so the button is the browse
        // page's, not the row band's: an open playlist covers the page and has its own.
        visible: root.view === "browse" && root.openPlaylist === null
          && (root.browseSlug === "person"
            ? (root.personTab === "tracks" && root.personTracksMore)
            : (root.browseSlug === "artist"
              ? (root.artistTab === "tracks" && root.artistAllTracks && root.artistTracksMore)
              : (root.browseSlug === "all" && root.myMusicTab !== "tracks"
                ? false
                : root.browseNext !== "")))
        enabled: root.browseSlug === "person"
          ? !session.loading("personTracksMore")
          : (root.browseSlug === "artist"
            ? !session.loading("artistTracks")
            : !session.loading("browseMore"))
        opacity: enabled ? 1.0 : 0.5
        text: root.t("Ещё")
        foreground: root.textColor
        onClicked: root.browseSlug === "person" ? root.loadPersonTracks()
          : (root.browseSlug === "artist" ? root.loadArtistTracks() : root.browseMore())
      }

      // VK hands out 300 search results per page. When one came back full this asks
      // for the next, and appends it rather than replacing the rows on screen.
      Button {
        x: root.cardInset
        width: scroller.width - 2 * root.cardInset
        leftAlign: true
        visible: view.trackKind === "results" && root.tracksSearch()
          && root.searchState === "results" && root.resultsMore
        enabled: !session.loading("searchMore")
        opacity: enabled ? 1.0 : 0.5
        text: root.t("Ещё")
        foreground: root.textColor
        onClicked: root.searchMoreTracks()
      }
    }
    }

// The status bar: what the list is showing, how much of it there is, and the two
    // things that can be done with it — under the list and behind a full-width rule.
    // It used to be a heading above the first row, which cost the list a line and made
    // the list's own state look like the first thing in the list.
    //
    // The rule and the cells are one band with nothing between them, and the cells run to
    // the card's own edge: the bar that closes the card is drawn like the one that opens
    // it — a divider before each cell that is a tool, no margins anywhere.
    ColumnLayout {
      id: statusBand
      Layout.fillWidth: true
      spacing: 0

      PanelSeparator { Layout.fillWidth: true; foreground: root.textColor }

      RowLayout {
        id: statusBar
        Layout.fillWidth: true
        Layout.preferredHeight: root.topBarHeight
        spacing: 0

        // Vim's «/»: the field takes the status line while a filter is being typed, the list
        // above shrinks to what matches, and Enter hands the keyboard back to the list.
        //
        // The field IS the line: it runs from the card's own edge to the `?` cell, so the
        // heading it replaces keeps its place, and it paints no box of its own. The bar is a
        // band of flush cells, and a rounded input sitting inside it with a margin of its own
        // was the one shape in the band that belonged somewhere else: the border landed a
        // pixel inside the card's border and the rounding cut a corner the band does not have.
        // `horizontalPadding` is the inset the heading reads from, so the first character of
        // the filter starts on the same line as the text it took over.
        TextField {
          id: filterField
          Layout.fillWidth: true
          Layout.preferredHeight: root.topBarHeight
          Layout.alignment: Qt.AlignVCenter
          visible: root.filtering
          background: null
          horizontalPadding: root.cardInset
          verticalPadding: 0
          foreground: root.textColor
          placeholderTextColor: root.dim
          placeholderText: root.t("Фильтр по списку: название или исполнитель")
          text: root.filter
          // Vim-like: «/» puts you in the field, Enter leaves it, Esc clears it.
          onVisibleChanged: if (visible) forceActiveFocus()
          onActiveFocusChanged: root.filterFocused = activeFocus
          onTextChanged: root.filter = text
          onAccepted: {
            root.filtering = false
            root.focusList()
          }
          Keys.onEscapePressed: function(event) {
            root.clearFilter()
            event.accepted = true
          }
        }

        // What the list is: «Друзья · 3 человека», «Главная · 54 трека · 3ч 44мин»,
        // «Моя музыка · загрузка…» — and a complaint from the daemon when there is one,
        // which wins the line because it is the thing the reader cannot guess.
        Text {
          Layout.fillWidth: true
          Layout.preferredWidth: 0
          Layout.leftMargin: root.cardInset
          Layout.rightMargin: Style.space(8)
          Layout.alignment: Qt.AlignVCenter
          visible: !root.filtering
          textFormat: Text.PlainText
          elide: Text.ElideRight
          text: root.statusText !== "" ? root.statusText : root.listHeading()
          color: root.statusUrgent ? Color.urgent : root.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }

        // The list's own order: one cell, a menu of the orders that fit it, and a lit glyph
        // while it is not VK's. It appears only when there is a list to order — a queue's
        // order is the order of playback, and `Sort` does not offer it.
        BarDivider { visible: root.sortScopes().length > 0; Layout.preferredHeight: root.topBarHeight }

        Item {
          visible: root.sortScopes().length > 0
          Layout.preferredWidth: root.topBarHeight
          Layout.preferredHeight: root.topBarHeight

          BarGlyph {
            id: sortGlyph
            anchors.fill: parent
            barItem: root.bar
            loading: false
            name: root.sortGlyphName()
            fillOnHover: false
            iconColor: root.sortActive() ? Color.accent : root.textColor
            tooltip: root.sortTooltip()
            onClicked: {
              var point = root.menuPoint(sortGlyph, sortGlyph.width / 2, sortGlyph.height)
              root.openSortMenu(point.x, point.y)
            }
          }
        }

        // The playlist's own two actions, on the bar where the pointer already is when the
        // list is open: the heart saves it, the dots offer the link and the same save
        // spelled out. A bar that is too narrow for all of it lets the heading elide first —
        // it is the one thing there the reader can guess.
        Item {
          visible: root.openPlaylistFollowable
          Layout.preferredWidth: root.topBarHeight
          Layout.preferredHeight: root.topBarHeight

          BarGlyph {
            anchors.fill: parent
            barItem: root.bar
            loading: false
            name: "heart"
            fillOnHover: true
            filled: root.openPlaylist !== null && root.openPlaylist.is_following === true
            iconColor: root.openPlaylist !== null && root.openPlaylist.is_following === true
              ? Color.accent : root.textColor
            tooltip: root.openPlaylist !== null && root.openPlaylist.is_following === true
              ? root.t("Убрать из моей музыки")
              : root.t("В мою музыку")
            onClicked: root.togglePlaylistFollow(root.openPlaylist)
          }
        }

        Item {
          visible: root.openPlaylist !== null
          Layout.preferredWidth: root.topBarHeight
          Layout.preferredHeight: root.topBarHeight

          BarGlyph {
            id: headerMenuGlyph
            anchors.fill: parent
            barItem: root.bar
            loading: false
            name: "ellipsis"
            fillOnHover: true
            tooltip: root.t("Ещё")
            onClicked: {
              var point = root.menuPoint(headerMenuGlyph, headerMenuGlyph.width / 2, headerMenuGlyph.height)
              root.openPlaylistMenu(root.openPlaylist, point.x, point.y)
            }
          }
        }

        BarDivider {
          visible: !root.filtering && root.listAction() !== ""
          Layout.preferredHeight: root.topBarHeight
        }

        BarCell {
          visible: !root.filtering && root.listAction() !== ""
          Layout.preferredHeight: root.topBarHeight
          text: root.listAction()
          tooltipText: root.listActionKey() === "play"
            ? root.t("Играть весь плейлист")
            : (root.listActionKey() === "clearHistory"
              ? root.t("Забыть недавние запросы")
              : root.t("Очистить очередь"))
          enabled: root.listActionKey() === "play"
            ? root.playlistTracks.length > 0
            : (root.listActionKey() === "clearHistory" ? true : root.queue.length > 0)
          opacity: enabled ? 1.0 : 0.4
          onClicked: root.runListAction()
        }

        BarDivider { Layout.preferredHeight: root.topBarHeight }

        // The key sheet's button, one more cell of the bar and the last one, so it carries
        // the card's corner the way the cell at the bar's other end does.
        BarCell {
          Layout.preferredWidth: root.topBarHeight
          Layout.preferredHeight: root.topBarHeight
          horizontalPadding: 0
          bottomRightRadius: root.cardCorner
          iconText: "?"
          tooltipText: root.t("Горячие клавиши")
          onClicked: root.hintsOpen = !root.hintsOpen
        }
      }
    }

  }

  // The key sheet the question mark opens: a sheet over the card rather than a line under
  // the list, because the line could be read at a glance and taught nothing, and because
  // the keys it could not fit are the ones a beginner needs most.
  component HintsPanel: Item {
    id: hintsPanel
    anchors.fill: parent
    visible: root.hintsOpen

    // The sheet is a dialog: the list behind it does not take clicks while it is up, which
    // is also what makes «click anywhere to close» work.
    Rectangle {
      anchors.fill: parent
      color: Color.popups.background
    }

    MouseArea {
      anchors.fill: parent
      onClicked: root.hintsOpen = false
    }

    RowLayout {
      id: hintsHeader
      anchors.top: parent.top
      anchors.left: parent.left
      anchors.right: parent.right
      height: root.barCellHeight
      spacing: 0

      Text {
        Layout.leftMargin: root.cardInset
        Layout.alignment: Qt.AlignVCenter
        textFormat: Text.PlainText
        text: root.t("Горячие клавиши")
        color: root.textColor
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.bold: true
      }

      Item { Layout.fillWidth: true }

      BarCell {
        Layout.preferredWidth: root.barCellHeight
        Layout.preferredHeight: root.barCellHeight
        horizontalPadding: 0
        iconText: "󰅖"
        tooltipText: root.t("Закрыть")
        onClicked: root.hintsOpen = false
      }
    }

    BarEdge {
      id: hintsRule
      anchors.top: hintsHeader.bottom
      anchors.left: parent.left
      anchors.right: parent.right
      visible: root.signedIn
    }

    Flickable {
      anchors.top: hintsRule.bottom
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      clip: true
      contentWidth: width
      contentHeight: hintsColumn.implicitHeight + 2 * root.cardInset
      boundsBehavior: Flickable.StopAtBounds

      Column {
        id: hintsColumn
        x: root.cardInset
        y: root.cardInset
        width: hintsPanel.width - 2 * root.cardInset
        spacing: Style.space(10)

        // Two columns, not one: nine short rows in a single column read as a manual page
        // and leave the card's lower half empty, while a pair of columns fills the sheet's
        // width and keeps every row on a line of its own. The table is short enough that
        // the eye takes both halves in at once.
        Grid {
          id: hintsGrid
          width: parent.width
          columns: 2
          columnSpacing: Style.space(20)
          rowSpacing: Style.space(9)

          Repeater {
            model: root.keyHelpRows
            delegate: RowLayout {
              required property var modelData
              // Half the sheet, minus the gutter between the two columns.
              width: (hintsGrid.width - hintsGrid.columnSpacing) / 2
              spacing: Style.space(12)

              // The keys as keys: a cap is read before the sentence beside it, and a pair
              // («j k», «[ ]») keeps two caps with a gap between them, so it says «either
              // of these» rather than one strange key. The column is a fixed width, so
              // the descriptions line up under each other instead of after each key.
              Row {
                Layout.preferredWidth: Style.space(96)
                Layout.alignment: Qt.AlignTop
                spacing: Style.space(4)

                Repeater {
                  model: String(modelData.keys || "").split(" ")
                  delegate: Rectangle {
                    id: keyCap
                    required property string modelData
                    width: keyCapLabel.implicitWidth + 2 * Style.space(6)
                    height: keyCapLabel.implicitHeight + 2 * Style.space(3)
                    radius: Style.space(4)
                    color: Style.normalFillFor(root.textColor, Color.accent)
                    border.width: 1
                    border.color: Qt.rgba(root.textColor.r, root.textColor.g, root.textColor.b, 0.28)

                    Text {
                      id: keyCapLabel
                      anchors.centerIn: parent
                      textFormat: Text.PlainText
                      text: keyCap.modelData
                      color: root.textColor
                      font.family: Style.font.family
                      font.pixelSize: Style.font.caption
                      font.bold: true
                    }
                  }
                }
              }

              Text {
                Layout.fillWidth: true
                Layout.preferredWidth: 0
                Layout.alignment: Qt.AlignTop
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                text: modelData.what
                color: root.dim
                font.family: Style.font.family
                font.pixelSize: Style.font.bodySmall
              }
            }
          }
        }
      }
    }
  }

  // The signed-out panel is one card, centered: the question is short, and a form
  // pinned to the top of an empty popup reads as a page that failed to load.
  component SignInBlock: ColumnLayout {
    Layout.fillWidth: true
    Layout.fillHeight: !root.signedIn
    spacing: Style.spacing.controlGap
    visible: !root.signedIn
    // What the popup asks before it opens: a signed-out panel is this card and nothing
    // else, so the card's own height is the panel's.
    readonly property real cardHeight: card.implicitHeight

    Item {
      Layout.fillWidth: true
      Layout.fillHeight: true

      AccountCard {
        id: card
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(parent.width, Style.space(380))
        allowCancel: false
        heading: root.t("VK Музыка")
        caption: root.t("Войдите, чтобы слушать свою музыку.")
      }
    }
  }

  // The names of what is playing, each one a link of its own. VK hands the artists over as
  // one string — «Coolio, Holy Priest, 1 World» — and a search for that whole line finds
  // nothing that any one of them wrote: a search belongs to a name, so every name is a link
  // and the commas between them are just commas (and still no link: a click on «, » is a
  // click on nothing).
  //
  // Texts and not Buttons: a name that filled in under the pointer would be a second shape
  // on a line that has always been plain type. The underline is the whole affordance, and
  // the target is the name's own band — a name forty pixels wide is a name somebody has to
  // aim at, and the clickable width stops where the drawn one does, so the empty room at the
  // end of a short line is not a link either.
  //
  // The line does not wrap: it is a caption under the title, and a block of text there would
  // push the time — or the transport beside it — off the row. When the names run out of room
  // the last of them gives up its end (`elide`) and the ones before it keep their whole
  // width: the alternative, every name cut short, is a line nobody can read at all.
  //
  // `artist` is the string as VK sent it; `otherwise` is what the line says when there is no
  // name of its own — a stream says it is on air. A line with no name behind it is not a
  // link: no underline, no hand, and nothing to search for.
  component ArtistLinks: RowLayout {
    id: artistLinks
    // The ids behind the names, when the track carries them: they are what opens the
    // artist's page instead of searching for its name.
    property var artists: []
    property string artist: ""
    property string otherwise: ""
    property color ink: root.dim
    property int fontSize: Style.font.subtitle

    // One entry per drawn piece: `name` is empty on a comma, which is what makes a segment
    // a separator rather than a link.
    readonly property var segments: {
      var parts = String(artistLinks.artist).split(",")
      var out = []
      for (var i = 0; i < parts.length; i++) {
        var name = parts[i].trim()
        if (name === "") continue
        if (out.length > 0) out.push({ "name": "", "text": ", " })
        out.push({ "name": name, "text": name })
      }
      return out
    }
    readonly property bool linked: artistLinks.segments.length > 0

    // A name is matched to its id by the same text the row drew. A legacy answer that
    // carries no ids, or a name VK spelled differently, finds nothing and searches.
    function idFor(name) {
      var wanted = String(name || "").trim().toLowerCase()
      var list = artistLinks.artists || []
      for (var i = 0; i < list.length; i++) {
        var item = list[i]
        if (!item) continue
        if (String(item.name || "").trim().toLowerCase() === wanted && String(item.id || "") !== "") {
          return String(item.id)
        }
      }
      return ""
    }

    spacing: 0
    visible: artistLinks.linked || artistLinks.otherwise !== ""

    // A stream, or a player with no track: one line that says so and goes nowhere.
    Text {
      Layout.fillWidth: true
      visible: !artistLinks.linked
      textFormat: Text.PlainText
      elide: Text.ElideRight
      text: artistLinks.otherwise
      color: artistLinks.ink
      font.family: Style.font.family
      font.pixelSize: artistLinks.fontSize
    }

    Repeater {
      model: artistLinks.segments
      delegate: Text {
        id: segment
        readonly property bool isLink: modelData.name !== ""

        // Only the last name may grow or shrink: with room to spare it takes it (a short
        // line is still read from the left), and with too little it is the one that elides.
        Layout.fillWidth: segment.isLink && index === artistLinks.segments.length - 1
        Layout.minimumWidth: 0
        Layout.preferredWidth: implicitWidth

        textFormat: Text.PlainText
        elide: Text.ElideRight
        text: modelData.text
        color: artistLinks.ink
        font.family: Style.font.family
        font.pixelSize: artistLinks.fontSize
        font.underline: segment.isLink && segmentPointer.containsMouse

        MouseArea {
          id: segmentPointer
          // The drawn name, not the room the row handed out: a link that answers where
          // nothing is written is a link that lies about its own size.
          width: Math.min(segment.width, segment.implicitWidth)
          height: segment.height
          enabled: segment.isLink
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: {
            var id = artistLinks.idFor(modelData.name)
            if (id !== "") root.openArtist(id, modelData.name)
            else root.searchArtist(modelData.name)
          }
        }

        PanelToolTip {
          visible: segment.isLink && segmentPointer.containsMouse
          text: root.t("Искать исполнителя")
        }
      }
    }
  }

  // Album art in the two sizes the popup uses. The buffering indicator lives
  // here so both sizes keep exactly the same one.
  component CoverArt: BorderSurface {
    id: coverArt
    property real size: Style.space(64)
    // A framed cover is a picture inside a rim, the way every other card in the panel
    // draws one. The compact player follows its reference and draws the picture bare:
    // no rim, no inset between the rim and the picture, square corners.
    property bool framed: true

    width: size
    height: size
    radius: coverArt.framed ? Style.spacing.labelGap : 0
    color: Style.normalFillFor(root.textColor, Color.accent)
    borderSpec: root.buffering || !coverArt.framed
      ? Border.none()
      : Border.controlSpec("normal", root.textColor, Color.accent)

    CoverTile {
      anchors.fill: parent
      anchors.margins: coverArt.framed ? Style.space(2) : 0
      radius: Math.max(0, coverArt.radius - (coverArt.framed ? Style.space(2) : 0))
      inset: 0
      decodeSize: coverArt.size
      source: root.onAir()
        ? String(root.radioValue("logo", ""))
        : (root.hasTrack && root.trackValue("thumb", "") ? root.trackValue("thumb", "") : "")
      // A player with no art names what it is playing: the artist is what the eye
      // looks for when the picture is not there.
      title: root.onAir()
        ? String(root.radioValue("name", ""))
        : (root.hasTrack ? root.trackValue("artist", "") : "")
    }

    Rectangle {
      anchors.fill: parent
      radius: parent.radius
      visible: root.buffering
      color: Util.alpha(root.panelBackground, 0.82)
    }

    Text {
      anchors.centerIn: parent
      visible: root.buffering && !root.bufferIndeterminate
      textFormat: Text.PlainText
      text: Math.round(Math.max(0, root.bufferProgress) * 100) + "%"
      color: root.textColor
      font.family: Style.font.family
      font.pixelSize: coverArt.size >= Style.space(100) ? Style.font.subtitle : Style.font.bodySmall
      font.bold: true
    }

    ProgressFrame {
      anchors.fill: parent
      visible: root.buffering
      progress: Math.max(0, root.bufferProgress)
      indeterminate: root.bufferIndeterminate
      color: Color.accent
      cornerRadius: Style.spacing.labelGap
      thickness: Math.max(2, Style.space(3))
    }
  }

  // The wide popup keeps its player to two bands at the top, laid out the way the compact
  // player lays its block out: one row holding the cover, what is playing — the title, the
  // artist, and the time on a line of its own — the transport, and the heart at the row's
  // far end; under it the seek line, with shuffle and repeat at its left and the sound at
  // its right. The transport shares the row with the title instead of buying a band of its
  // own: it is what the hand reaches for while the eye is on the title, and a band of plain
  // glyphs spent the height the list can use. Shuffle and repeat are not part of it — they
  // answer what comes after this track, not what plays now — so they sit on the row that
  // says where the track is going. The cover and the type are the compact player's own
  // sizes; the transport is the one thing bigger than its compact twin — it shares a band
  // with a wide title rather than a bar the height of one line, and a 30-pixel box in the
  // middle of that band reads as a speck. It keeps the right end, before the heart: the
  // room between it and the cover belongs to the words, and a trio parked in the middle of
  // the card would spend a title's width on air. The list below gets the full width.
  component PlayerBar: ColumnLayout {
    id: playerBar
    spacing: Style.space(8)

    // What is playing, and what controls it: the cover, the three lines, the transport,
    // and the heart at the row's far end.
    RowLayout {
      id: barMetaRow
      Layout.fillWidth: true
      spacing: Style.space(16)
      visible: root.signedIn

      CoverArt {
        id: barCover
        Layout.alignment: Qt.AlignVCenter
        // The compact player's cover: the two cards are one player in two shapes.
        size: Style.space(91)
      }

      ColumnLayout {
        Layout.fillWidth: true
        Layout.minimumWidth: Style.space(110)
        Layout.alignment: Qt.AlignVCenter
        spacing: Style.space(4)

        Text {
          id: barTitle
          Layout.fillWidth: true
          textFormat: Text.PlainText
          elide: Text.ElideRight
          text: root.onAir()
            ? String(root.radioValue("name", root.t("Радио")))
            : (root.hasTrack ? root.trackValue("title") : root.t("Ничего не играет"))
          color: root.textColor
          font.family: Style.font.family
          font.pixelSize: Style.font.heading
          font.bold: true
        }

        // Only the artist is a way in: the times belong to the track, and a search for
        // «0:36» is a query nobody asked for. That is why the time is a line of its own
        // under the artist instead of a suffix on the artist's line — as a suffix it was
        // the first thing a long name ate, and a time nobody can read is the one number
        // the seek line cannot say.
        ArtistLinks {
          id: barArtist
          Layout.fillWidth: true
          Layout.alignment: Qt.AlignVCenter
          artist: root.onAir() ? "" : (root.hasTrack ? String(root.trackValue("artist", "")) : "")
          artists: root.onAir() ? [] : (root.track ? root.track.artists || [] : [])
          otherwise: root.onAir() ? root.t("Радио · в эфире") : ""
          ink: root.dim
          fontSize: Style.font.subtitle
        }

        Text {
          id: barTime
          Layout.fillWidth: true
          textFormat: Text.PlainText
          elide: Text.ElideRight
          visible: root.hasTrack && !root.onAir() && root.duration > 0
          text: I18n.clock(root.displayPosition) + " / " + I18n.clock(root.duration)
          color: root.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.body
        }
      }

      // The transport shares the row with the title rather than taking a band of its own:
      // previous, the round play button, next — the three glyphs every player has. Shuffle
      // and repeat are not here: they decide what plays next rather than what plays now, so
      // they belong with the sound at the other end of the seek line, the row of what is not
      // the track itself. The boxes are the compact player's, a size up — 40 for the glyphs
      // around a 52-pixel circle where the bar card draws 30 around a 40-pixel one — because
      // this band is a fifth of a 620-pixel card tall, and the compact sizes read as a strip
      // of specks in the middle of it.
      RowLayout {
        id: barTransport
        Layout.alignment: Qt.AlignVCenter
        spacing: Style.space(2)

        GlyphButton {
          id: barPrevious
          Layout.alignment: Qt.AlignVCenter
          Layout.preferredWidth: Style.space(40)
          Layout.preferredHeight: Style.space(40)
          iconText: "󰒮"
          tint: root.textColor
          enabled: root.queue.length > 0
          opacity: enabled ? 1.0 : 0.4
          glyphSize: Math.round(Style.font.iconLarge * 1.25)
          onClicked: root.skipPrevious()
        }

        PlayCircle {
          id: barPlay
          Layout.preferredWidth: Style.space(52)
          Layout.preferredHeight: Style.space(52)
          Layout.alignment: Qt.AlignVCenter
          iconSize: Math.round(Style.font.iconLarge * 1.2)
        }

        GlyphButton {
          id: barNext
          Layout.alignment: Qt.AlignVCenter
          Layout.preferredWidth: Style.space(40)
          Layout.preferredHeight: Style.space(40)
          iconText: "󰒭"
          tint: root.textColor
          enabled: root.queue.length > 0
          opacity: enabled ? 1.0 : 0.4
          glyphSize: Math.round(Style.font.iconLarge * 1.25)
          onClicked: root.skipNext()
        }
      }

      // The heart sits at the far end of what is playing, past the transport and a step
      // clear of it: it is not a transport control, it is a statement about the track,
      // and a row of buttons that runs into it reads as one long strip. Lucide's heart is
      // an outline until the track is in «Моя музыка», then it is filled — the same glyph
      // the bar uses, so the two say the same thing the same way, at the compact player's
      // 22 pixels.
      Item {
        id: barHeart
        Layout.preferredWidth: Style.space(24)
        Layout.preferredHeight: Style.space(24)
        Layout.leftMargin: Style.space(8)
        Layout.alignment: Qt.AlignVCenter
        visible: !root.onAir() && root.hasTrack

        BarGlyph {
          anchors.fill: parent
          barItem: root.bar
          loading: root.loading
          iconSize: Math.round(Style.font.iconLarge * 1.05)
          name: "heart"
          fillOnHover: true
          filled: root.liked
          iconColor: root.liked ? Color.accent : root.textColor
          tooltip: root.liked ? root.t("Убрать из моей музыки") : root.t("В мою музыку")
          enabled: root.hasTrack
          onClicked: root.toggleLike()
        }
      }
    }

    // The seek line with the sound at its right end, and the two controls that decide what
    // plays next at its left: shuffle and repeat are not part of the transport — they answer
    // «what comes after this track» — and the line they sit beside is the one that says where
    // this track is going. The two sliders share what the four buttons leave as four to one —
    // «a quarter of the line» — so the volume is a fifth of that band and the line the other
    // four fifths. The share is taken from the row's own width rather than from the line's
    // measured one: a width that answers a width is a layout chasing itself.
    RowLayout {
      id: barSeekRow
      Layout.fillWidth: true
      spacing: Style.space(8)

      readonly property real fixed: barShuffle.width + barRepeat.width + barSpeaker.width
        + 4 * barSeekRow.spacing
      readonly property real band: Math.max(0, barSeekRow.width - barSeekRow.fixed)
      readonly property real soundWidth: Math.round(barSeekRow.band / 5)

      GlyphButton {
        id: barShuffle
        Layout.alignment: Qt.AlignVCenter
        iconText: "󰒟"
        tint: root.shuffled ? Color.accent : root.textColor
        glyphSize: Math.round(Style.font.iconLarge * 0.95)
        tooltipText: root.shuffled ? root.t("Перемешивание включено") : root.t("Перемешать")
        onClicked: root.toggleShuffle()
      }

      GlyphButton {
        id: barRepeat
        Layout.alignment: Qt.AlignVCenter
        iconText: root.repeatGlyph
        tint: root.repeatMode === "off" ? root.textColor : Color.accent
        glyphSize: Math.round(Style.font.iconLarge * 0.95)
        tooltipText: root.repeatMode === "off" ? root.t("Повтор выключен")
          : (root.repeatMode === "one" ? root.t("Повторять трек") : root.t("Повторять очередь"))
        onClicked: root.cycleRepeat()
      }

      PanelSlider {
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignVCenter
        visible: root.hasTrack && !root.onAir() && root.duration > 0
        minimum: 0
        maximum: Math.max(1, root.duration)
        value: root.displayPosition
        bar: root.bar
        onMoved: function(value) { root.seekLive(value) }
        onReleased: function(value) { root.seekFinal(value) }
      }

      // With no length to seek in there is nothing to the left of the speaker, so the
      // sound keeps the right end instead of sliding to the left edge of the card.
      Item {
        Layout.fillWidth: true
        visible: !(root.hasTrack && !root.onAir() && root.duration > 0)
      }

      // The speaker mutes: the slider beside it already sets the value, so a popover
      // holding a second copy of that slider would be one control drawn twice.
      GlyphButton {
        id: barSpeaker
        Layout.alignment: Qt.AlignVCenter
        iconText: root.displayVolume <= 0 ? "󰝟" : "󰕾"
        tint: root.displayVolume <= 0 ? Color.accent : root.textColor
        glyphSize: Math.round(Style.font.iconLarge * 0.95)
        onClicked: root.toggleMute()
      }

      PanelSlider {
        Layout.preferredWidth: barSeekRow.soundWidth
        Layout.alignment: Qt.AlignVCenter
        minimum: 0
        maximum: 100
        integer: true
        value: root.displayVolume
        bar: root.bar
        onMoved: function(value) { root.setVolume(value, true) }
        onReleased: function(value) { root.setVolume(value, false) }
        // The same secondary action the shell's own mixers carry: right-click silences.
        onRightClicked: root.toggleMute()
      }
    }

    // The geometry this band ends up with, once per popup, the way the player column
    // reports its own: a complaint about the row that now carries the transport is
    // answered with the numbers the row was laid out with, not with a screenshot.
    property bool _reported: false
    onHeightChanged: {
      // Only the shape in use reports: both players are instantiated, and the one that is
      // not showing is laid out to nothing — its numbers would answer nothing.
      if (!root.isExtended()) return
      if (playerBar._reported || playerBar.width <= 0 || playerBar.height <= 0) return
      playerBar._reported = true
      console.log("[vk-music] player band", JSON.stringify({
        band: [playerBar.width, playerBar.height],
        cover: [barCover.width, barCover.height],
        metaRow: barMetaRow.height,
        transport: [barTransport.width, barTransport.height],
        heartGap: barHeart.x - (barTransport.x + barTransport.width),
        play: [barPlay.width, barPlay.height],
        glyphs: [barPlay.iconSize, barPrevious.glyphSize, barSpeaker.glyphSize],
        type: [barTitle.font.pixelSize, barArtist.fontSize, barTime.font.pixelSize]
      }))
    }
  }

  // The player, arranged the way VK's own player arranges it: the cover with what is
  // playing beside it and the heart at the far end; under them one row — transport, the
  // seek line with its two times under it, the speaker, and a menu. The arrangement is
  // the point: the title is read first, the times belong to the line they describe, and
  // the heart sits where the eye already is rather than at the end of a row of buttons.
  //
  // Shuffle, repeat and the volume slider did not fit that row and are not worth losing:
  // the menu button opens them as one more line under it.
  component PlayerColumn: ColumnLayout {
    id: playerColumn
    spacing: Style.spacing.controlGap
    // Nothing of it exists signed out, and a layout that stays in the column still takes
    // a share of the height: that share was the empty band under the sign-in card.
    visible: root.signedIn

    // What is playing: cover, the three lines, and the heart at the right end. The
    // three lines are centred against the cover rather than hung from its top: the
    // cover is a fifth of the card's width now, and a block of text starting at the
    // picture's top edge would leave all of its air at the bottom.
    RowLayout {
      id: metaRow
      Layout.fillWidth: true
      spacing: Style.space(20)
      visible: root.signedIn

      CoverArt {
        id: playerCover
        Layout.alignment: Qt.AlignVCenter
        framed: false
        size: Style.space(91)
      }

      ColumnLayout {
        id: metaColumn
        Layout.fillWidth: true
        // Centred, not stretched: filling this column vertically made the
        // whole row swallow the height the list below needs, and the list —
        // the only thing here with `Layout.fillHeight` — was left 2 px tall.
        Layout.alignment: Qt.AlignVCenter
        // The lines are set by their own leading, not by extra air between them: the
        // reference's three lines are one block, and the bold title is what separates
        // the first from the two under it.
        spacing: Style.space(8)

        Text {
          id: titleText
          Layout.fillWidth: true
          textFormat: Text.PlainText
          elide: Text.ElideRight
          text: root.onAir()
            ? String(root.radioValue("name", root.t("Радио")))
            : (root.hasTrack ? root.trackValue("title") : root.t("Ничего не играет"))
          color: root.textColor
          font.family: Style.font.family
          font.pixelSize: Style.font.heading
          font.bold: true
        }

        ArtistLinks {
          id: artistText
          Layout.fillWidth: true
          artist: root.onAir() ? "" : String(root.trackValue("artist", ""))
          artists: root.onAir() ? [] : (root.track ? root.track.artists || [] : [])
          otherwise: root.onAir() ? root.t("Радио · в эфире") : ""
          // The artist is not a second headline and not a colour of its own: the
          // reference draws the three lines below the title in one weight and one
          // colour, and it is the bold title that separates them.
          ink: root.textColor
          fontSize: Style.font.subtitle
        }

        Text {
          id: captionText
          Layout.fillWidth: true
          textFormat: Text.PlainText
          elide: Text.ElideRight
          // The record, or the position when there is no record: a line that is
          // always there and always says something. A live stream has neither.
          visible: root.signedIn && (root.hasTrack || root.onAir())
          text: root.captionLine()
          color: root.textColor
          font.family: Style.font.family
          font.pixelSize: Style.font.body
        }
      }

      // The heart sits at the far end of what is playing, on the block's own centre
      // line: it is not a control of the sound, it is a statement about the track.
      Item {
        Layout.preferredWidth: Style.space(24)
        Layout.preferredHeight: Style.space(24)
        Layout.alignment: Qt.AlignVCenter
        visible: root.hasTrack && !root.onAir()

        BarGlyph {
          anchors.fill: parent
          barItem: root.bar
          loading: root.loading
          iconSize: Math.round(Style.font.iconLarge * 1.05)
          name: "heart"
          fillOnHover: true
          filled: root.liked
          iconColor: root.liked ? Color.accent : root.textColor
          tooltip: root.liked ? root.t("Убрать из моей музыки") : root.t("В мою музыку")
          onClicked: root.toggleLike()
        }
      }
    }

    // The controls: what a hand reaches for, in one line, with the seek line taking
    // whatever room is left between the transport and the two buttons at the right.
    RowLayout {
      id: controlsRow
      Layout.fillWidth: true
      // The reference leaves more air under the cover than between the controls
      // themselves: the picture and the row of buttons are two bands, not one block.
      Layout.topMargin: Style.space(17)
      spacing: Style.space(6)
      visible: root.signedIn

      GlyphButton {
        id: prevButton
        iconText: "󰒮"
        tint: root.textColor
        enabled: root.queue.length > 0
        opacity: enabled ? 1.0 : 0.4
        glyphSize: Math.round(Style.font.iconLarge * 0.95)
        onClicked: root.skipPrevious()
      }

      // The one round control in the panel: the accent ring is where the eye looks first,
      // and a circle says «this is the play button» without a word.
      PlayCircle {
        id: playButton
        Layout.preferredWidth: Style.space(40)
        Layout.preferredHeight: Style.space(40)
        Layout.alignment: Qt.AlignVCenter
      }

      GlyphButton {
        id: nextButton
        iconText: "󰒭"
        tint: root.textColor
        enabled: root.queue.length > 0
        opacity: enabled ? 1.0 : 0.4
        glyphSize: Math.round(Style.font.iconLarge * 0.95)
        onClicked: root.skipNext()
      }

      // The seek line and its two times: under the line, where they describe it,
      // with the elapsed time at the start and what is left of the track at the end.
      ColumnLayout {
        id: seekColumn
        Layout.fillWidth: true
        Layout.leftMargin: Style.space(16)
        Layout.rightMargin: Style.space(6)
        Layout.alignment: Qt.AlignVCenter
        spacing: 0
        visible: root.hasTrack && !root.onAir() && root.duration > 0

        // The times hang under the line, so this block is taller than the buttons beside
        // it — and a block centred as a whole puts the line itself too high, on the one
        // row where the line has to be level with them. A spacer as tall as the times,
        // above the line, is what puts the line's own centre on the block's: the air the
        // times add below it is paid back above it.
        Item {
          Layout.preferredHeight: seekTimes.height
        }

        PanelSlider {
          Layout.fillWidth: true
          // Seeking means nothing until the file is on disk: the position would
          // move the track that is still playing, not the one being fetched.
          enabled: !root.buffering
          opacity: root.buffering ? 0.5 : 1.0
          // The reference's handle is a dot on the line, not the kit's 14 px handle:
          // at this size the bigger one hides the start of a track that just began.
          knobSize: Style.space(9)
          minimum: 0
          maximum: Math.max(1, root.duration)
          value: root.displayPosition
          integer: true
          bar: root.bar
          onMoved: function(value) { root.seekLive(value) }
          onReleased: function(value) { root.seekFinal(value) }
        }

        RowLayout {
          id: seekTimes
          Layout.fillWidth: true
          Layout.topMargin: -Style.space(2)
          spacing: Style.space(4)

          // The elapsed time is a clock that changes every second, and a text whose width
          // changes re-lays out this row and every layout above it — once a second, for a
          // digit. The width is the one the track's own clock needs, measured off the track
          // that does not move, and the two texts share it so the line between them never
          // shifts either.
          Text {
            id: clockProbe
            visible: false
            text: I18n.clock(root.duration)
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }

          Text {
            id: elapsedText
            Layout.alignment: Qt.AlignLeft
            Layout.preferredWidth: clockProbe.implicitWidth
            horizontalAlignment: Text.AlignLeft
            textFormat: Text.PlainText
            text: I18n.clock(root.displayPosition)
            color: root.textColor
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }

          Item { Layout.fillWidth: true }

          Text {
            id: totalText
            Layout.alignment: Qt.AlignRight
            Layout.preferredWidth: clockProbe.implicitWidth
            horizontalAlignment: Text.AlignRight
            textFormat: Text.PlainText
            text: I18n.clock(root.duration)
            color: root.textColor
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }
        }
      }

      // The speaker opens the volume over the button: the slider arrives where the hand
      // already is, and the card underneath does not move.
      GlyphButton {
        id: speakerButton
        iconText: root.displayVolume <= 0 ? "󰝟" : "󰕾"
        tint: root.displayVolume <= 0 ? Color.accent : root.textColor
        glyphSize: Math.round(Style.font.iconLarge * 0.95)
        onClicked: volumePopover.opened ? volumePopover.close() : volumePopover.open()
      }

      VolumePopover {
        id: volumePopover
        anchorItem: speakerButton
      }

      // The three dots: the controls that did not fit the row, one line below it.
      GlyphButton {
        id: menuButton
        iconText: "󰇙"
        tint: root.playerControlsOpen ? Color.accent : root.textColor
        glyphSize: Math.round(Style.font.iconLarge * 0.95)
        tooltipText: root.playerControlsOpen
          ? root.t("Свернуть управление")
          : root.t("Перемешать, повтор и громкость")
        onClicked: root.setPreference("playerControlsOpen", !root.playerControlsOpen)
      }
    }

    // What the menu button opens: the two controls that answer what plays next, and the
    // sound. The row has no grid of its own — it is read off the row above it, because two
    // rows that are meant to look like one block cannot each be laid out from their own
    // widths. Shuffle and repeat are the pair centred on the transport they answer to, so
    // the two lines read as one cluster seen from below; the volume is the seek line's own
    // width, with the same dot for a handle, and sits exactly under it — a line shorter or
    // longer than the one above it is a second, lesser control rather than the same one on
    // another value; and the percentage is centred on the speaker and the dots at the row's
    // end, a step larger than the caption it was, so it answers the two times under the
    // line above. Everything is placed by hand rather than by a `RowLayout`, since a row
    // that lays its children out itself spends the widths the row above had already fixed.
    Item {
      id: controlsMenuRow
      Layout.fillWidth: true
      Layout.preferredHeight: Math.max(shuffleItem.height, volumeSlider.implicitHeight)
      visible: root.signedIn && root.playerControlsOpen

      // The transport's span, read off the row above rather than summed from the buttons'
      // own boxes: `prevButton.x` is where the row put it, and a sum written out here would
      // be the same numbers kept in a second place.
      readonly property real transportLeft: prevButton.x
      readonly property real transportSpan: nextButton.x + nextButton.width - transportLeft
      readonly property real transportCentre: transportLeft + transportSpan / 2
      readonly property real pairGap: Style.space(6)
      readonly property real pairWidth: shuffleItem.width + pairGap + repeatItem.width

      // Where the seek line is, and — with no length to seek in, when the seek column is
      // not there — what the transport and the sound leave between them.
      readonly property bool seekShown: seekColumn.visible
      readonly property real lineLeft: seekShown
        ? seekColumn.x
        : transportLeft + transportSpan + controlsRow.spacing
      readonly property real lineRight: seekShown
        ? seekColumn.x + seekColumn.width
        : speakerButton.x - controlsRow.spacing

      // The speaker and the dots are one pair at the row's right end, and the number under
      // them hangs off their middle: aligned to the right edge instead it sat under the
      // dots alone, and read as the menu's rather than as the sound's.
      readonly property real percentWidth: Style.space(40)
      readonly property real percentCentre: (speakerButton.x + menuButton.x + menuButton.width) / 2

      GlyphButton {
        id: shuffleItem
        x: Math.round(controlsMenuRow.transportCentre - controlsMenuRow.pairWidth / 2)
        anchors.verticalCenter: parent.verticalCenter
        iconText: "󰒟"
        tint: root.shuffled ? Color.accent : root.textColor
        glyphSize: Math.round(Style.font.iconLarge * 0.95)
        tooltipText: root.shuffled ? root.t("Перемешивание включено") : root.t("Перемешать")
        onClicked: root.toggleShuffle()
      }

      GlyphButton {
        id: repeatItem
        x: shuffleItem.x + shuffleItem.width + controlsMenuRow.pairGap
        anchors.verticalCenter: parent.verticalCenter
        iconText: root.repeatGlyph
        tint: root.repeatMode === "off" ? root.textColor : Color.accent
        glyphSize: Math.round(Style.font.iconLarge * 0.95)
        tooltipText: root.repeatMode === "off" ? root.t("Повтор выключен")
          : (root.repeatMode === "one" ? root.t("Повторять трек") : root.t("Повторять очередь"))
        onClicked: root.cycleRepeat()
      }

      PanelSlider {
        id: volumeSlider
        x: Math.round(controlsMenuRow.lineLeft)
        width: Math.max(0, Math.round(controlsMenuRow.lineRight - controlsMenuRow.lineLeft))
        anchors.verticalCenter: parent.verticalCenter
        // The seek line's own handle: the two sliders are one control drawn on two values,
        // and the kit's 14-pixel knob on a line this long reads as a different slider.
        knobSize: Style.space(9)
        minimum: 0
        maximum: 100
        value: root.displayVolume
        integer: true
        bar: root.bar
        onMoved: function(value) { root.setVolume(value, true) }
        onReleased: function(value) { root.setVolume(value, false) }
      }

      Text {
        id: volumePercent
        x: Math.round(controlsMenuRow.percentCentre - width / 2)
        width: controlsMenuRow.percentWidth
        anchors.verticalCenter: parent.verticalCenter
        horizontalAlignment: Text.AlignHCenter
        textFormat: Text.PlainText
        text: Math.round(root.displayVolume) + "%"
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.body
      }
    }

    // The geometry this player ends up with, once per popup, the way the bar row
    // reports its own. A complaint about proportions is answered with numbers
    // instead of a screenshot, and nothing has to be re-measured by hand.
    property bool _reported: false
    onHeightChanged: {
      if (root.isExtended()) return
      if (playerColumn._reported || playerColumn.width <= 0 || playerColumn.height <= 0) return
      playerColumn._reported = true
      // A frame later rather than at once: the widths the row above hands down arrive
      // after the heights that brought us here, and a report taken on this pass can
      // carry a seek line a quarter of its width. The numbers are only worth having if
      // they are the ones the card was laid out with.
      Qt.callLater(playerColumn.reportGeometry)
    }

    function reportGeometry() {
      console.log("[vk-music] player", JSON.stringify({
        column: [playerColumn.width, playerColumn.height],
        cover: [playerCover.width, playerCover.height],
        coverToText: metaColumn.x - (playerCover.x + playerCover.width),
        metaRow: metaRow.height,
        controlsRow: controlsRow.height,
        rowGap: controlsRow.y - (metaRow.y + metaRow.height),
        play: [playButton.width, playButton.height],
        glyphs: [playButton.iconSize, prevButton.glyphSize, speakerButton.glyphSize],
        type: [titleText.font.pixelSize, artistText.fontSize,
               captionText.font.pixelSize, elapsedText.font.pixelSize],
        // The line the menu button opens, against the one it hangs under: the pair's
        // centre against the transport's, the volume's span against the seek line's, and
        // the number's centre against the speaker and the dots.
        menu: {
          pairCentre: shuffleItem.x + controlsMenuRow.pairWidth / 2,
          transportCentre: controlsMenuRow.transportCentre,
          volume: [volumeSlider.x, volumeSlider.width],
          seek: [seekColumn.x, seekColumn.width],
          percentCentre: volumePercent.x + volumePercent.width / 2,
          soundCentre: controlsMenuRow.percentCentre,
          percentSize: volumePercent.font.pixelSize
        }
      }))
    }
  }

  // The row at the very top: a bar of cells, one object, rather than a framed strip
  // floating inside the card. Settings at the far left, the three views sharing what is
  // left, and the card's own width at the far right. The cells are flush with each other
  // — a gap between them is what makes a row of buttons out of a tab bar — and the only
  // lines in it are the two dividers that end the tools at either side.
  component TopRow: RowLayout {
    id: topRow
    Layout.fillWidth: true
    // No gap between the cells, and no padding around them: the fill of the cell in use
    // has to reach the bar's own edges or it reads as a button lying on top of a strip.
    spacing: 0
    visible: root.signedIn

    // The height comes from the root, where the bars under it read it too — and the one at
    // the top of the card is a fifth taller than the rest.
    readonly property real cellHeight: root.topBarHeight
    // The two tools at the ends are as wide as the bar is tall: squares at either end of
    // a row of cells, which is what keeps the views between them the same width.
    readonly property real toolWidth: cellHeight

    // Settings is not one of the views, so it stands outside them, at the bar's left
    // end: a tab that is not a place in the card has no claim on a third of it.
    BarCell {
      Layout.preferredWidth: topRow.toolWidth
      Layout.preferredHeight: topRow.cellHeight
      horizontalPadding: 0
      topLeftRadius: root.cardCorner
      iconText: "󰒓"
      selected: root.view === "settings"
      tooltipText: root.t("Настройки")
      onClicked: {
        root.cursor = -1
        // The settings are a tab with three pages, and the gear is the way back to the
        // first of them: pressed from «Бар» or «Воспроизведение» it used to change
        // nothing at all.
        if (root.view === "settings") root.settingsTab = "account"
        root.view = "settings"
      }
    }

    BarDivider { Layout.preferredHeight: topRow.cellHeight }

    // Equal cells. Equal because each asks for no width of its own and takes a share of
    // what is left — the bar's width does not depend on the longest label and does not
    // change when a cell is switched off.
    BarCell {
      visible: root.panelTabShown("queue")
      Layout.fillWidth: true
      Layout.preferredWidth: 0
      Layout.minimumWidth: 0
      Layout.preferredHeight: topRow.cellHeight
      iconText: "󰲸"
      text: root.t("Очередь")
      selected: root.view === "queue"
      onClicked: {
        root.cursor = -1
        root.view = "queue"
        root.focusList()
      }
    }

    BarCell {
      visible: root.panelTabShown("browse")
      Layout.fillWidth: true
      Layout.preferredWidth: 0
      Layout.minimumWidth: 0
      Layout.preferredHeight: topRow.cellHeight
      iconText: "󰊊"
      text: root.t("Обзор")
      selected: root.view === "browse"
      onClicked: root.enterBrowse()
    }

    BarCell {
      visible: root.panelTabShown("search")
      Layout.fillWidth: true
      Layout.preferredWidth: 0
      Layout.minimumWidth: 0
      Layout.preferredHeight: topRow.cellHeight
      iconText: "󰍉"
      text: root.t("Поиск")
      selected: root.view === "search"
      onClicked: root.enterSearch()
    }

    BarDivider { Layout.preferredHeight: topRow.cellHeight }

    // The card's own width, one click away. It writes the same preference the settings
    // page writes, so the two cannot disagree, and the card takes the new shape as soon
    // as the daemon's answer lands.
    BarCell {
      Layout.preferredWidth: topRow.toolWidth
      Layout.preferredHeight: topRow.cellHeight
      horizontalPadding: 0
      topRightRadius: root.cardCorner
      iconText: root.isExtended() ? "󰊔" : "󰊓"
      tooltipText: root.isExtended() ? root.t("Компактный") : root.t("Расширенный")
      onClicked: root.setPreference("popupView", root.isExtended() ? "compact" : "extended")
    }
  }

  // One cell of a bar of cells: a view, a tool, or a section chip. Not a Button. A bar
  // of cells is flush and square — a rounded fill next to the divider that closes a
  // group reads as one blurry edge, which is what «the divider merges into the
  // selection» looked like — and the fill of the cell in use reaches the bar's whole
  // height, the way a tab does.
  component BarCell: Rectangle {
    id: barCell
    property string text: ""
    property string iconText: ""
    property bool selected: false
    property string tooltipText: ""
    // A tool at the end of the bar is a square with nothing but a glyph in it, so it sets
    // this to zero and the glyph is centred in the cell rather than in a padded one.
    property real horizontalPadding: Style.spacing.controlPaddingX
    signal clicked()

    // The two slots, measured from the glyphs' own natural widths and never from the
    // widths the layout hands out: a width derived from a width is the loop that once
    // clipped «Поиск» off the end of its cell.
    readonly property real iconSlot: barCell.iconText !== "" && barCell.text !== ""
      ? barIcon.implicitWidth + Style.spacing.controlGap : 0
    readonly property real labelSlot: barCell.text !== "" ? barLabel.implicitWidth : 0

    implicitWidth: 2 * horizontalPadding + barCell.iconSlot + barCell.labelSlot
      + (barCell.text !== "" ? 0 : (barCell.iconText !== "" ? barIcon.implicitWidth : 0))
    // The bar's height, not its own content's: a cell that measured its own line came out
    // a pixel or two taller than the tool next to it, and in a row of flush cells that is
    // the first thing the eye finds.
    implicitHeight: root.barCellHeight
    radius: 0
    color: pointer.pressed ? Style.pressedFillFor(root.textColor, Color.accent)
      : pointer.containsMouse ? Style.hoverFillFor(root.textColor, Color.accent)
      : barCell.selected ? Style.selectedFillFor(root.textColor, Color.accent)
      : "transparent"

    // The glyph and the label, centred as one pair: a Row centred in the cell is centred
    // as a whole, and the label gives up its width only when the pair is too wide to fit.
    // Centring the label inside the room the glyph leaves put the pair half a glyph left
    // of the middle, which is what the cell looked like.
    Row {
      id: barContent
      anchors.centerIn: parent
      spacing: Style.spacing.controlGap

      Text {
        id: barIcon
        anchors.verticalCenter: parent.verticalCenter
        visible: barCell.iconText !== ""
        textFormat: Text.PlainText
        text: barCell.iconText
        color: barCell.selected ? Style.selectedStateColor(root.textColor, Color.accent) : root.textColor
        font.family: Style.font.family
        font.pixelSize: Style.font.icon
      }

      Text {
        id: barLabel
        anchors.verticalCenter: parent.verticalCenter
        visible: barCell.text !== ""
        width: Math.min(implicitWidth, barCell.width - 2 * barCell.horizontalPadding - barCell.iconSlot)
        textFormat: Text.PlainText
        elide: Text.ElideRight
        text: barCell.text
        color: barCell.selected ? Style.selectedStateColor(root.textColor, Color.accent) : root.textColor
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.bold: barCell.selected
      }
    }

    MouseArea {
      id: pointer
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: barCell.clicked()
    }

    PanelToolTip {
      visible: barCell.tooltipText !== "" && pointer.containsMouse
      text: barCell.tooltipText
    }
  }

  // A glyph control of the player. The kit's Button paints a rounded square with a border
  // under the pointer, and beside a play button drawn as a circle — the one round control
  // in the panel — that square is the shape that does not belong. This is the same hover
  // fill and the same hover border in a circle: the box is square, so the radius is half
  // of it and the fill cannot become an ellipse.
  component GlyphButton: BorderSurface {
    id: glyphButton
    property string iconText: ""
    property color tint: root.textColor
    property real glyphSize: Style.font.icon
    property string tooltipText: ""
    signal clicked()

    implicitWidth: Style.space(30)
    implicitHeight: Style.space(30)
    radius: width / 2
    color: pointer.pressed ? Style.pressedFillFor(root.textColor, Color.accent)
      : pointer.containsMouse ? Style.hoverFillFor(root.textColor, Color.accent)
      : "transparent"
    borderSpec: pointer.containsMouse
      ? Border.controlSpec("hover-cursor", root.textColor, Color.accent)
      : Border.none()

    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: glyphButton.iconText
      color: glyphButton.tint
      font.family: Style.font.family
      font.pixelSize: glyphButton.glyphSize
    }

    MouseArea {
      id: pointer
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: glyphButton.clicked()
    }

    PanelToolTip {
      visible: glyphButton.tooltipText !== "" && pointer.containsMouse
      text: glyphButton.tooltipText
    }
  }

  // The play button of both players: the accent ring is where the eye looks first, and a
  // circle says «this is the play button» without a word. The box is square because a
  // circle drawn from a glyph's own width is an ellipse, and it is a component because the
  // two players must not disagree about the one control they both carry.
  component PlayCircle: Button {
    id: playCircle
    implicitWidth: Style.space(40)
    implicitHeight: Style.space(40)
    iconText: root.playing ? "󰏤" : "󰐊"
    foreground: Color.accent
    background: Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.16)
    radius: width / 2
    bordered: true
    iconSize: Math.round(Style.font.iconLarge * 0.95)
    enabled: root.hasTrack || root.queue.length > 0
    opacity: !enabled ? 0.4 : (root.loading ? 0.5 : 1.0)
    onClicked: root.togglePause()
  }

  // The volume, where the hand that wants it already is. The speaker button used to do one
  // thing only — mute — and a volume button that cannot set a volume is a switch with a
  // speaker drawn on it. This is the slider the panel keeps behind the dots, opened over the
  // button instead: a popover, so nothing on the card moves when it appears.
  component VolumePopover: Controls.Popup {
    id: volumePopover
    property Item anchorItem: null

    parent: volumePopover.anchorItem
    // Above the button and ending where the button ends: the button sits at the card's right
    // edge, and a panel centred on it would hang over that edge and read as something that
    // fell out of the card. Reaching back into the card keeps it all visible.
    x: parent ? parent.width - width : 0
    y: parent ? -height - Style.space(6) : 0
    padding: Style.spacing.controlGap
    // The keyboard stays with the list: this is a mouse-sized control that closes the
    // moment attention goes anywhere else.
    focus: false
    modal: false
    dim: false
    closePolicy: Controls.Popup.CloseOnEscape | Controls.Popup.CloseOnPressOutside

    background: BorderSurface {
      color: Color.popups.background
      borderSpec: Border.controlSpec("normal", root.textColor, Color.accent)
      radius: 0
    }

    contentItem: RowLayout {
      spacing: Style.space(8)
      implicitWidth: Style.space(210)
      implicitHeight: root.barCellHeight

      // Muting has to stay reachable: a slider at the bottom cannot say why the room is
      // silent, and the glyph on it says which state the sound is in.
      GlyphButton {
        iconText: root.displayVolume <= 0 ? "󰝟" : "󰕾"
        tint: root.displayVolume <= 0 ? Color.accent : root.textColor
        glyphSize: Style.font.icon
        onClicked: root.toggleMute()
      }

      PanelSlider {
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignVCenter
        minimum: 0
        maximum: 100
        value: root.displayVolume
        integer: true
        bar: root.bar
        onMoved: function(value) { root.setVolume(value, true) }
        onReleased: function(value) { root.setVolume(value, false) }
      }

      Text {
        Layout.preferredWidth: Style.space(38)
        Layout.alignment: Qt.AlignVCenter
        horizontalAlignment: Text.AlignRight
        textFormat: Text.PlainText
        text: Math.round(root.displayVolume) + "%"
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }
    }
  }

  // The bar's bottom edge: a hairline the width of the card, in the bar's own colour at a
  // quarter. Thin and soft because the bar is closed by a line and not by a border: the
  // fill of the cell in use runs into it, and that fill is the whole of the mark — a rule
  // thick enough to be a mark of its own reads as a second, heavier bottom border.
  component BarEdge: Rectangle {
    Layout.fillWidth: true
    Layout.preferredHeight: Style.space(1)
    color: Qt.rgba(root.textColor.r, root.textColor.g, root.textColor.b, 0.25)
  }

  // A divider between a tool at the bar's end and the views in the middle. Only there:
  // between two views the fill of the one in use is the divider.
  //
  // Darker than the separator under the bar on purpose. A tool cell can be *selected*, and
  // its fill is the same foreground tint: at the separator's 12 % the line and the fill
  // measured nine levels apart and the two ran together into one soft edge. The bar's own
  // line has to win that comparison by a margin, or it reads as the fill's own border.
  component BarDivider: Rectangle {
    Layout.preferredWidth: 1
    color: Qt.rgba(root.textColor.r, root.textColor.g, root.textColor.b, 0.3)
  }

  // The line that says a list is being fetched. It runs along the card's own bottom
  // edge, over the last pixels of the status bar, and is not a block in the body's
  // column: a block there changed the column's height, and the status bar above it
  // moved by the block's height and the column's gap every time a request started —
  // the bar twitched under the pointer while the list was being fetched. The card's
  // height is fixed, so an overlay moves nothing; and an idle card carries no strip of
  // empty band under a bar that is meant to close it.
  component LoadingLine: ProgressLine {
    visible: root.signedIn && root.anyLoading()
    thickness: Math.max(2, Style.space(2))
    color: Color.accent
  }

  // -------------------------------------------------------------- popup ---
  //
  // The card has a fixed height and the list area scrolls. Sizing the card from
  // the column's implicit height looked right in theory, but that height only
  // exists after a layout pass, so the popup opened collapsed and grew a frame
  // later. A fixed card with one Flickable is boring and always correct.

  // Measures one line of the bar's font. Invisible and unlaid-out: nothing reads its
  // position, only its height, and only `barCellHeight` reads that.
  Text {
    id: barProbe
    visible: false
    text: "X"
    font.family: Style.font.family
    font.pixelSize: Style.font.body
  }

  // Started by hand, not from a binding on `running`: a Timer drops its own `running`
  // binding when it expires, and this one has to arm again on the next open. It lives
  // outside the panel because the panel's default property holds items only.
  Timer {
    id: primeTimer
    interval: 75
  }

  KeyboardPanel {
    id: panel
    anchorItem: barRow
    owner: root
    bar: root.bar
    open: root.opened
    // The shell's own mask is the whole screen for as long as this window exists. That is
    // how a click outside dismisses the card, but the window exists in two states where no
    // card is there to dismiss: while its first frame is still being laid out after the map
    // (seconds, on a cold first open), and while the card fades out after the logical close.
    // In both, a full-screen input region swallows every click on every other application,
    // and the hand waits on an animation it cannot see. So input follows the painted card:
    // nothing at all until the first frame lands, the full screen while the card is up, and
    // nothing again from the moment it closes.
    mask: Region {
      width: root.opened && root._popupPainted ? panel.screenW : 0
      height: root.opened && root._popupPainted ? panel.screenH : 0
    }
    // The shell primes keyboard focus with `WlrKeyboardFocus.Exclusive`, which makes
    // Hyprland route every pointer event on every output to this surface until the prime's
    // 75 ms timer fires — and that timer, like every other, waits for the GUI thread. The
    // first open spends seconds laying the card out (the shell's full-screen surface costs
    // the same on a stock panel), so the Exclusive phase lasted as long as the stall and
    // clicks on other applications went to a card nobody had drawn. The prime therefore
    // starts at the first painted frame, and the surface stays OnDemand — no compositor-wide
    // routing — until then. Once the card is up, a click outside dismisses it anyway.
    WlrLayershell.keyboardFocus: !root.opened
      ? WlrKeyboardFocus.None
      : (primeTimer.running ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.OnDemand)
    // The first rendered frame is what flips `_popupPainted`: a timer would fire while the
    // GUI thread is still busy laying the card out, which is exactly the stall this mask
    // has to stay out of the way of. `afterOpen` sets the flag too, as a fallback.
    Item {
      FrameAnimation {
        running: !root._popupPainted
        onTriggered: {
          root._popupPainted = true
          primeTimer.restart()
        }
      }
    }
    // The card carries no padding: `cardInset` is applied by the blocks inside it, so the
    // bar and the rows can reach the card's edges without anything hanging out.
    padding: 0
    focusTarget: keys
    // The card keeps the width it had with the panel's own padding: the blocks now carry
    // `cardInset` themselves, so the two add up to the same number. The height is the one
    // number that grows — the bar no longer pays for the card's top padding, so the same
    // card is 2 * cardInset taller in content terms and the list keeps its room.
    contentWidth: panel.fittedContentWidth(Style.space(root.isExtended() ? 620 : 480))
    // Fixed height, but not one height for everything. Signed out the panel is one card;
    // its height is the card's own, so the popup closes around it instead of leaving a
    // hand's width of empty card under a form that has nothing else to show.
    // 690 rather than 460: with the smaller card the queue showed four tracks and
    // had to be scrolled for a fifth, and the settings page was barely usable.
    //
    // `galleryRoom` is the one part that is not fixed: a gallery asks for the height
    // that holds one more whole row of cards, and gives it back when it goes away. It is
    // set from the list (`alignGallery`), not bound to it — the room the list gets comes
    // from this height, and a binding between the two is a loop.
    contentHeight: panel.fittedContentHeight(
      (root.signedIn
         ? Style.space(root.isExtended() ? 760 : 690)
         : (root.isExtended() ? extendedSignIn.cardHeight : compactSignIn.cardHeight))
        + root.galleryRoom + 2 * root.cardInset)

    PanelKeyCatcher {
      id: keys
      // Backspace is one of the few keys the catcher does not map, and its own handler
      // does not accept it — so the release event arrives here, on the instance. One
      // key back: the same thing the «Назад» button does, from anywhere in the panel.
      Keys.onReleased: function(event) {
        if (event.key !== Qt.Key_Backspace) return
        // A key that was typed into a field belongs to the field. The catcher's own
        // handler ran before this one could be told the keyboard was elsewhere, so
        // Backspace in a search field deleted a character *and* stepped back a screen.
        if (root.activeField().visible && root.activeField().activeFocus) return
        if (root.filterFocused || root.accountFieldFocus > 0) return
        event.accepted = true
        if (root.openPlaylist !== null) { root.closePlaylistView(); return }
        if (root.person !== null) { root.closePerson(); return }
        if (root.filterActive() || root.filtering) { root.clearFilter(); return }
      }
      anchors.fill: parent
      // While the search field has the keyboard, the field owns every key: «j» is a
      // letter to type there, not a step down the list. The field handles Esc itself.
      // A hidden field cannot own the keyboard, and one that thinks it does blocks
      // every key in the panel: `visible` is part of the question.
      blocked: (root.activeField().visible && root.activeField().activeFocus) || root.filterFocused
        || root.accountFieldFocus > 0
      // Up and down move the selection instead of the playback: pressing a key
      // to look through a list should not start a track. `n` and `p` below still
      // switch tracks.
      onMoveRequested: function(dx, dy) {
        // hjkl is navigation and nothing else. Taking «l» for the representation switch
        // was a mistake: it is the same finger that walks a gallery, and a key that
        // sometimes moves and sometimes rearranges the panel cannot be learned. The
        // switch has its own key, «m».
        if (dx !== 0) {
          if (root.view === "settings") { root.cycleSettingsTab(dx); return }
          if (root.listPlan().gallery) root.moveCursor(dx)
          return
        }
        // Down and up keep the column: the card under the selected one, even when the
        // row it lands on belongs to the next section of the page.
        if (dy !== 0) root.moveCursor(0, dy)
      }
      // Tab hands the keyboard to the list and puts the cursor on its first item —
      // the way out of a search field that has finished being typed into.
      onTabRequested: function(direction) {
        root.focusList()
        root.cursor = -1
        root.moveCursor(direction > 0 ? 1 : -1)
      }
      // Enter arrives as `returnRequested` and then as `activateRequested`, so
      // the flag keeps the second one from toggling playback on top of the first.
      onReturnRequested: {
        root._returnPressed = true
        // A picked row wins, even from the search field: after typing the hands
        // are in the field, and Enter there should play what the arrows chose.
        if (root.cursor >= 0 && root.activateCursor()) return
        // With nothing picked, Enter in the field asks for the search at once
        // instead of waiting for the pause that would have done it anyway.
        if (root.activeField().activeFocus) {
          root.runSearch(true)
          return
        }
        root.togglePause()
      }
      onActivateRequested: {
        if (root._returnPressed) {
          root._returnPressed = false
          return
        }
        root.togglePause()
      }
      // Esc backs out one step at a time: the key sheet it can close, the search it can
      // clear, the popup it closes.
      onCloseRequested: {
        if (root.hintsOpen) {
          root.hintsOpen = false
          return
        }
        if (root.filterActive() || root.filtering) {
          root.clearFilter()
          return
        }
        if (root.pendingTrack !== null) {
          root.closeRowMenu()
          return
        }
        if (root.pendingPlaylist !== null) {
          root.closePlaylistMenu()
          return
        }
        if (root.sortMenuOpen) {
          root.closeSortMenu()
          return
        }
        if (root.view === "search" && root.query.length > 0) {
          root.clearSearch()
          root.activeField().forceActiveFocus()
          return
        }
        root.close()
      }
      onTextKey: function(character) {
        // The question mark is a key like the rest: the sheet it opens is the panel's own
        // help, and a help that needs a mouse is the help that is needed first.
        if (character === "?") {
          root.hintsOpen = !root.hintsOpen
          return
        }
        if (root.activeField().activeFocus) return
        if (character === "]") { root.cycleView(1); return }
        if (character === "[") { root.cycleView(-1); return }
        // One key for the representation, a toggle: «m» switches between the gallery
        // and the list wherever both exist.
        if (character === "m") {
          if (root.listPlan().showsPlaylists) root.setPlaylistView(root.gridView ? "list" : "grid")
          return
        }
        // The two bands of «Моя музыка» and of a person's page, because a page that needs
        // a mouse to reach half of what it holds is a page whose keys stop at the first
        // half. Every other page has one band, so the key does nothing there.
        if (character === "t") {
          if (root.view === "browse" && root.openPlaylist === null) {
            if (root.browseSlug === "all")
              root.setMyMusicTab(root.myMusicTab === "playlists" ? "tracks" : "playlists")
            else if (root.browseSlug === "person")
              root.setPersonTab(root.personTab === "playlists" ? "tracks" : "playlists")
          }
          return
        }
        if (character === "L") { root.cycleSource(1); return }
        if (character === "H") { root.cycleSource(-1); return }
        if (character === "/") {
          // Vim's search: inside the list you are looking at, not a new list.
          root.startFilter()
          return
        }
        // The order, from the keyboard: the same menu the bar's cell opens, near the bar
        // where the cell sits, so the keys and the pointer reach one set of rows.
        if (character === "s") {
          if (root.sortMenuOpen) {
            root.closeSortMenu()
            return
          }
          root.openSortMenu(keys.width - Style.space(64), keys.height - Style.space(6))
          return
        }
      }

      // Compact: the player above the list, one column, the size it has always
      // been.
      ColumnLayout {
        id: compactBody
        anchors.fill: parent
        visible: !root.isExtended()
        spacing: Style.spacing.controlGap

        // The bar is the card's own top edge and the blocks under it are inset by
        // `cardInset`: the card itself has no padding, so nothing here hangs outside its
        // parent and every cell answers the pointer over its whole rectangle.
        TopRow {
          Layout.fillWidth: true
          // The column's own gap, so the fill of the cell in use reaches the rule under
          // the bar instead of stopping a gap short of it.
          Layout.bottomMargin: -Style.spacing.controlGap
        }
        BarEdge { visible: root.signedIn }
        SignInBlock {
          id: compactSignIn
          Layout.fillWidth: true
          Layout.leftMargin: root.cardInset
          Layout.rightMargin: root.cardInset
        }
        PlayerColumn {
          Layout.fillWidth: true
          Layout.leftMargin: root.cardInset
          Layout.rightMargin: root.cardInset
        }
        // The rule that ends the player is the top of the band above the list now, so
        // that the first cell under it sits flush against it.
        TrackList { id: compactList }
      }

      // Extended: the player on the left, the list on the right. Two columns need
      // the wider card the panel is told to open with.
      ColumnLayout {
        id: extendedBody
        anchors.fill: parent
        visible: root.isExtended()
        spacing: Style.spacing.controlGap

        // The same lid on the wide card: see the compact body.
        TopRow {
          Layout.fillWidth: true
          Layout.bottomMargin: -Style.spacing.controlGap
        }
        BarEdge { visible: root.signedIn }
        SignInBlock {
          id: extendedSignIn
          Layout.fillWidth: true
          Layout.leftMargin: root.cardInset
          Layout.rightMargin: root.cardInset
        }
        // The player is a band, not a column: everything the list needs is
        // underneath it, across the whole card.
        PlayerBar {
          Layout.fillWidth: true
          Layout.leftMargin: root.cardInset
          Layout.rightMargin: root.cardInset
          visible: root.signedIn
        }
        // The band over the list carries the rule that ends the player: see the
        // compact body.
        TrackList { id: extendedList; Layout.topMargin: Style.space(14) }
      }

      // The card's bottom edge, over the status bar rather than under it, and one
      // instance for both shapes: the hidden body draws no line of its own either way.
      LoadingLine {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: root.cardInset
        anchors.rightMargin: root.cardInset
      }

      // Last inside the key catcher, so they float over whichever body is showing.
      ContextMenu {
        anchors.fill: parent
        visible: root.pendingTrack !== null
        rows: visible ? root.trackMenuRows() : []
        title: root.pendingTrack ? String(root.pendingTrack.title || "") : ""
        detail: root.pendingTrack ? String(root.pendingTrack.artist || "") : ""
        anchorX: root.pendingMenuX
        anchorY: root.pendingMenuY
        onDismissed: root.closeRowMenu()
      }
      ContextMenu {
        anchors.fill: parent
        visible: root.pendingPlaylist !== null
        rows: visible ? root.playlistMenuRows() : []
        title: root.pendingPlaylist ? String(root.pendingPlaylist.title || "") : ""
        detail: root.playlistMenuDetail()
        anchorX: root.pendingMenuX
        anchorY: root.pendingMenuY
        onDismissed: root.closePlaylistMenu()
      }
      ContextMenu {
        anchors.fill: parent
        visible: root.sortMenuOpen
        rows: visible ? root.sortMenuRows() : []
        title: root.t("Сортировка")
        detail: ""
        anchorX: root.sortMenuX
        anchorY: root.sortMenuY
        onDismissed: root.closeSortMenu()
      }
      HintsPanel { }
    }
  }
}
