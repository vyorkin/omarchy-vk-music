// What is on screen, as one answer: which list the cursor walks, how its bands stand, and
// where a row's delegate lives.
//
// This was seven functions in `BarWidget.qml` giving the same answer seven times, and the
// released bugs are the ones where two answers disagreed: «j» stepping onto the first card of
// «Недавние» because the bands and the cursor disagreed about where «Друзья» ended, and a
// reveal scrolling to the far end of a section because the row for a playlist index came back
// as a track row. So the tests come in two shapes: a table of intended answers per page, and
// invariants that hold for every page — the first of which is that `items` is the segments
// joined and nothing else, which is the property that makes the two unable to disagree.
//
// The second half is what a row *means*. A plan names each segment's list; a click names the
// list it drew and the index it drew it at. The two must resolve to one action, and a play
// action's index must be a position in the raw array — a filter narrowing the queue is what
// separates the drawn position from the readable one.
//
// Run:
//   QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -import tests/qml -input tests/qml
import QtQuick
import QtTest
import "../../ListShape.js" as ListShape
import "../../Sort.js" as Sort

TestCase {
  name: "ListShape"

  function track(key, title, artist) {
    return { key: key, title: title || ("Track " + key), artist: artist || "Artist" }
  }

  function card(id, title) {
    return { id: id, title: title || ("Playlist " + id) }
  }

  function tracks(count, prefix) {
    var out = []
    for (var i = 0; i < count; i++) out.push(track((prefix || "") + i))
    return out
  }

  function cards(count) {
    var out = []
    for (var i = 0; i < count; i++) out.push(card(i))
    return out
  }

  // A section page with playlists and tracks under them, which is the shape most of the
  // assertions below start from.
  function sectionState(extra) {
    var state = {
      view: "browse",
      browseSlug: "main",
      columns: 3,
      gridView: false,
      queue: tracks(3, "q"),
      playlists: cards(4),
      tracks: tracks(10, "t")
    }
    for (var key in extra) state[key] = extra[key]
    return state
  }

  function kinds(planned) {
    var out = []
    for (var i = 0; i < planned.segments.length; i++) out.push(planned.segments[i].kind)
    return out.join(",")
  }

  function counts(planned) {
    var out = []
    for (var i = 0; i < planned.segments.length; i++) out.push(planned.segments[i].count)
    return out.join(",")
  }

  function columnsOf(planned) {
    var out = []
    for (var i = 0; i < planned.segments.length; i++) out.push(planned.segments[i].columns)
    return out.join(",")
  }

  // -- the table ---------------------------------------------------------------

  // A section is its playlists and then its tracks, in one cursor order: the cards above and
  // the rows under them. The offset of the tracks is what every index-based action needs.
  function test_a_section_is_playlists_then_tracks() {
    var planned = ListShape.plan(sectionState())
    compare(kinds(planned), "playlists,tracks")
    compare(counts(planned), "4,10")
    compare(ListShape.offsetOf(planned, "tracks"), 4)
    compare(planned.items.length, 14)
    compare(planned.gallery, false)
    compare(planned.showsPlaylists, true)
  }

  // With the gallery on the playlists stand across the card, and a band of one column is the
  // rows under them. «Моя музыка» holds both bands, and its tab shows one.
  function test_a_gallery_stands_the_playlists_across() {
    var planned = ListShape.plan(sectionState({ gridView: true }))
    compare(columnsOf(planned), "3,1")
    compare(planned.gallery, true)

    // The tracks tab is the page's default and holds rows alone: no wall, no switch.
    var tracksTab = ListShape.plan(sectionState({ gridView: true, browseSlug: "all" }))
    compare(kinds(tracksTab), "tracks")
    compare(tracksTab.gallery, false)
    compare(tracksTab.showsPlaylists, false)
    compare(tracksTab.items.length, 10)
  }

  // «Моя музыка»'s other band: the playlists, as the wall or the rows the switch asks
  // for, and the switch is there to ask. The liked tracks are out of the cursor while
  // the cards are on screen, so Enter on a card can never play a track the reader is not
  // looking at.
  function test_my_music_switches_between_its_two_bands() {
    var wall = ListShape.plan(sectionState({ browseSlug: "all", myMusicTab: "playlists",
      gridView: true }))
    compare(kinds(wall), "playlists")
    compare(columnsOf(wall), "3")
    compare(wall.gallery, true)
    compare(wall.showsPlaylists, true)
    compare(ListShape.offsetOf(wall, "tracks"), -1)

    // With the gallery off the cards are rows, and the segment still carries the width a
    // wall would take — the same answer an artist's albums tab gives.
    var rows = ListShape.plan(sectionState({ browseSlug: "all", myMusicTab: "playlists" }))
    compare(kinds(rows), "playlists")
    compare(columnsOf(rows), "3")
    compare(rows.gallery, false)
    compare(rows.showsPlaylists, true)

    // The switch waits for the playlists band to load, then leaves with it: on the tracks
    // tab it would flip a wall nobody can see.
    var loading = ListShape.plan(sectionState({ browseSlug: "all", myMusicTab: "playlists",
      playlists: [], browseLoading: true }))
    compare(loading.showsPlaylists, true)
    compare(loading.segments.length, 0)

    // An old answer, not a spent switch: the tracks tab never asks for the wall.
    var tracks = ListShape.plan(sectionState({ browseSlug: "all", myMusicTab: "tracks",
      gridView: true, browseLoading: true }))
    compare(tracks.showsPlaylists, false)
  }

  // The friends page is two walls with their own answers: one friend is a row, two are a
  // wall, and each counts its own cards.
  function test_the_friends_page_is_two_bands_with_their_own_columns() {
    var one = ListShape.plan({
      view: "browse", browseSlug: "friends", gridView: true, columns: 4, browseSlugIsFriends: true,
      friends: cards(1), people: cards(3)
    })
    compare(kinds(one), "friends,people")
    // A wall of three stands three across, not four: a band never claims a column it has no
    // card for, or a step down would leave the wall.
    compare(columnsOf(one), "1,3")
    compare(one.friendsGallery, false)
    compare(one.recentGallery, true)
    compare(one.gallery, true)

    var rowed = ListShape.plan({ view: "browse", browseSlug: "friends", gridView: false,
      friends: cards(3), people: cards(3) })
    compare(columnsOf(rowed), "1,1")
    compare(rowed.gallery, false)
  }

  // Radio is a list like every other, and a filter narrows it (ADR-0001). It is never a wall
  // and never offers the representation switch.
  function test_radio_filters_and_is_never_a_wall() {
    var stations = [{ id: 1, name: "Джаз" }, { id: 2, name: "Рок" }]
    var planned = ListShape.plan({ view: "browse", browseSlug: "radiostations", gridView: true,
      columns: 3, stations: stations })
    compare(kinds(planned), "stations")
    compare(planned.items.length, 2)
    compare(planned.gallery, false)
    compare(planned.showsPlaylists, false)

    var narrowed = ListShape.plan({ view: "browse", browseSlug: "radiostations", gridView: true,
      columns: 3, stations: stations, filter: "джаз" })
    compare(narrowed.items.length, 1)
    compare(narrowed.items[0].name, "Джаз")
  }

  // The filter decides the shape as well as the rows: with every playlist filtered away there
  // is no wall to walk, and the switch that offers it has gone with the wall.
  function test_a_filter_that_hides_every_playlist_takes_the_wall_with_it() {
    var planned = ListShape.plan(sectionState({ gridView: true, filter: "no-such-thing" }))
    compare(kinds(planned), "")
    compare(planned.gallery, false)
    compare(planned.showsPlaylists, false)

    var listed = ListShape.plan(sectionState({ gridView: true, filter: "Track t" }))
    compare(kinds(listed), "tracks")
    compare(ListShape.offsetOf(listed, "tracks"), 0)
    compare(listed.gallery, false)
  }

  // A person's page is two bands under two tabs: the playlists tab is a wall of covers,
  // the tracks tab is rows and never a wall. The open playlist is tracks and nothing else,
  // whatever view it was opened from.
  function test_a_person_and_an_open_playlist_are_one_band_each() {
    var person = ListShape.plan({ view: "browse", browseSlug: "person", gridView: true,
      columns: 3, playlists: cards(5) })
    compare(kinds(person), "playlists")
    compare(columnsOf(person), "3")
    compare(person.gallery, true)
    compare(person.showsPlaylists, true)
    compare(person.items.length, 5)

    // The tracks tab keeps both arrays in `raw`, so a switch back needs no request, but
    // the playlists are not drawn: the cursor and the rows are the audio alone.
    var withAudio = ListShape.plan({ view: "browse", browseSlug: "person", personTab: "tracks",
      gridView: true, columns: 3, playlists: cards(5), tracks: tracks(4, "p") })
    compare(kinds(withAudio), "tracks")
    compare(columnsOf(withAudio), "1")
    compare(withAudio.items.length, 4)
    compare(withAudio.gallery, false)
    compare(withAudio.showsPlaylists, false)
    compare(ListShape.offsetOf(withAudio, "tracks"), 0)
    compare(withAudio.raw.playlists.length, 5)

    var opened = ListShape.plan({ view: "search", searchMode: "playlists", gridView: true,
      columns: 3, openPlaylist: { id: 7 }, playlistTracks: tracks(6),
      foundPlaylists: cards(9) })
    compare(kinds(opened), "playlistTracks")
    compare(columnsOf(opened), "1")
    compare(opened.gallery, false)
    compare(opened.items.length, 6)
  }

  // A search shows results once it has run, the recent queries while the query is one
  // character, and the suggestions when the search found nothing.
  function test_a_search_shows_results_history_or_suggestions() {
    var results = ListShape.plan({ view: "search", searchState: "results", queryLength: 4,
      results: tracks(5, "r") })
    compare(kinds(results), "results")

    var history = ListShape.plan({ view: "search", searchState: "typing", queryLength: 1,
      history: ["radiohead", "kino"] })
    compare(kinds(history), "history")
    compare(history.items[0], "radiohead")

    var empty = ListShape.plan({ view: "search", searchState: "results", queryLength: 4,
      results: [], suggestions: tracks(3, "s") })
    compare(kinds(empty), "suggestions")

    var playlists = ListShape.plan({ view: "search", searchMode: "playlists", gridView: true,
      columns: 3, foundPlaylists: cards(3), searchState: "results", queryLength: 4 })
    compare(kinds(playlists), "playlists")
    compare(playlists.gallery, true)
    compare(playlists.showsPlaylists, true)
  }

  // The artist search answers in cards, and the switch that turns a wall into rows means
  // the same thing here as on the playlists page. Staying on «Треки» must not leave a
  // leftover track list under the artists, which is why the mode itself is part of the plan.
  function test_an_artist_search_is_a_wall_of_cards() {
    var artists = [{ id: "1", name: "King Crimson" }, { id: "2", name: "Kino" }]
    var wall = ListShape.plan({ view: "search", searchMode: "artists", artistScope: "artists",
      searchState: "results", queryLength: 5, gridView: true, columns: 3,
      artists: artists, results: tracks(4, "stale") })
    compare(kinds(wall), "artists")
    compare(columnsOf(wall), "2")
    compare(wall.gallery, true)
    compare(wall.showsPlaylists, true)
    compare(wall.items.length, 2)

    var rows = ListShape.plan({ view: "search", searchMode: "artists", artistScope: "artists",
      searchState: "results", queryLength: 5, gridView: false, columns: 3,
      artists: artists, results: tracks(4, "stale") })
    compare(kinds(rows), "artists")
    compare(rows.gallery, false)
  }

  // Both the recent queries and the suggestions belong to the track search: a suggestion
  // that opens a track is not a suggestion for an artist search, and a mode that showed
  // them under an artist wall would draw two vocabularies at once.
  function test_the_artist_search_shows_no_track_vocabulary() {
    var typing = ListShape.plan({ view: "search", searchMode: "artists", artistScope: "artists",
      searchState: "typing", queryLength: 1, history: [{ query: "Kino" }],
      suggestions: [{ title: "Kino" }], artists: cards(2) })
    compare(typing.lists.history.length, 0)
    compare(typing.lists.suggestions.length, 0)

    var results = ListShape.plan({ view: "search", searchMode: "artists", artistScope: "artists",
      searchState: "results", queryLength: 3, artists: cards(2),
      suggestions: [{ title: "Kino" }] })
    compare(results.lists.suggestions.length, 0)
    compare(kinds(results), "artists")
  }

  // The same box's songs scope answers in tracks: the query is a name, the list is what
  // that name wrote, and the artist cards of the other scope are not drawn under it — a
  // stale wall from the last answer is the disagreement the plan exists to prevent.
  function test_the_artist_tracks_scope_answers_in_tracks() {
    var found = ListShape.plan({ view: "search", searchMode: "artists", artistScope: "tracks",
      searchState: "results", queryLength: 3, results: tracks(2, "s"),
      artists: cards(3) })
    compare(kinds(found), "results")
    compare(found.items.length, 2)
    compare(found.lists.artists.length, 0)
    compare(found.showsPlaylists, false)

    // The cards scope draws no songs, the same way: one of the two is the page.
    var walls = ListShape.plan({ view: "search", searchMode: "artists", artistScope: "artists",
      searchState: "results", queryLength: 3, artists: [{ id: "1", name: "CWH" }],
      results: tracks(2, "s") })
    compare(kinds(walls), "artists")
    compare(walls.lists.results.length, 0)

    // While the field is short the songs scope draws the track vocabulary it shares with
    // the track mode: the recent queries, and suggestions when nothing came back.
    var typing = ListShape.plan({ view: "search", searchMode: "artists", artistScope: "tracks",
      searchState: "typing", queryLength: 1, history: ["cwh"] })
    compare(kinds(typing), "history")

    var empty = ListShape.plan({ view: "search", searchMode: "artists", artistScope: "tracks",
      searchState: "results", queryLength: 3, results: [],
      suggestions: ["cwh mix"] })
    compare(kinds(empty), "suggestions")
  }

  // An artist's page is two tabs, and only the band of the tab on screen is the list: the
  // records under «Альбомы», the tracks under «Треки». The band that is off screen is
  // absent from `lists`, not merely skipped in the segments — the delegates and the cursor
  // both read `lists`, and an emptied band is the only answer the two cannot disagree on.
  function test_an_artist_page_draws_the_tab_that_is_on_screen() {
    var albums = ListShape.plan({ view: "browse", browseSlug: "artist", artistTab: "albums",
      gridView: true, columns: 3, playlists: cards(2), tracks: tracks(30, "a") })
    compare(kinds(albums), "playlists")
    compare(albums.gallery, true)
    compare(albums.showsPlaylists, true)
    compare(albums.items.length, 2)
    compare(albums.lists.tracks.length, 0)

    var trackRows = ListShape.plan({ view: "browse", browseSlug: "artist",
      artistTab: "tracks", gridView: true, columns: 3,
      playlists: cards(2), tracks: tracks(30, "a") })
    compare(kinds(trackRows), "tracks")
    compare(ListShape.offsetOf(trackRows, "tracks"), 0)
    compare(trackRows.gallery, false)
    compare(trackRows.showsPlaylists, false)
    compare(trackRows.lists.playlists.length, 0)
    compare(trackRows.items.length, 30)

    // A plan without a tab is the tracks: that is the tab the page opens on.
    var opened = ListShape.plan({ view: "browse", browseSlug: "artist",
      playlists: cards(2), tracks: tracks(5, "a") })
    compare(kinds(opened), "tracks")

    // An artist with no records still draws the albums tab as the empty page it is.
    var noAlbums = ListShape.plan({ view: "browse", browseSlug: "artist",
      artistTab: "albums", playlists: [], tracks: tracks(5, "a") })
    compare(noAlbums.segments.length, 0)
    compare(noAlbums.showsPlaylists, false)
  }

  // Nothing to walk is not an error: an empty page, or a view with no list at all.
  function test_an_empty_page_is_an_empty_plan() {
    var empty = ListShape.plan({ view: "browse", browseSlug: "main" })
    compare(empty.segments.length, 0)
    compare(empty.items.length, 0)
    compare(empty.gallery, false)
    compare(ListShape.slotAt(empty, 0), null)
    compare(ListShape.offsetOf(empty, "tracks"), -1)

    var settings = ListShape.plan({ view: "settings", queue: tracks(3) })
    compare(settings.items.length, 0)
  }

  // Every list is emptied while the view, page or band on screen does not draw it. The
  // table fills every array on purpose: a list that survives a view it does not belong to
  // is exactly what the rule is about, and a state with only the right array set would
  // hide it. `raw` is asserted separately, because "not drawn" is not "gone".
  function filledState(extra) {
    var state = {
      view: "queue", columns: 3,
      queue: tracks(2, "q"), playlistTracks: tracks(2, "p"), playlists: cards(2),
      tracks: tracks(2, "t"), friends: cards(2),
      people: cards(2), stations: [{ id: 1, name: "Джаз" }], foundPlaylists: cards(2),
      artists: cards(2), results: tracks(2, "r"), history: ["kino"],
      suggestions: ["kino mix"], queryLength: 3, searchState: "results"
    }
    for (var key in extra) state[key] = extra[key]
    return state
  }

  function listNames(lists) {
    var out = []
    for (var name in lists) {
      if (lists[name].length > 0) out.push(name)
    }
    out.sort()
    return out.join(",")
  }

  function familiesOf(planned) {
    return planned.families ? planned.families.join(",") : ""
  }

  function drawnLists(planned) {
    return listNames(planned.lists)
  }

  function test_the_view_page_or_band_decides_which_lists_are_drawn() {
    var cases = [
      { state: {}, lists: "queue" },
      { state: { view: "browse", browseSlug: "main" }, lists: "playlists,tracks" },
      { state: { view: "browse", browseSlug: "person" }, lists: "playlists" },
      { state: { view: "browse", browseSlug: "person", personTab: "playlists" }, lists: "playlists" },
      { state: { view: "browse", browseSlug: "person", personTab: "tracks" }, lists: "tracks" },
      { state: { view: "browse", browseSlug: "friends" }, lists: "friends,people" },
      { state: { view: "browse", browseSlug: "radiostations" }, lists: "stations" },
      { state: { view: "browse", browseSlug: "artist", artistTab: "albums" }, lists: "playlists" },
      { state: { view: "browse", browseSlug: "artist", artistTab: "tracks" }, lists: "tracks" },
      { state: { view: "browse", browseSlug: "all", myMusicTab: "playlists" }, lists: "playlists" },
      { state: { view: "browse", browseSlug: "all", myMusicTab: "tracks" }, lists: "tracks" },
      { state: { view: "search", searchMode: "playlists" }, lists: "foundPlaylists" },
      { state: { view: "search", searchMode: "artists", artistScope: "artists" }, lists: "artists" },
      { state: { view: "search", searchMode: "artists", artistScope: "tracks" }, lists: "results" },
      { state: { view: "search" }, lists: "results" },
      { state: { view: "search", searchState: "typing", queryLength: 1 }, lists: "history" },
      { state: { view: "search", results: [] }, lists: "suggestions" },
      { state: { view: "settings" }, lists: "" }
    ]
    for (var i = 0; i < cases.length; i++) {
      compare(drawnLists(ListShape.plan(filledState(cases[i].state))), cases[i].lists)
    }
  }

  // The sort menu's only question is "which sortable families are drawn". The answer is
  // read from the segments, in cursor order and without duplicates, so a page that draws
  // two bands offers both and a band the page keeps off screen offers nothing.
  function test_the_plan_answers_the_sortable_families_of_the_drawn_lists() {
    var cases = [
      { name: "a section", state: { view: "browse", browseSlug: "main" }, families: "playlists,tracks" },
      { name: "a person's playlists", state: { view: "browse", browseSlug: "person" }, families: "playlists" },
      { name: "a person's tracks", state: { view: "browse", browseSlug: "person", personTab: "tracks" }, families: "tracks" },
      { name: "an artist's albums", state: { view: "browse", browseSlug: "artist", artistTab: "albums" }, families: "playlists" },
      { name: "an artist's tracks", state: { view: "browse", browseSlug: "artist", artistTab: "tracks" }, families: "tracks" },
      { name: "My Music's playlists", state: { view: "browse", browseSlug: "all", myMusicTab: "playlists" }, families: "playlists" },
      { name: "My Music's tracks", state: { view: "browse", browseSlug: "all", myMusicTab: "tracks" }, families: "tracks" },
      { name: "Favorites", state: { view: "browse", browseSlug: "favorites" }, families: "playlists" },
      { name: "an open playlist", state: { view: "browse", browseSlug: "main", openPlaylist: { id: 9 } }, families: "tracks" },
      { name: "the queue", state: { view: "queue" }, families: "" },
      { name: "Settings", state: { view: "settings" }, families: "" },
      { name: "Friends", state: { view: "browse", browseSlug: "friends" }, families: "" },
      { name: "Radio", state: { view: "browse", browseSlug: "radiostations" }, families: "" },
      { name: "a playlist search", state: { view: "search", searchMode: "playlists" }, families: "playlists" },
      { name: "a track search", state: { view: "search", searchMode: "tracks" }, families: "tracks" },
      { name: "an artist-card search", state: { view: "search", searchMode: "artists", artistScope: "artists" }, families: "" }
    ]
    for (var i = 0; i < cases.length; i++) {
      compare(familiesOf(ListShape.plan(filledState(cases[i].state))), cases[i].families,
        cases[i].name)
    }
  }

  // A family whose List is empty is not a family the page can order: a menu row that
  // reorders nothing is a row to read past. The rule is the segment's, so a filter that
  // empties one band takes that family with it.
  function test_a_family_with_no_drawn_segment_is_not_offered() {
    compare(familiesOf(ListShape.plan(sectionState({ playlists: [] }))), "tracks")
    compare(familiesOf(ListShape.plan(sectionState({ tracks: [] }))), "playlists")
    compare(familiesOf(ListShape.plan(sectionState({ playlists: [], tracks: [] }))), "")
    compare(familiesOf(ListShape.plan(sectionState({ filter: "Track t" }))), "tracks")
    compare(familiesOf(ListShape.plan(sectionState({ filter: "no-such-thing" }))), "")
    // The raw arrays still hold both lists: the answer is about what is drawn, not what
    // the session remembers.
    var filtered = ListShape.plan(sectionState({ filter: "Track t", playlists: cards(4) }))
    compare(filtered.raw.playlists.length, 4)
  }

  // Both directions of the menu's claim, on every page shape: an offered family is drawn,
  // and a drawn segment's family is offered. A family the plan classified as sortable but
  // did not offer — or offered without a segment — would make the menu disagree with the
  // rows it describes.
  function test_every_offered_family_has_a_segment_and_every_segment_family_is_offered() {
    var states = [
      sectionState(),
      sectionState({ gridView: true }),
      sectionState({ filter: "Track" }),
      { view: "queue", queue: tracks(4, "q") },
      { view: "browse", browseSlug: "friends", friends: cards(2), people: cards(3), gridView: true },
      { view: "browse", browseSlug: "person", playlists: cards(2), tracks: tracks(3, "p") },
      { view: "browse", browseSlug: "person", personTab: "tracks",
        playlists: cards(2), tracks: tracks(3, "p") },
      { view: "browse", browseSlug: "radiostations", stations: [{ id: 1, name: "Да" }] },
      { view: "browse", browseSlug: "artist", artistTab: "albums", playlists: cards(2), tracks: tracks(3, "a") },
      { view: "browse", browseSlug: "artist", artistTab: "tracks", playlists: cards(2), tracks: tracks(3, "a") },
      { view: "browse", browseSlug: "all", myMusicTab: "playlists", playlists: cards(2), tracks: tracks(3, "m") },
      { view: "browse", browseSlug: "all", myMusicTab: "tracks", playlists: cards(2), tracks: tracks(3, "m") },
      { view: "browse", browseSlug: "favorites", playlists: cards(2) },
      { view: "search", searchMode: "playlists", searchState: "results", queryLength: 3,
        foundPlaylists: cards(2) },
      { view: "search", searchState: "results", queryLength: 3, results: tracks(3, "r") },
      { view: "search", searchMode: "artists", artistScope: "artists",
        searchState: "results", queryLength: 3, artists: cards(2) },
      { view: "settings" }
    ]
    for (var i = 0; i < states.length; i++) {
      var planned = ListShape.plan(states[i])
      var expected = []
      for (var s = 0; s < planned.segments.length; s++) {
        var family = Sort.family(planned.segments[s].list)
        if (family !== "" && expected.indexOf(family) < 0) expected.push(family)
      }
      compare(familiesOf(planned), expected.join(","))
      for (var f = 0; f < planned.families.length; f++) {
        var offered = planned.families[f]
        var drawn = false
        for (var t = 0; t < planned.segments.length; t++) {
          if (Sort.family(planned.segments[t].list) === offered) drawn = true
        }
        verify(drawn, offered)
      }
      for (var u = 0; u < planned.segments.length; u++) {
        var segmentFamily = Sort.family(planned.segments[u].list)
        if (segmentFamily !== "") verify(planned.families.indexOf(segmentFamily) >= 0, segmentFamily)
      }
    }
  }

  // The Plan classifies a List through the ordering module, not through a second table:
  // every name the Plan files has one answer, and that answer is `Sort.family`'s.
  function test_the_plan_and_the_store_name_the_same_families() {
    var expected = {
      playlistTracks: "tracks",
      playlists: "playlists",
      foundPlaylists: "playlists",
      tracks: "tracks",
      results: "tracks",
      queue: "",
      friends: "",
      people: "",
      stations: "",
      artists: "",
      history: "",
      suggestions: ""
    }
    for (var name in expected) {
      compare(ListShape.familyOf(name), expected[name], name)
      compare(Sort.family(name), expected[name], name)
    }
    var planned = ListShape.plan(filledState())
    var missing = []
    for (var listName in planned.lists) {
      if (expected[listName] === undefined) missing.push(listName)
    }
    compare(missing.join(","), "")
  }

  // An off-screen list is empty in `lists` and untouched in `raw`: the session still has
  // every track, so returning to the view needs no request and the order is the same one.
  function test_an_off_screen_list_keeps_its_raw_array() {
    var queue = tracks(100, "q")
    var planned = ListShape.plan(sectionState({ queue: queue }))
    compare(planned.lists.queue.length, 0)
    compare(planned.raw.queue.length, 100)
    compare(planned.raw.queue[0].key, "q0")
    compare(planned.raw.queue[99].key, "q99")

    var away = ListShape.plan({ view: "search", searchState: "typing", queryLength: 0,
      queue: queue, history: ["kino"] })
    compare(away.lists.queue.length, 0)
    compare(away.raw.queue.length, 100)

    var back = ListShape.plan({ view: "queue", queue: queue })
    compare(back.lists.queue.length, 100)
    compare(back.lists.queue[0].key, "q0")
    compare(back.lists.queue[99].key, "q99")
  }

  // The filter is reapplied to the same raw array on the way back, not left behind with
  // the view that had it: the restored list is the one the reader left.
  function test_returning_to_a_view_restores_its_filter() {
    var queue = [track("b"), track("a"), track("c")]
    var away = ListShape.plan({ view: "browse", browseSlug: "main", queue: queue,
      filter: "Track a" })
    compare(away.lists.queue.length, 0)

    var back = ListShape.plan({ view: "queue", queue: queue, filter: "Track a" })
    compare(back.lists.queue.length, 1)
    compare(back.lists.queue[0].key, "a")

    var whole = ListShape.plan({ view: "queue", queue: queue })
    compare(whole.lists.queue.length, 3)
    compare(whole.lists.queue[0].key, "b")
    compare(whole.lists.queue[2].key, "c")
  }

  // A playlist opened over Search or Browse is the list on screen, whatever view it was
  // opened from. The view's own lists are emptied, so a stale result or section cannot
  // stand under the drawn tracks.
  function test_an_open_playlist_draws_over_any_view() {
    var state = filledState({
      view: "search", searchMode: "playlists", openPlaylist: { id: 9 },
      playlistTracks: tracks(5, "p")
    })
    var planned = ListShape.plan(state)
    compare(kinds(planned), "playlistTracks")
    compare(planned.items.length, 5)
    compare(drawnLists(planned), "playlistTracks")
    compare(planned.raw.foundPlaylists.length, 2)
    compare(planned.raw.playlistTracks.length, 5)

    var fromBrowse = ListShape.plan(filledState({ view: "browse", browseSlug: "main",
      openPlaylist: { id: 9 }, playlistTracks: tracks(2, "p") }))
    compare(kinds(fromBrowse), "playlistTracks")
    compare(drawnLists(fromBrowse), "playlistTracks")
  }

  // The band the card's virtualized list draws is the plan's answer, not the tab's: an
  // open playlist outranks the view, so «Очередь» pressed over one must not empty it, and
  // a page with no track band has no rows to virtualize.
  function test_the_track_band_follows_the_plan_not_the_view() {
    compare(ListShape.trackKindOf(ListShape.plan(filledState({ view: "queue" }))), "queue")
    compare(ListShape.trackKindOf(ListShape.plan(filledState({
      view: "search", searchMode: "tracks", searchState: "results" }))), "results")
    compare(ListShape.trackKindOf(ListShape.plan(filledState({
      view: "browse", browseSlug: "main" }))), "tracks")

    var opened = ListShape.plan(filledState({ view: "queue", openPlaylist: { id: 9 } }))
    compare(ListShape.trackKindOf(opened), "playlistTracks")
    compare(opened.lists.playlistTracks.length, 2)

    compare(ListShape.trackKindOf(ListShape.plan(filledState({
      view: "browse", browseSlug: "friends", gridView: true }))), "")
  }

  // A filter or a sort belongs to the list it was applied to. Asking the plan for another
  // view must not rewrite the off-screen array: its length and order stay the session's.
  function test_a_filter_does_not_rewrite_an_off_screen_list() {
    var queue = [track("c"), track("a"), track("b")]
    var planned = ListShape.plan({ view: "browse", browseSlug: "main",
      queue: queue, filter: "a" })
    compare(planned.lists.queue.length, 0)
    compare(planned.raw.queue.length, 3)
    compare(planned.raw.queue[0].key, "c")
    compare(planned.raw.queue[1].key, "a")
    compare(planned.raw.queue[2].key, "b")
  }

  // The card has two bodies and one plan. The body that is not the popup's shape gets
  // every list empty, so its repeaters build nothing; the shape on screen gets the plan's
  // lists unchanged. One helper answers both, so no repeater guards its own model.
  function test_only_the_shape_on_screen_draws_a_list() {
    var planned = ListShape.plan(filledState({ view: "queue" }))
    var hidden = ListShape.listsFor(planned, false)
    compare(listNames(hidden), "")
    compare(hidden.queue.length, 0)
    compare(hidden.results.length, 0)

    var shown = ListShape.listsFor(planned, true)
    compare(listNames(shown), "queue")
    compare(shown.queue.length, 2)
    compare(shown.queue[0].key, "q0")
    compare(planned.raw.queue.length, 2)
  }

  // -- the invariants every page keeps -----------------------------------------

  // The property that makes the two halves unable to disagree: `items` is exactly the
  // segments joined, each segment starts where the last one ended, and no segment is empty.
  function test_the_segments_join_into_the_cursor_list() {
    var states = [
      sectionState(),
      sectionState({ gridView: true }),
      sectionState({ filter: "Track" }),
      { view: "queue", queue: tracks(4, "q") },
      { view: "browse", browseSlug: "friends", friends: cards(2), people: cards(3), gridView: true, columns: 4 },
      { view: "browse", browseSlug: "person", playlists: cards(2), tracks: tracks(3, "p"), gridView: true, columns: 3 },
      { view: "browse", browseSlug: "person", personTab: "tracks",
        playlists: cards(2), tracks: tracks(3, "p"), gridView: true, columns: 3 },
      { view: "browse", browseSlug: "radiostations", stations: [{ id: 1, name: "Джаз" }] },
      { view: "search", searchState: "results", queryLength: 3, results: tracks(3, "r") },
      { view: "search", searchMode: "artists", searchState: "results", queryLength: 3,
        gridView: true, columns: 3, artists: cards(2) },
      { view: "search", searchMode: "artists", artistScope: "tracks",
        searchState: "results", queryLength: 3, results: tracks(3, "s") },
      { view: "browse", browseSlug: "artist", artistTab: "albums",
        playlists: cards(2), tracks: tracks(3, "a") },
      { view: "browse", browseSlug: "artist", artistTab: "tracks",
        playlists: cards(2), tracks: tracks(3, "a") }
    ]
    for (var i = 0; i < states.length; i++) {
      var planned = ListShape.plan(states[i])
      var joined = 0
      for (var s = 0; s < planned.segments.length; s++) {
        var segment = planned.segments[s]
        compare(segment.offset, joined)
        verify(segment.count > 0)
        verify(segment.columns >= 1)
        verify(segment.columns <= segment.count)
        joined += segment.count
      }
      compare(planned.items.length, joined)
    }
  }

  // Every index the cursor can hold belongs to exactly one segment, and `slotAt` says where.
  function test_every_index_falls_in_one_segment() {
    var planned = ListShape.plan(sectionState({ gridView: true }))
    compare(ListShape.slotAt(planned, -1), null)
    for (var i = 0; i < planned.items.length; i++) {
      var slot = ListShape.slotAt(planned, i)
      verify(slot !== null)
      compare(planned.items[i], planned.lists[slot.kind === "tracks" ? "tracks" : "playlists"][slot.index])
    }
    compare(ListShape.slotAt(planned, planned.items.length), null)
    // The row above the offset of the tracks is a playlist, and the row at it is a track:
    // this is the bug that scrolled the reveal to the far end of a section.
    compare(ListShape.slotAt(planned, 3).kind, "playlists")
    compare(ListShape.slotAt(planned, 4).kind, "tracks")
    compare(ListShape.slotAt(planned, 4).index, 0)
  }

  // The filter is the same filter on every list, and a row is matched on its title, its
  // artist or its name — the last one being all a station has.
  function test_the_filter_matches_title_artist_and_name() {
    var rows = [track("1", "Kino", "Gruppa Krovi"), track("2", "Aria", "Bekpearl"),
      { id: 3, name: "Джаз" }]
    compare(ListShape.filtered(rows, "kino").length, 1)
    compare(ListShape.filtered(rows, "aer").length, 0)
    compare(ListShape.filtered(rows, "bekpearl").length, 1)
    compare(ListShape.filtered(rows, "джаз").length, 1)
    compare(ListShape.filtered(rows, "   ").length, 3)
    compare(ListShape.filtered(rows, "KINO")[0].key, "1")
  }

  // A delegate is handed a copy of the element, so identity fails while the track is the
  // same one: the key is the fallback, and a wrong index plays the wrong song.
  function test_index_of_falls_back_to_the_track_key() {
    var rows = [track("1"), track("2")]
    compare(ListShape.indexOf(rows, rows[1]), 1)
    compare(ListShape.indexOf(rows, { key: "2", title: "a copy" }), 1)
    compare(ListShape.indexOf(rows, { key: "9" }), -1)
    compare(ListShape.indexOf(rows, null), -1)
  }

  // -- what a row means --------------------------------------------------------

  function namesOf(planned) {
    var out = []
    for (var i = 0; i < planned.segments.length; i++) out.push(planned.segments[i].list)
    return out.join(",")
  }

  // A click names the list it drew; Enter names its segment's list and its own index. If the
  // two ever named different arrays the two roads would mean different rows, so this table
  // pins the name every page's segment carries.
  function test_a_segment_names_the_list_it_was_cut_from() {
    var cases = [
      { state: { view: "queue", queue: tracks(2) }, lists: "queue" },
      { state: { view: "browse", browseSlug: "main", playlists: cards(2), tracks: tracks(2) },
        lists: "playlists,tracks" },
      { state: { view: "browse", browseSlug: "person", playlists: cards(2) },
        lists: "playlists" },
      { state: { view: "browse", browseSlug: "friends", friends: cards(1), people: cards(2) },
        lists: "friends,people" },
      { state: { view: "browse", browseSlug: "radiostations", stations: [{ id: 1, name: "Jazz" }] },
        lists: "stations" },
      { state: { view: "search", searchMode: "playlists", searchState: "results",
        queryLength: 3, foundPlaylists: cards(2) }, lists: "foundPlaylists" },
      { state: { view: "search", searchMode: "artists", artistScope: "artists",
        searchState: "results", queryLength: 3, artists: cards(2) }, lists: "artists" },
      { state: { view: "search", searchMode: "artists", artistScope: "tracks",
        searchState: "results", queryLength: 3, results: tracks(2) }, lists: "results" },
      { state: { view: "search", searchState: "results", queryLength: 3, results: tracks(2) },
        lists: "results" },
      { state: { view: "search", searchState: "typing", queryLength: 1, history: ["kino"] },
        lists: "history" },
      { state: { view: "search", searchState: "typing", queryLength: 2, suggestions: ["kino"] },
        lists: "suggestions" },
      { state: { view: "browse", browseSlug: "main", openPlaylist: { title: "P" },
        playlistTracks: tracks(2) }, lists: "playlistTracks" }
    ]
    for (var i = 0; i < cases.length; i++) {
      compare(namesOf(ListShape.plan(cases[i].state)), cases[i].lists)
    }
  }

  // Every list the plan files is a list a row can be started from, and every segment names
  // one of them. A list missing from the table is a page whose rows do nothing.
  function test_every_list_the_plan_files_has_an_intent() {
    var planned = ListShape.plan(sectionState())
    var missing = []
    for (var name in planned.lists) {
      if (!ListShape.INTENTS[name]) missing.push(name)
    }
    compare(missing.join(","), "")
    for (var s = 0; s < planned.segments.length; s++) {
      verify(planned.lists[planned.segments[s].list] !== undefined)
    }
  }

  // The bug this table exists for: with a filter on, the row drawn at position 0 is not the
  // first track of the queue, and `jump 0` plays the wrong song. The action's index is a
  // position in the raw array, which is what every command reads.
  function test_a_play_intent_carries_the_raw_index() {
    var queue = [track("a", "Alpha"), track("b", "Bravo"), track("c", "Charlie")]
    var planned = ListShape.plan({ view: "queue", queue: queue, filter: "charlie" })
    compare(planned.lists.queue.length, 1)
    var action = ListShape.actionAt(planned, "queue", 0)
    compare(action.kind, "playQueue")
    compare(action.index, 2)

    var section = ListShape.plan(sectionState({ filter: "t7" }))
    compare(ListShape.actionAt(section, "tracks", 0).index, 7)

    var opened = ListShape.plan(sectionState({
      openPlaylist: { title: "P" }, playlistTracks: tracks(4, "p"), filter: "p3"
    }))
    compare(ListShape.actionAt(opened, "playlistTracks", 0).kind, "playPlaylist")
    compare(ListShape.actionAt(opened, "playlistTracks", 0).index, 3)

    var found = ListShape.plan({ view: "search", searchState: "results", queryLength: 3,
      results: tracks(4, "r"), filter: "r2" })
    compare(ListShape.actionAt(found, "results", 0).kind, "playSearch")
    compare(ListShape.actionAt(found, "results", 0).index, 2)
  }

  // Everything that acts on a whole thing carries the thing, not a position: opening a
  // playlist or a person, starting a station, and a query which carries its text.
  function test_the_other_intents_carry_the_thing_itself() {
    var section = ListShape.plan(sectionState())
    var playlist = section.lists.playlists[1]
    var opened = ListShape.actionAt(section, "playlists", 1)
    compare(opened.kind, "openPlaylist")
    compare(opened.item, playlist)
    compare(opened.index, -1)

    var people = ListShape.plan({ view: "browse", browseSlug: "friends", friends: cards(2) })
    compare(ListShape.actionAt(people, "friends", 0).kind, "openPerson")
    compare(String(ListShape.actionAt(people, "friends", 0).item.id), "0")

    // An artist card carries the artist, so the page is opened by id rather than by
    // searching the painted name again.
    var artists = ListShape.plan({ view: "search", searchMode: "artists", artistScope: "artists",
      searchState: "results", queryLength: 3,
      artists: [{ id: "170", name: "King Crimson" }] })
    var card = artists.lists.artists[0]
    compare(ListShape.actionAt(artists, "artists", 0).kind, "openArtist")
    compare(ListShape.actionAt(artists, "artists", 0).item, card)
    compare(String(ListShape.actionAt(artists, "artists", 0).item.id), "170")

    var radio = ListShape.plan({ view: "browse", browseSlug: "radiostations",
      stations: [{ id: 4, name: "Jazz" }] })
    compare(ListShape.actionAt(radio, "stations", 0).kind, "playStation")
    compare(ListShape.actionAt(radio, "stations", 0).item.id, 4)

    var typing = ListShape.plan({ view: "search", searchState: "typing", queryLength: 1,
      history: ["kino"] })
    compare(ListShape.actionAt(typing, "history", 0).kind, "query")
    compare(ListShape.actionAt(typing, "history", 0).text, "kino")
  }

  // Nothing to do is an answer too: it is what lets Enter keep its old meaning on an empty
  // list, and what keeps a stale index from reaching a command.
  function test_nothing_to_do_is_null() {
    var planned = ListShape.plan(sectionState())
    compare(ListShape.actionAt(planned, "playlists", -1), null)
    compare(ListShape.actionAt(planned, "playlists", 4), null)
    compare(ListShape.actionAt(planned, "nowhere", 0), null)
    compare(ListShape.actionAt(planned, "stations", 0), null)
    compare(ListShape.actionAt(null, "playlists", 0), null)
    var empty = ListShape.plan({ view: "queue", queue: [] })
    compare(ListShape.actionAt(empty, "queue", 0), null)
  }

  // The cursor's road and the delegate's road are one function: for every row of a page the
  // segment's own index resolves to the same action a click at that drawn index resolves to.
  function test_enter_and_a_click_ask_the_same_question() {
    var planned = ListShape.plan(sectionState({ gridView: true }))
    for (var i = 0; i < planned.items.length; i++) {
      var slot = ListShape.slotAt(planned, i)
      var byEnter = ListShape.actionAt(planned, slot.list, slot.index)
      var byClick = ListShape.actionAt(planned, slot.list, slot.index)
      compare(byEnter.kind, byClick.kind)
      compare(byEnter.index, byClick.index)
      compare(byEnter.item, planned.items[i])
    }
  }
}
