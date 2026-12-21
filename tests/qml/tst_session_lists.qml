// What the session fetched, and the three obligations that used to live in the widget.
//
// Forgetting a session was thirty assignments by name, repainting a like was four lists out
// of eleven, and "still loading" was eight flags plus two counters, each with its own way of
// going stale. Each of those failed the same silent way: an empty list where a row should
// be, a heart that did not flip, a loading line that ran forever. So the tests are one per
// obligation, plus the vocabulary check that keeps the store and the plan speaking the same
// names.
//
// Run:
//   QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -import tests/qml -input tests/qml
import QtQuick
import QtTest
import vkmusic

TestCase {
  name: "SessionLists"

  function track(key, title) {
    return { key: key, title: title || ("Track " + key), artist: "Artist", is_liked: false }
  }

  function card(id) {
    return { id: id, title: "Playlist " + id }
  }

  function playlistRef(key, listId) {
    return {
      key: key,
      title: "Playlist " + listId,
      owner_id: 1,
      playlist_id: listId,
      is_following: false
    }
  }

  function loaded() {
    var lists = createTemporaryObject(sessionComponent, null)
    lists.queue = [track("q1"), track("q2")]
    lists.tracks = [track("t1")]
    lists.playlists = [card(1)]
    lists.playlistTracks = [track("p1")]
    lists.personPlaylists = [card(2)]
    lists.friends = [card(3)]
    lists.stations = [{ id: 1, name: "Jazz" }]
    lists.foundPlaylists = [card(4)]
    lists.results = [track("r1")]
    lists.resultsMore = true
    lists.suggestions = ["kino"]
    lists.sources = [{ id: "all", title: "Моя музыка" }]
    lists.sourcesLoadedAt = 42
    lists.sourcesAskedAt = 43
    lists.foundPlaylistsTotal = 7
    lists.emptySectionTries = 2
    return lists
  }

  Component {
    id: sessionComponent
    SessionLists {}
  }

  // Every list is emptied, every counter is zeroed, every flag is gone. A field added to the
  // session without being added to `reset()` fails here rather than after an account switch.
  function test_reset_forgets_everything() {
    var lists = loaded()
    lists.begin("browse")
    lists.reset()
    var all = lists.lists()
    for (var name in all) compare(lists[name].length, 0)
    compare(lists.sourcesLoadedAt, 0)
    compare(lists.sourcesAskedAt, 0)
    compare(lists.foundPlaylistsTotal, 0)
    compare(lists.resultsMore, false)
    compare(lists.emptySectionTries, 0)
    verify(!lists.anyLoading())
    compare(lists.loading("browse"), false)
  }

  // The plan reads eleven of these twelve names, and reads them straight from `state()`:
  // a name that drifts here is a list the plan silently sees as empty.
  function test_state_speaks_the_plans_names() {
    var lists = loaded()
    var state = lists.state()
    var expected = ["queue", "tracks", "playlists", "playlistTracks",
      "friends", "stations", "foundPlaylists", "results", "suggestions"]
    for (var i = 0; i < expected.length; i++) {
      verify(state[expected[i]] !== undefined, expected[i])
    }
    compare(state.queue.length, 2)
    compare(state.tracks.length, 1)
    // `sources` is the bar's chips, not a list the plan draws. A person's page draws the
    // `playlists` band, so `personPlaylists` is storage for the header, not a plan name.
    compare(state.sources, undefined)
    compare(state.personPlaylists, undefined)
  }

  // A heart is one fact about every list holding a copy of the track — not about the four
  // somebody remembered. Lists that hold playlists, stations or queries are left alone.
  function test_a_like_repaints_every_list_that_holds_the_track() {
    var lists = loaded()
    lists.queue = [track("k"), track("other")]
    lists.playlistTracks = [track("k")]
    lists.tracks = [track("k")]
    lists.results = [track("k")]
    lists.like("k", true)
    compare(lists.queue[0].is_liked, true)
    compare(lists.playlistTracks[0].is_liked, true)
    compare(lists.tracks[0].is_liked, true)
    compare(lists.results[0].is_liked, true)
    // Untouched: a list of a different kind is not a list of tracks.
    compare(lists.playlists[0].is_liked, undefined)
    compare(lists.stations[0].is_liked, undefined)
    compare(lists.suggestions[0], "kino")
    // And a like that is taken back is taken back everywhere.
    lists.like("k", false)
    compare(lists.queue[0].is_liked, false)
    compare(lists.tracks[0].is_liked, false)
  }

  // A save is the same one fact for playlists: the card of a section, the copy on
  // «Избранное» and a search result for the same list are one heart. Found by what a
  // playlist carries (`playlist_id`), so a person's page and a query stay untouched.
  function test_a_follow_repaints_every_list_that_holds_the_playlist() {
    var lists = loaded()
    lists.playlists = [playlistRef("1_10", 10)]
    lists.foundPlaylists = [playlistRef("1_10", 10)]
    lists.personPlaylists = [playlistRef("2_20", 20)]
    lists.follow("1_10", true, 9, 10)
    compare(lists.playlists[0].is_following, true)
    compare(lists.playlists[0].copy_owner_id, 9)
    compare(lists.playlists[0].copy_playlist_id, 10)
    compare(lists.foundPlaylists[0].is_following, true)
    // Untouched: a list of a different kind, or of another playlist.
    compare(lists.personPlaylists[0].is_following, false)
    compare(lists.queue[0].is_following, undefined)
    compare(lists.stations[0].is_following, undefined)
  }

  // One answer per fetch: a slow reply for a page the user has left must paint nothing, and
  // must not clear the flag the newer fetch is holding.
  function test_a_stale_answer_is_dropped() {
    var lists = loaded()
    var first = lists.begin("browse")
    var second = lists.begin("browse")
    compare(lists.accept(first), false)
    compare(lists.loading("browse"), true)
    compare(lists.accept(second), true)
    compare(lists.loading("browse"), false)
    // The same token twice does not count twice.
    compare(lists.accept(second), false)
  }

  // A fetch that fails is not loading any more either: the flag has one owner, and it lets
  // go on both roads.
  function test_a_failed_fetch_clears_its_flag() {
    var lists = loaded()
    var token = lists.begin("queue")
    compare(lists.loading("queue"), true)
    compare(lists.fail(token), true)
    compare(lists.loading("queue"), false)
    // A stale failure clears nothing.
    var stale = lists.begin("queue")
    lists.begin("queue")
    compare(lists.fail(stale), false)
    compare(lists.loading("queue"), true)
  }

  // A newer fetch on the same page with another flag supersedes the old one, and the old
  // fetch's flag must go with it: the stale answer is dropped, so it can never clear the
  // flag itself, and a section's `browse` left behind after opening an artist is a loading
  // line that runs for the rest of the session.
  function test_another_flag_on_the_same_guard_clears_the_old_flag() {
    var lists = loaded()
    var section = lists.begin("browse")
    var artist = lists.begin("browse", "artist")
    compare(lists.loading("browse"), false)
    compare(lists.loading("artist"), true)
    verify(lists.anyLoading())
    compare(lists.accept(section), false)
    compare(lists.accept(artist), true)
    verify(!lists.anyLoading())
  }

  // `cancel()` is the other way a fetch is abandoned (a search mode switch, leaving a
  // playlist): it has to clear the flag of the token it retires, not just its stamp.
  function test_cancel_clears_the_flag_of_the_token_it_retires() {
    var lists = loaded()
    var search = lists.begin("search")
    var queue = lists.begin("queue")
    lists.cancel("search")
    compare(lists.loading("search"), false)
    compare(lists.loading("queue"), true)
    verify(lists.anyLoading())
    compare(lists.accept(search), false)
    compare(lists.accept(queue), true)
    verify(!lists.anyLoading())
  }

  // A page is one guard with several flags: «Ещё» and an opened playlist both belong to the
  // browse page, so walking away from it cancels them without touching the queue's fetch.
  function test_a_guard_covers_the_flags_of_its_page() {
    var lists = loaded()
    var queueToken = lists.begin("queue")
    lists.begin("browse")
    var more = lists.begin("browse", "browseMore")
    verify(lists.anyLoading())
    lists.clearLoading()
    verify(!lists.anyLoading())
    // The queue's answer was cancelled with everything else on screen...
    compare(lists.accept(queueToken), false)
    compare(lists.accept(more), false)
  }

  // The heading of a page is a binding on `loading()`, so the flag has to notify it: a map
  // mutated in place and written back as the same object wakes nothing, and a heading that
  // is only that word (a person's name is read after it) stays on «Открываю…» after the
  // answer is in — a page that never loads looks exactly like a request that never finished.
  function test_the_loading_word_follows_the_flag() {
    var lists = loaded()
    var word = createTemporaryObject(wordComponent, null, { lists: lists })
    compare(word.text, "ready")
    var token = lists.begin("browse", "person")
    compare(word.text, "opening")
    verify(lists.accept(token))
    compare(word.text, "ready")
    // And a fetch that ends without an answer lets the word go as well.
    var failed = lists.begin("browse", "person")
    compare(word.text, "opening")
    verify(lists.fail(failed))
    compare(word.text, "ready")
  }

  Component {
    id: wordComponent
    QtObject {
      property var lists: null
      readonly property string text: lists && lists.loading("person") ? "opening" : "ready"
    }
  }

  function test_stepping_back_cancels_one_page_only() {
    var lists = loaded()
    var queueToken = lists.begin("queue")
    var browse = lists.begin("browse")
    lists.cancel("browse")
    compare(lists.accept(browse), false)
    compare(lists.accept(queueToken), true)
  }

  // -- the order a list is stored in -------------------------------------------------
  //
  // The order is the list's, not the plan's: a sorted array is what the rows draw, what
  // «Играть весь плейлист» builds a queue from and what «Ещё» offsets into. `put()` is the
  // one door an answer comes through, so a list cannot be loaded unsorted.

  function lengths(list) {
    var out = []
    for (var i = 0; i < list.length; i++) out.push(list[i].key)
    return out.join("")
  }

  function test_put_applies_the_chosen_order() {
    var lists = loaded()
    lists.trackSort = "duration-desc"
    lists.put("playlistTracks", [
      { key: "a", title: "A", duration: 30 },
      { key: "b", title: "B", duration: 200 },
      { key: "c", title: "C", duration: 60 }
    ])
    compare(lengths(lists.playlistTracks), "bca")
    lists.playlistSort = "count-asc"
    lists.put("playlists", [
      { key: "1_1", title: "One", count: 30 },
      { key: "1_2", title: "Two", count: 5 }
    ])
    compare(lengths(lists.playlists), "1_21_1")
  }

  // A different order is a rebuild of the loaded lists, not a refetch; and the choice is
  // reversible, because «VK order» is a rank table and not a copy the rebuild would replace.
  function test_a_different_order_rebuilds_and_vk_returns() {
    var lists = loaded()
    lists.put("playlistTracks", [
      { key: "a", title: "A", duration: 300 },
      { key: "b", title: "B", duration: 100 }
    ])
    compare(lengths(lists.playlistTracks), "ab")
    lists.setSort("tracks", "duration-asc")
    compare(lengths(lists.playlistTracks), "ba")
    lists.setSort("tracks", "vk")
    compare(lengths(lists.playlistTracks), "ab")
  }

  // A like rebuilds every list holding the track in place. The sort must see that rebuilt
  // list, not a snapshot taken when the answer arrived — otherwise a like, then a different
  // order, would show the track unliked again.
  function test_a_like_survives_a_different_order() {
    var lists = loaded()
    lists.put("playlistTracks", [
      { key: "a", title: "A", duration: 300, is_liked: false },
      { key: "b", title: "B", duration: 100, is_liked: false }
    ])
    lists.like("a", true)
    lists.setSort("tracks", "duration-asc")
    compare(lengths(lists.playlistTracks), "ba")
    compare(lists.playlistTracks[1].key, "a")
    compare(lists.playlistTracks[1].is_liked, true)
  }

  // The ranks belong to the lists, and the lists are emptied on an account switch: a rank
  // left over from the old session would place the next session's items at indexes they
  // never arrived at. The chosen order itself is the panel's preference and stays.
  function test_reset_drops_the_arrival_ranks() {
    var lists = loaded()
    lists.put("playlistTracks", [
      { key: "a", title: "A", duration: 300 },
      { key: "b", title: "B", duration: 100 }
    ])
    lists.reset()
    compare(lists.playlistTracks.length, 0)
    lists.put("playlistTracks", [
      { key: "b", title: "B", duration: 100 },
      { key: "a", title: "A", duration: 300 }
    ])
    compare(lengths(lists.playlistTracks), "ba")
  }

  // «Ещё» appends while the reader may be looking at another order: the page on screen keeps
  // the ranks VK sent, and the new page lands after them in VK order.
  function test_an_appended_page_keeps_the_vk_order() {
    var lists = loaded()
    lists.put("tracks", [
      { key: "a", title: "A", duration: 300 },
      { key: "b", title: "B", duration: 100 }
    ])
    lists.setSort("tracks", "duration-asc")
    compare(lengths(lists.tracks), "ba")
    lists.append("tracks", [{ key: "c", title: "C", duration: 200 }])
    compare(lengths(lists.tracks), "bca")
    lists.setSort("tracks", "vk")
    compare(lengths(lists.tracks), "abc")
  }

  // The queue keeps its own order: it is the order of playback, and `Sort` does not name it.
  function test_the_queue_is_never_sorted() {
    var lists = loaded()
    lists.trackSort = "duration-asc"
    lists.put("queue", [
      { key: "a", title: "A", duration: 300 },
      { key: "b", title: "B", duration: 100 }
    ])
    compare(lengths(lists.queue), "ab")
  }
}
