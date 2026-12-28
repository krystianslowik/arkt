# Engine briefs: history, clearing, passwords, permissions and page settings

Second file of the build-ready briefs, written on 2026-12-25 while no engine build was possible. Nothing here was
compiled or run. It uses the form, marks and rules of `docs/plans/2026-12-engine-briefs-pages.md` (sections 1 and 2):

- **read in source:** seen in Chromium's or our code at the pin, but not run by us;
- **built before:** already works in Arkt;
- **assumption:** inferred. Turn it into a smoke result before building on it.

Facade names, shell work, sizes and smoke cases are proposals and carry no mark. Links are at our pin, `156.0.8078.48`.

## 1. Summary

**By reading, three briefs plan a patch of one file each: docked Developer Tools (#996), the click on a web notification (#627), and,
on Chromium 160, the password prompt (#632).** Everything else uses seams Chromium already has.

| Order | Work | Issue | Section | Size | Patch | Waits for |
|---|---|---|---|---|---|---|
| 1 | Clear browsing data | #637 | 4 | M | none | nothing |
| 2 | History: list, search, delete | #631 | 3 | M | none | nothing |
| 3 | Light and dark for pages | #628 | 8 | S | none | nothing |
| 4 | Default permissions | #629 | 6.2 | S | none | nothing |
| 5 | Bookmarks in the command bar | #639 | 10 | M | none | nothing |
| 6 | Notifications: delivery check | #627 | 7.1 | S | none, unless macOS refuses | a Distribution build |
| 7 | Password page, save prompt, suggestions | #632 | 5 | M to L | none at our pin, 1 file on 160 | design of the prompt, decision 5 |
| 8 | Notifications: click | #627 | 7.2 | S | 1 file | row 6, decision 3 |
| 9 | Pointer lock hint | #626 | 9 | S | none | #613 |
| 10 | macOS permission states, leftovers | #133, #265 | 6.1, 6.3 | S | none | a person at a clean macOS user |
| 11 | Docked Developer Tools | #996 | 11 | L | 1 file | design |
| 12 | Shortcuts a page used or left | #441 | 14 | S | none expected | nothing |
| - | Remaining Chromium windows | #122 | 12 | - | - | tracker |
| - | Cookie banners | #636 | 13 | - | - | not in version 1 |

Sizes: S is up to a day of engine work, M is two to four days, L is a week or more, each with its smoke run.

#637 and #631 share one piece, the history task of section 3.2. #637 needs it only to say whether imported pages are among those
counted, so it can land first and answer "no" until #631 is in.

### Decisions needed from the maintainer

Each open one has a proposal that holds until answered.

1. **Default permissions (#629):** answered. Location, camera, microphone and notifications offer Ask and Block, pop-ups Allow and Block.
2. **Suggestion list under login fields (#632):** Chromium's own list, or a native one with a one-hunk patch? Proposal: Chromium's first.
3. **Notification click (#627):** if the page itself does nothing, should Arkt still select its tab? Chrome does not. Proposal: yes, with
   the one-file patch, as the issue asks.
4. **Docked Developer Tools (#996):** accept one upstream file for it. Proposal: yes.
5. **Password prompt on Chromium 160 (#632):** accept one hunk in one upstream file. Proposal: yes. The way without a patch uses a
   hook made for tests.

### Names on Chromium 160

Links and names are at our pin, 156.0.8078.48. The engine moves to 160.0.8195.45. All linked names still exist there, except in section
5.2: Chromium changed how a tab gets its dialogs, which costs the password prompt one patch. (read in source) That the other names behave
the same was checked only for deleting visits (3.2), notification delivery (7.1) and docking (11.2): those are unchanged.

## 2. What history and clearing have in common

- **Profile.** Both act on the normal profile the engine started with, never on a private one.
- **Retention.** Chromium deletes visits older than 90 days,
  [`kExpireDaysThreshold`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_backend.h#216). "All time" means at most that. (read in source)
- **No failure result.** The calls that delete history report only that they finished. (read in source)
- **Always answer.** At shutdown Chromium can drop a history request without calling back. The facade must then answer by
  itself, as `HistoryImport` does. (read in source; built before for the import)
- **Open tabs.** A history deletion, except Chromium's own expiry, also runs
  [`RemoveNavigationEntries`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/browsing_data/navigation_entry_remover.cc#218): matching back and forward entries
  leave every open tab, but never the page shown. It also trims Chromium's list of closed tabs and deletes its last
  session. (read in source) One exception: a delete through `RemoveVisits` (section 3, step 9) has no time range, so back
  entries go only when their address has no visits left. (read in source) Arkt's own session, Archive and sidebar are the shell's and stay. The shell must expect back
  and forward to change after a deletion.

<details><summary>Files</summary>

- `HistoryImport`: `engine/arkt/api/arkt_import_writer.cc`

</details>

## 3. History in the Library (#631)

**Result:** a paged list by day, search, a source filter, a count, deletion by visit and by day, and a change signal. No
patch. Size M.

### 3.1 Why not the service behind Chrome's history page

`BrowsingHistoryService` pages and merges well, but its entries do not say where a visit came from, and it refuses a second
deletion while one runs. (read in source) The public
[`HistoryService::QueryHistory`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service.h#340) has two gaps for our list as well.
(read in source)

- **No source.** Its results leave out the visit's source, so "This Mac" and "Imported" cannot be told apart.
- **Duplicates across pages.** [`REMOVE_DUPLICATES_PER_DAY`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_types.h#405) works inside
  one query. The next page starts with an empty memory, so a page visited in the morning and the evening can be listed twice.

### 3.2 Steps

1. Get the service with [`HistoryServiceFactory::GetForProfile`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/history/history_service_factory.h#22) and
   `ServiceAccessType::EXPLICIT_ACCESS`. No service means "not available". (built before, in the import)
2. Write one [`HistoryDBTask`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_db_task.h#19) and start it with
   [`ScheduleDBTask`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service.h#758). It runs on the history thread and answers on the
   main thread. (built before, in the import)
3. **Without text**, read with [`GetVisibleVisitsInRange`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/visit_database.h#179) and
   [`KEEP_ALL_DUPLICATES`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_types.h#408). Each row carries its source. A visit without a
   stored source is a normal one: "This Mac". Read in chunks, and return `false` from `RunOnDBThread` between them, so other history
   work gets its turn. (read in source) Visits can share a time, so let the next chunk include the last time again and drop the ids
   already seen.
4. **With text**, call [`HistoryBackend::QueryHistory`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_backend.h#325) inside the task,
   also with `KEEP_ALL_DUPLICATES`,
   then [`GetVisitsSource`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/visit_database.h#290) for the visit ids found. The default keeps one visit per address in the whole
   range, so older days and imported visits would be missing. (read in source)
5. Filter by source first, then keep the newest visit per address and local day. In this order a page visited here and also
   imported on the same day shows up under both filters.
6. **Paging.** The cursor is the last visit's time and address. Start each page at the end of the cursor's day, drop rows
   up to the cursor, then collect `limit` rows. This closes the duplicate gap and costs at most one day of rows per page.
7. **Search pages.** Chromium reads the whole address table for every text query and does not page it. (read in source) Keep
   the finished result for the current text in the facade, serve pages and the count from it, and drop it on any change.
8. **Count.** Without text or source filter use
   [`GetHistoryCount`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service.h#416), which counts each address once per local day.
   (read in source) For "all time" pass `base::Time::Max()` as the end: here a null end gives 0, unlike in the query. (read in
   source) Otherwise count what steps 3 to 5 find.
9. **Delete never removes what the filter hides.** (decided) With "Imported" on, only imported visits go; with "This
   Mac" on, imported ones stay.
   - **Filter "All":** [`ExpireHistory`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service.h#536) with one
     [`ExpireHistoryArgs`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_types.h#730) per day: the addresses of all rows of
     that day, and the day's start and end. It removes every visit to those addresses on that local day, from every source. (read in
     source) Not one per row: each one reads the whole day and sends its own change signal, which goes through every tab. (read in
     source)
   - **Another filter:** Chromium's delete calls take no source. In our own task, collect the visits to that address on that day,
     keep those with the right source, and pass them to
     [`HistoryBackend::RemoveVisits`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_backend.h#743) with `DeletionInfo::Reason::kOther`. The
     method is public and also sends the change signal. (read in source; never tried)
   - Delete in chunks of about 1,000 visits, one `RemoveVisits` call each, and let other history work run in between. One call for
     everything would hold up the command bar's history for as long as it takes. Read the visits of a chunk again right before its
     call: a visit that is gone already would be counted off its address a second time. (read in source) Each call sends its own
     change signal, so merge them into one event (step 12).
   - At the end commit at once: `RemoveVisits` leaves that for up to ten seconds, and `HistoryBackend::ExpireHistory` with an empty
     list does nothing else. (read in source) Then read back, in a later step of the task, whether the visits are gone. Chromium's
     delete calls report no failure, so only this makes the answer "deleted" true.
   - Ask `prefs::kAllowDeletingBrowserHistory` first and answer "not deleted" when a policy forbids it. (read in source)
   - `RemoveVisits` also removes the visits that redirected to the ones passed. (read in source) Our import writes visits
     without a referrer, so they have no such link. (read in source)
10. **Delete a day or everything:** without filter and text,
    [`ExpireHistoryBetween`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service.h#524) with no addresses. The start is included, the end is
    not. Null times mean everything. (read in source) With a filter or a search text, find the matching rows as in steps 3 to 5 and
    delete them as in step 9.
11. **Icons:** [`GetRawFaviconForPageURL`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/favicon/core/favicon_service.h#74), one call per address. Ask only for
    rows on screen.
12. **Changes:** observe [`OnURLVisited`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service_observer.h#41),
    [`OnURLsModified`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service_observer.h#67) (titles) and
    [`OnHistoryDeletions`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service_observer.h#72). Merge them into one posted event.

**Facade** (additive)

- `queryHistory:after:limit:completion:`, `countHistory:completion:`, `deleteHistoryVisits:source:completion:`,
  `deleteHistoryMatching:completion:` (text, source and range), `historyFaviconsForURLs:completion:`.
- One event, `HistoryChanged`, without details.
- Each completion can say "not available".

This matches the `EngineBrowsingHistory` protocol being built for #631, once its two delete calls carry the filter.

**Traps**

- **Search matches the start of words.** "lich" finds "lichen", "chen" does not. Words under three letters must match whole
  unless `matching_algorithm` is set to [`ALWAYS_PREFIX_SEARCH`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/query_parser/query_parser.h#34); set it, because the
  list filters while the user types. Case is ignored, accents are not. In titles they have to be, as in every search of
  the app (`SearchText.fold`, rule 28), so the engine folds titles and the typed text itself; addresses stay as they
  are. (read in source) Chromium compares titles as they are, so this can mean going through all of them, for the list and
  again for each count. Measure it on a long history (50,000 visits) before it ships.
- **A list grows old.** `delete(matching:listedAt:)` leaves visits from `listedAt` on. A delete by page and day has to
  cut the day there.
- **A dropped task never answers.** If the database could not be opened, the task is deleted without
  `DoneRunOnMainThread`. Answer "not available" from the task's destructor, posted to the main thread. (read in source)
- **Shutdown.** Observe `HistoryServiceBeingDeleted`, answer what is open and stop observing. (built before, in the import)
- **Error pages.** Queries and counts include 404 visits by default. Use the same `policy_for_404_visits` in both, or the
  count and the list differ. (read in source)
- **Days are local.** Chromium separates days at local midnight. After a time zone change the same visits can fall on other
  days, so the shell must take the day from the visit's time and not store it. (read in source)
- **One thread for all.** The command bar's history uses the same thread. Never count on each key press. (read in source; the
  delay is an assumption, so measure it)

**Smoke**

1. Visit three local pages, one of them twice. The list shows three rows, newest first, and the count is three.
2. Page with a limit of one. Every row comes once, also the page visited twice.
3. Import two visits, one to a page also visited here today. "This Mac" and "Imported" each list it once, "All" once.
4. Search for the start of a title word, for its middle (no result), and for a host.
5. Search for a page visited on two days: two rows. Search for one visited here and imported on the same day: one row under each
   filter.
6. Delete that page under "Imported". It stays under "This Mac" and "All". Do the same the other way round, and with a whole day.
7. Delete one row, then a day. The rows are gone, `HistoryChanged` came, and an open tab lost the matching back entry but kept
   its page.
8. Open a page in a private window. The list does not change.
9. Fill 100,000 visits over 90 days. Record the time of the first page, of a search and of a count, and whether the command
   bar still answers meanwhile.
10. Quit during a search. The app ends, and the completion was called.

**Shell needs:** the History section, its sheets and the command bar's History group (#993), which can use the same query with
a small limit. Ranking by frequency is not in this API; Chromium's own ranking is a separate question for #993.

**Depends on:** nothing. The import (#566) already writes the source used here,
[`SOURCE_OS_MIGRATION_IMPORTED`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_types.h#58). (built before)

<details><summary>Files</summary>

- `BrowsingHistoryService`: [components/history/core/browser/browsing_history_service.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/browsing_history_service.h#46)
- `ServiceAccessType::EXPLICIT_ACCESS`: [components/keyed_service/core/service_access_type.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/keyed_service/core/service_access_type.h#25)
- `RunOnDBThread`: [components/history/core/browser/history_db_task.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_db_task.h#28)
- `KEEP_ALL_DUPLICATES`: [components/history/core/browser/history_types.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_types.h#408)
- `DeletionInfo::Reason::kOther`: [components/history/core/browser/history_types.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_types.h#799)
- `HistoryBackend::ExpireHistory`: [components/history/core/browser/history_backend.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_backend.h#822)
- `prefs::kAllowDeletingBrowserHistory`: [components/history/core/common/pref_names.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/common/pref_names.h#15)
- `matching_algorithm`: [components/history/core/browser/history_types.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_types.h#418)
- `DoneRunOnMainThread`: [components/history/core/browser/history_db_task.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_db_task.h#33)
- `HistoryServiceBeingDeleted`: [components/history/core/browser/history_service_observer.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service_observer.h#79)
- `policy_for_404_visits`: [components/history/core/browser/history_types.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_types.h#394)

</details>

## 4. Clear browsing data (#637)

**Result:** counts for a time range, and one call that removes the chosen kinds and answers when done. No patch. Size M.

**Steps to clear**

1. Get the remover with `BrowserContext::GetBrowsingDataRemover()`, add our observer, then call
   [`RemoveAndReply`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#232) **once** with all chosen kinds. The answer is
   [`OnBrowsingDataRemoverDone`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#197). Then remove the observer. (read in source)
2. The range is `since` to `base::Time::Max()`. For all time, pass a null `base::Time` as the start. (read in source)
3. Pass `ORIGIN_TYPE_UNPROTECTED_WEB` as the only origin type. Adding `ORIGIN_TYPE_EXTENSION` would clear what extensions store.
   (read in source)

| Kind | Value to pass | What it covers |
|---|---|---|
| History | [`DATA_TYPE_HISTORY`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/browsing_data/chrome_browsing_data_remover_constants.h#24) | visits from every source, and what section 2 says about open tabs; also accepted certificate warnings and, for all time, the DNS cache and the extensions' activity log |
| Cookies and site data | [`DATA_TYPE_SITE_DATA`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/browsing_data/chrome_browsing_data_remover_constants.h#56) | cookies, local storage, databases, service workers |
| Cached files | [`DATA_TYPE_CACHE`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#89) | the page cache, and compiled scripts |
| Downloads list | [`DATA_TYPE_DOWNLOADS`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#90) | finished and stopped entries; files and active downloads stay |

(read in source)

**Steps to count**

- **Pages:** [`GetHistoryCount`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service.h#416). Do not use Chromium's `HistoryCounter`:
  at our pin it [counts sites, not pages](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/browsing_data/core/counters/history_counter.cc#56). (read in source)
- **Sites:** [`SiteDataCountingHelper`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/browsing_data/counters/site_data_counting_helper.h#34). It counts hosts
  with cookies created, or storage changed, in the range. It deletes itself when done. (read in source) See the trap about short ranges below.
- **Cache size:** [`ConditionalCacheCountingHelper::Count`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/browsing_data/content/conditional_cache_counting_helper.h#34).
  The Mac uses [the simple cache](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/net/disk_cache/backend_experiment.h#16), which can measure a range, so the size is not just an
  upper limit. A negative result is an error: answer "cannot tell". (read in source)
- **Downloads:** count the download manager's items ourselves and leave out active ones. Chromium's own
  [`DownloadsCounter`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/browsing_data/counters/downloads_counter.cc#57) includes them, but clearing
  [skips them](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/download/download_manager_impl.cc#1231). The range goes by start time, as in the clear. (read in
  source)

**Facade** (additive)

- `estimateClearableDataSince:completion:`, where each number can be "unknown".
- `clearData:since:completion:`, with a set of kinds, returning the kinds that failed.
- No event. The history list hears about it through `HistoryChanged`, the downloads list through its own events.

This matches the `EngineDataClearing` protocol being built for #637.

**Traps**

- **Failure is almost never reported.** Of all kinds only passwords have a failure result. For ours the mask stays zero, even
  if the network process ends during the work. Only a shutdown reports everything as failed. (read in source) To check a
  result, count again afterwards. Keep the shell's "could not be removed" state for these two cases.
- **No progress, no cancel, no time limit.** Requests queue, and a second one waits for the first. (read in source) Quitting
  must work while it runs; the remover then
  [answers from its destructor](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/browsing_data/browsing_data_remover_impl.cc#139), so the observer must still
  be alive or already removed. (read in source)
- **Cookies go by creation date.** A sign-in from last month survives "Today", even if it was used today. The sheet must
  not promise that a short range signs the user out. (read in source)
- **The number of sites can be too high for a short range.** The helper also counts every site that may keep storage permanently or was
  offered as an app, [whatever the date](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/browsing_data/counters/site_data_counting_helper.cc#109). (read in source)
  Proposal: accept it, and do not promise an exact number in the sheet.
- **Two things ignore the range.** Clearing site data also resets which sites may keep storage permanently, and how much
  each site was used, for all time. (read in source) Neither is visible in Arkt, so the sheet need not name them.
- **Open tabs are not closed or reloaded.** A page can look signed in until it reloads. Leave it that way, as Chrome does.
  (assumption: Chrome's clearing code has no reload)
- **Clearing the cache drops pages kept for a fast Back**, so the next Back loads again. (read in source)
- **Private windows** have their own storage and are not touched. (read in source: the remover belongs to one profile; the
  separation is #557)

**Smoke**

1. Set a cookie and local storage, fill the cache, visit pages, finish one download and keep one running. The estimate shows
   each of them, without the running download.
2. Clear history only. Pages are 0, the other numbers stay.
3. Clear cookies. The site is signed out after a reload, and an installed extension keeps its stored value.
4. Clear the cache. The size falls close to 0; record what is left.
5. Clear the downloads list. The running download goes on, and the finished file stays on disk.
6. Repeat with "last hour" and data on both sides of the limit. The older data stays.
7. Quit while clearing. The app ends, and Arkt starts normally afterwards.

**Shell needs:** the sheet, built first against the fakes. For "Today", pass local midnight. Work out `since` once and use it for
both calls, so what was counted is what goes.

**Depends on:** nothing.

### 4.1 One site's data (#651, #133)

**Result:** count and clear for one site, without an open page info panel. No patch. Size S. Settings and the page info sheet use the same
two calls. Spec: "Scope" in `design/site-control-center/README.md` (#1230).

1. **Scope:** the registrable domain with every address under it, from
   `net::registry_controlled_domains::GetDomainAndRegistry` with private registries included. Without one, as for localhost or an IP
   address, the host alone.
2. **Count:** build the model with [`BrowsingDataModel::BuildFromDisk`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/browsing_data/content/browsing_data_model.h#241) and add
   up every entry whose owner is in the scope. Today's `CountSiteData` uses `Matches`, which wants the page's exact origin or host.
   (read in source) Change it there, so the page info row and Settings agree. The build does not need a tab.
3. **Clear:** [`RemoveWithFilterAndReply`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#240) for all time with `DATA_TYPE_SITE_DATA`
   and a filter in delete mode, created with
   [`OriginMatchingMode::kOriginAndThirdParty`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_filter_builder.h#63), and
   [`AddRegisterableDomain`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_filter_builder.h#90). It takes a registrable domain, an internal host
   name or an IP address, the same three cases as the scope. (read in source) Take these out of the mask, because the sheet says that
   settings and permissions stay:
   - `DATA_TYPE_PERSISTENT_PERMISSION`: it resets the site's lasting storage permission.
   - `DATA_TYPE_EMBEDDER_DOM_STORAGE`, a part of `DATA_TYPE_DOM_STORAGE`: the remover adds the one above again for it.
   - `DATA_TYPE_SITE_USAGE_DATA`: it also forgets which permissions Chromium took back from the site.

   `DATA_TYPE_EXTERNAL_PROTOCOL_DATA` can stay: with a filter for one site it does nothing.
   `DATA_TYPE_COOKIES` also forgets what the user chose for signing in with another site's account there; that cannot be left out.
   (read in source)
4. Use the remover and model of the right profile: the tab's own from page info, the normal one from Settings.

**Facade** (additive): `siteDataForSite:completion:` and `clearSiteDataForSite:completion:` on the engine, for the normal profile, and
`clearSiteData` on the tab's page info, for its own.

**Traps**

- The count leaves out cookies this site set inside other sites (partitioned ones), but the clear removes them. (read in source)
- For storage it is the other way round: the size includes what the site keeps while embedded in other sites, and the filter's default
  mode leaves exactly that behind, so the size would not be 0 after a clear. The mode in step 3 removes both. (read in source)
- Reading the model takes time on a large profile. Count once when a row opens, not for the whole list. (assumption)
- Open tabs are not reloaded, as above.

**Smoke:** two hosts under one test domain and a second domain, each with a cookie and local storage. The count for the first covers both
hosts. Clear it: both are empty, the second domain keeps its data. The same for localhost, and from a private window: only the private
data goes. Then embed the first domain in a page of the second, with local storage in both, and clear the first: its size is 0, and the
second domain's own data is still there.

<details><summary>Files</summary>

- `BrowserContext::GetBrowsingDataRemover()`: [content/public/browser/browser_context.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browser_context.h#149)
- `ORIGIN_TYPE_UNPROTECTED_WEB`: [content/public/browser/browsing_data_remover.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#179)
- `ORIGIN_TYPE_EXTENSION`: [chrome/browser/browsing_data/chrome_browsing_data_remover_constants.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/browsing_data/chrome_browsing_data_remover_constants.h#122)
- `HistoryCounter`: [components/browsing_data/core/counters/history_counter.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/browsing_data/core/counters/history_counter.h#24)
- `net::registry_controlled_domains::GetDomainAndRegistry`: [net/base/registry_controlled_domains/registry_controlled_domain.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/net/base/registry_controlled_domains/registry_controlled_domain.h#182)
- `CountSiteData`: `engine/arkt/api/arkt_page_info.cc`
- `Matches`: [components/browsing_data/content/browsing_data_model.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/browsing_data/content/browsing_data_model.h#114)
- `DATA_TYPE_SITE_DATA`: [chrome/browser/browsing_data/chrome_browsing_data_remover_constants.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/browsing_data/chrome_browsing_data_remover_constants.h#56)
- `DATA_TYPE_COOKIES`: [content/public/browser/browsing_data_remover.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#88)

</details>

## 5. Passwords and autofill (#632)

**Decided:** Chromium's password page first, opened from Settings and behind macOS authentication. An own manager comes later.

**Result:** the password page from Settings, a native save and update prompt, and Chromium's own suggestion list under the
field. No patch at our pin, one hunk on Chromium 160. Size M to L: 5.1 S, 5.2 M, 5.3 S if the list already shows.

### 5.1 The password page

1. Open [`kChromeUIPasswordManagerURL`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/common/webui_url_constants.h#270) as a normal tab through the facade's existing
   open call. (assumption: the page was never opened in Arkt)
2. Revealing, copying and exporting ask for authentication in
   [`PasswordsPrivateDelegateImpl::AuthenticateUser`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/extensions/api/passwords_private/passwords_private_delegate_impl.cc#1273),
   which ends in [`DeviceAuthenticatorMac::AuthenticateWithMessage`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/device_reauth/mac/device_authenticator_mac.mm#72):
   Touch ID, or the macOS password dialog. (read in source)
3. The list itself shows sites and user names without authentication. If Settings must ask before opening, the shell asks.

### 5.2 Save and update prompt

Today nothing shows. [`PasswordBubbleViewBase::ShowBubble`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/views/passwords/password_bubble_view_base.cc#54)
returns silently, because an Arkt window has no Chromium toolbar to anchor to. (read in source)

1. **Seam:** [`TabDialogs`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/tab_dialogs.h#25) is an abstract per-tab object. Our `ArktTabDialogs` takes its place and
   passes every other call on to a [`TabDialogsViews`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/views/tab_dialogs_views.h#12). How it gets there depends on the
   version. (read in source)
   - **On 160, the version to build on:** the tab's `TabFeatures` creates and owns the object (`chrome/browser/ui/tabs/tab_features.cc`),
     and registering a second one for the tab stops the browser. So change `TabDialogs::Create` in
     `chrome/browser/ui/views/tab_dialogs_views.cc` with one hunk to return ours for every tab. `TabDialogsViews` registers itself too, so
     derive from it there instead of owning one, and call the base class when the tab is not in an Arkt window.
   - **At our pin:** Chromium attaches its own in [`tab_helpers.cc`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/tab_helpers.cc#579). On tab insert, replace it
     through `SetUserData` and [`UserDataKey`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/tab_dialogs.h#73). No patch.
   - **On 160 without a patch:** `TabFeatures::GetUserDataFactoryForTesting` can swap in a subclass of `ManagePasswordsUIController` with
     its own `ShowBubble`. It is a hook for tests and does not cover the "page not responding" dialog. Not proposed.
2. In [`ShowManagePasswordsBubble`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/tab_dialogs.h#69) read the state from
   [`PasswordsModelDelegateFromWebContents`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/passwords/passwords_model_delegate.h#236).
3. For `PENDING_PASSWORD_STATE` and `PENDING_PASSWORD_UPDATE_STATE`, create a
   [`SaveUpdateBubbleController`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/passwords/bubble_controllers/save_update_bubble_controller.h#16). It has no
   Views code and carries Chromium's rules for save, update, "never" and "not now". (read in source)
4. For every other state, report the prompt as shown and hidden, so Chromium's queue moves on. Post this pair, with a weak pointer: inside
   the call the queue [does not move](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/autofill/bubble_manager_impl.cc#295). (read in source) These are confirmations
   and upsells, a known gap.
5. Take the site from the controller's `GetOrigin`, not from the tab's address. A login in a frame can belong to another site. (read in
   source)
6. To save, call `OnCredentialEdited` with the chosen user name and the unchanged password, then `OnSaveClicked`. Another user name can
   turn "save" into "update" (`IsCurrentStateUpdate`), so the title can change while the prompt is open. (read in source)
7. Close the prompt from `HideManagePasswordsBubble`, on tab close, and when the shell answers. In `HideManagePasswordsBubble` close the
   controller at once, not posted: a new prompt can follow in the same call.

**Facade** (additive)

- Event `PasswordPromptRequested` with a prompt object: tab, save or update, site, user name and the user names to choose from.
  Nothing about the password, not even its length. The shell draws a fixed number of dots.
- `savePasswordPrompt:username:`, `neverSavePasswordPrompt:`, `dismissPasswordPrompt:`. For an update, "never" is refused and the prompt
  does not offer it, and "dismiss" only closes the controller.
- Event `PasswordPromptClosed`, for closing from the engine side.

**Traps**

- **Privacy.** The password never crosses the facade. Password, user name and site never go into a log line, the prompt object's
  description, an error text or a crash key.
- **Two answers crash in the update state.** `OnNeverForThisSiteClicked` and `OnNotNowClicked` check for the save state and stop the browser
  otherwise. (read in source) Hence the rule above.
- **Always close the controller.** Its constructor reports "shown" and
  [`OnBubbleClosing`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/passwords/bubble_controllers/password_bubble_controller_base.cc#31) reports "hidden". If "hidden"
  never comes, no later prompt shows in that tab. This controller's destructor calls it as well, but close it explicitly, so the moment
  does not depend on who holds it. (read in source)
- **Changing tabs closes the prompt.** Chromium hides it when its tab goes to the background, may show it again on return, and keeps
  prompts of inactive tabs waiting. (read in source) The shell must expect `PasswordPromptClosed`, then a new request.
- **Wrong tab.** The request goes through a window command,
  [`ManagePasswordsForPage`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/browser_commands.cc#2334), which acts on the active tab. In Split View, a sign-in
  in the other pane can ask for the active pane. (read in source; the effect is an assumption) Test it, and drop a prompt whose tab
  has no pending state.
- **Discarded tab, on 160.** When a tab's contents are discarded, `TabFeatures` destroys `ManagePasswordsUIController` first, then our
  object, and creates both again. (read in source) Our destructor must close the prompt and cope with a delegate that is gone.
- **Two windows, on 160.** `ShowBubble` drops an automatic prompt while another window holds Chromium's own password bubble. Ours is not
  that bubble, so two Arkt windows can each show a prompt. (read in source) That is intended: each belongs to its own page.
- **Nested loop.** The macOS password dialog runs its own loop. Facade calls during it need `RunOrDefer`. (read in source)
- **Popup windows** take the same path. If the shell has no place for the prompt there, answer "dismissed" at once.

### 5.3 Suggestions under a field

- Chromium creates the list in
  [`AutofillPopupView::Create`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/views/autofill/popup/popup_view_views.cc#1970), a plain function without a hook. It
  looks for a Chromium window but copes without one. (read in source) So the list probably shows in Arkt windows already
  (assumption). Smoke this first.
- A native list needs a patch of one hunk in that function. Proposal: keep Chromium's list first.
- The list shows only while the page has focus. (read in source) The shell must not take focus while the user types in a page.
- Without a Chromium window, VoiceOver announcements from the list are lost. (read in source) Record it as a known gap.

### 5.4 Cards, addresses, account chooser

- **Cards and addresses:** our bubble handler closes these prompts without a crash. (built before) Keep it as the recorded gap
  that #632 allows.
- **Account chooser and automatic sign-in:** cancelled today by our patch 0015. (built before) They are created in
  [`CreateAccountChooser`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/passwords/manage_passwords_ui_controller.h#277) and belong to the sheets of batch E3b,
  not here.
- **Leak check:** needs Google keys our build does not have. Do not offer it in Settings.

**Smoke**

1. Sign in on a local page. The prompt names the site and the user. Save, reload, and the fields fill.
2. Sign in with a new password. The prompt says update. Dismiss it, sign in again, and update.
3. "Never" and sign in again: no prompt. "Not now" and sign in again: the prompt returns.
4. With the prompt open: switch tabs and back, navigate away, discard the tab, close it. No crash, and the next sign-in asks again.
5. Sign in within the inactive pane of a split, and in a popup window.
6. Click into a filled-in login field. The list shows at the field, also after moving the window. Record what VoiceOver reads.
7. Open the password page and reveal a password. macOS asks. Cancel, and it stays hidden.
8. In a private window no prompt comes: Chromium never offers to save there. (read in source)
9. After saving a synthetic login, search Arkt's log for its user name and its password. Neither appears.

**Shell needs:** the prompt's design, anchored to the pane, and the Settings row. **Depends on:** nothing in the engine. The
imported passwords (#512) are already in the same store. (built before)

<details><summary>Files</summary>

- `SetUserData`: [base/supports_user_data.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/base/supports_user_data.h#54)
- `ManagePasswordsUIController`: [chrome/browser/ui/passwords/manage_passwords_ui_controller.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/passwords/manage_passwords_ui_controller.h#68)
- `ShowBubble`: [chrome/browser/ui/passwords/manage_passwords_ui_controller.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/passwords/manage_passwords_ui_controller.h#241)
- `PENDING_PASSWORD_STATE`: [components/password_manager/core/common/password_manager_ui.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/password_manager/core/common/password_manager_ui.h#18)
- `PENDING_PASSWORD_UPDATE_STATE`: [components/password_manager/core/common/password_manager_ui.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/password_manager/core/common/password_manager_ui.h#40)
- `GetOrigin`: [chrome/browser/ui/passwords/bubble_controllers/common_saved_account_manager_bubble_controller.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/passwords/bubble_controllers/common_saved_account_manager_bubble_controller.h#57)
- `OnCredentialEdited`: [chrome/browser/ui/passwords/bubble_controllers/common_saved_account_manager_bubble_controller.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/passwords/bubble_controllers/common_saved_account_manager_bubble_controller.h#31)
- `OnSaveClicked`: [chrome/browser/ui/passwords/bubble_controllers/save_update_bubble_controller.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/passwords/bubble_controllers/save_update_bubble_controller.h#25)
- `IsCurrentStateUpdate`: [chrome/browser/ui/passwords/bubble_controllers/save_update_bubble_controller.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/passwords/bubble_controllers/save_update_bubble_controller.h#37)
- `HideManagePasswordsBubble`: [chrome/browser/ui/tab_dialogs.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/tab_dialogs.h#70)
- `OnNeverForThisSiteClicked`: [chrome/browser/ui/passwords/bubble_controllers/save_update_bubble_controller.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/passwords/bubble_controllers/save_update_bubble_controller.h#29)
- `OnNotNowClicked`: [chrome/browser/ui/passwords/bubble_controllers/save_update_bubble_controller.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/passwords/bubble_controllers/save_update_bubble_controller.h#32)
- `RunOrDefer`: `engine/arkt/api/arkt_engine_facade.mm`

</details>

## 6. Permissions

### 6.1 Camera, microphone and location with macOS (#133)

The native prompt is built. What is left is mostly testing on a clean macOS user. No patch. Size S.

- [`CanPrompt`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/permissions/system/system_permission_settings.h#42) and
  [`IsDenied`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/permissions/system/system_permission_settings.h#54) say what macOS allows Arkt itself.
  [`Request`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/permissions/system/system_permission_settings.h#75) asks macOS. Our prompt already uses it for location
  after Allow. (read in source)
- When macOS blocks Arkt, a page's Allow has no effect. Offer
  [`OpenSystemSettings`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/permissions/system/system_permission_settings.h#70) there. It opens the right pane for camera
  and microphone, but for notifications it only covers installed web apps. (read in source)

**Facade** (additive): `systemPermissionStateForKind:` (allowed, can ask, blocked) and `openSystemSettingsForKind:`.

**Smoke:** on a clean macOS user, Allow and Block each for camera, microphone and location. Then block Arkt in System Settings and
ask again: the shell shows the way to System Settings, and nothing hangs. This needs a person at the Mac.

### 6.2 Defaults in Settings (#629)

**Result:** each row reads and writes Chromium's default. No patch. Size S.

1. Read with [`GetDefaultContentSetting`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/browser/host_content_settings_map.h#114), write with
   [`SetDefaultContentSetting`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/browser/host_content_settings_map.h#208), on the profile's
   `HostContentSettingsMap`. (read in source) **Every profile (decided):** a default counts for all profiles, also for ones created
   later. Keep the choice once for the browser and give it to each profile, as for third-party cookies (pages brief, section 4.1).
   Private windows follow their profile by themselves. (read in source)
2. No event is needed: only Settings shows these values, and it reads them again when it comes forward. (decided)

| Row | Choices Chromium accepts |
|---|---|
| Camera, microphone | Ask, Block |
| Location, notifications | Ask, Allow, Block |
| Pop-ups | Allow, Block; the default is Block |

(read in source)

**Decided (#629):** the first four rows offer Ask and Block, pop-ups Allow and Block. For camera and microphone Chromium leaves no choice:
[`IsDefaultSettingValid`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/browser/content_settings_info.cc#48) refuses Allow, and only a debug check
guards the write. (read in source) The facade refuses Allow for all four. `docs/design/settings.md` still names Allow and has to follow.

**Traps**

- Location has a second, newer type, `GEOLOCATION_WITH_OPTIONS`. Whether a default must be written to both is open. (assumption: only
  if its feature is on; check at build time)
- A profile can already hold Allow for location or notifications, set on Chromium's own settings page. The facade reports it; the shell
  shows "Allow" as the current choice and offers only Ask and Block to change it. Showing Ask would be wrong: every site gets the
  permission without asking. (proposal)
- A default does not change sites that already have their own choice. The per-site list uses the API of #583. (built before)

**Facade** (additive): `defaultPermissionForKind:` with whether a policy or an extension sets it, `setDefaultPermission:forKind:`
(returns whether it was accepted), and `resetDefaultPermissionForKind:` for "Reset all settings", which writes
`CONTENT_SETTING_DEFAULT`: that deletes the user's choice, also one that lies under a policy. (read in source) No event.

**Smoke:** for each row, set each choice and load a page that asks. Set notifications to Block and check a private window. Restart and
check that the choice stayed. Try to set each of the four to Allow: it is refused, without a crash. A second profile and one created
afterwards have the same defaults.

### 6.3 Left over from the prompt work (#265)

No new patch is proposed. Size S.

- **Factory seam.** We install our prompt through
  [`set_view_factory_for_testing`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/permissions/permission_request_manager.h#264). (built before) Keep it. Replace it by a
  named hook only if batch E3a opens this file anyway.
- **Before a tab is in a window**, Chromium's default prompt is used
  ([the default factory](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/permissions/permission_request_manager.cc#1041)). (read in source) Smoke: a page opened in the
  background that asks at once.
- **Pointer lock no longer asks.** At our pin
  [`RequestToLockPointer`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/pointer_lock_controller.cc#47) locks without a prompt. (read in source)
  The keyboard lock prompt is off by default. ([`kKeyboardLockPrompt`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/permissions/features.cc#26), read in source) Neither
  needs a native prompt now.
- **Permission element** (`<permission>`, `<geolocation>`): still Chromium's own view. Smoke: click one, answer it, close the tab
  while it is open. No crash is the bar for now.
- **Device choosers** (USB, Bluetooth, serial, HID) do not show today. (read in source) They are batch E3a, not this issue.

### 6.4 One site's permissions without a tab (#133, #629)

Settings lists sites through `sitesWithPermissions`, which needs no tab. (built before) Setting and resetting do need one today. Add the
same two calls on the engine, for the profile it started with: `setPermission:toSetting:forOrigin:` and `resetPermissionsForOrigin:`.
No patch. Size S.

Contract rule 43 says what the shell expects; the traps are where today's code for a tab does something else.

- Share the writing code with the tab's calls, but not its checks as they are: `SetPermission` drops a setting the permission already
  reads. During an embargo it reads Block, so choosing Block does nothing. (built before) Block must then be stored and the embargo
  removed, with and without a tab.
- **Paused** (additive value for the list and for page info): the setting is Ask and `PermissionDecisionAutoBlocker` has an embargo.
  Say so beside the setting, which reads Block. An Allow or a Block of the user's wins over an embargo. The end of the week sends
  no event.
- The list reads stored exceptions only, and leaves out what is at its default, so a site that is only paused is missing. (built before)
  Add the origins of `GetEmbargoedOrigins`.
- **Auto Picture in Picture:** a site that differs from the default is on the list for it alone. Add
  `setAutoPictureInPicture:forOrigin:`; the reset clears it too.
- Leave out a permission given for one visit: it is gone with the page.
- The list and the reset cover every permission our own prompts can store, and the devices a user gave the site (USB, serial, HID,
  Bluetooth). What has no row in the shell sets `hasOtherPermissions`. Files and folders are a known gap.
- An address that names another port, or another scheme, is another site. An address that is not valid changes nothing.
- `changesSitesWithoutTab` answers true only when all three calls, the complete list and the complete reset are there. Until then Settings
  shows no list.
- The "reload this page" bar belongs to a tab's open panel. A change from Settings does not show it.
- Send `PageInfoChanged` to open tabs of that site, as today.

**Smoke:** without any tab of the site, set camera to Block and reset it. With a tab open, its page info follows. Leave a site's
camera question unanswered until Chromium stops asking: the site is on the list as paused, Block makes it last, and a reset removes it.
Turn Auto Picture in Picture off for a site with nothing else: it is on the list, and a reset removes it.

<details><summary>Files</summary>

- `HostContentSettingsMap`: [components/content_settings/core/browser/host_content_settings_map.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/browser/host_content_settings_map.h#76)
- `GEOLOCATION_WITH_OPTIONS`: [components/content_settings/core/common/content_settings_types.mojom](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/content_settings/core/common/content_settings_types.mojom#43)
- `sitesWithPermissions`: `engine/arkt/api/arkt_engine.h`
- What a tab's calls do today: `engine/arkt/api/arkt_page_info.cc`

</details>

## 7. Web notifications (#627)

**Result:** delivery under Arkt's name, and a click that lands on the right tab. Delivery needs no patch by reading. "Always select
the sending tab" needs one small patch. Size M.

### 7.1 Delivery: check this first

- Normal notifications are sent from Arkt's own process
  ([`LaunchProvider`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/notifications/mac/mac_notification_provider_factory.cc#76)). (read in source)
- Notifications that stay until answered go through the Alerts helper
  ([`IsAlertNotificationMac`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/notifications/mac/notification_utils.cc#197)). (read in source) It is a separate
  bundle with its own identifier, so macOS may list and ask for it separately. (assumption)
- **Risk:** for Arkt itself, Chromium uses `NSUserNotificationCenter`
  ([`BindNotificationService`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/services/mac_notifications/mac_notification_provider_impl.mm#29)), which Apple has deprecated.
  The newer system is used only for installed web apps. (read in source) Whether macOS 27 still delivers these for a Distribution
  build of Arkt is unknown. If not, the fix is a patch in this function, and its size must be judged again.

### 7.2 What a click does

| Notification | Chromium's behavior |
|---|---|
| From an open page, the page handles the click | The page's code runs. [Nothing else happens](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/third_party/blink/renderer/modules/notifications/notification.cc#252): the tab comes forward only if the page calls `window.focus()` |
| From a page that is gone | [`DidDispatchClickEvent`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/notifications/non_persistent_notification_handler.cc#92) opens the site in a new tab |
| From a service worker | The worker decides: [focus a tab](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/service_worker/service_worker_client_utils.cc#470), [open a page](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/service_worker/service_worker_client_utils.cc#517), or nothing |

(read in source)

1. **Bringing a tab forward** ends in
   [`ActivateContents`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate.cc#744): it selects the tab in
   its window and activates the window. (read in source) The shell gets its usual active tab event and must then switch to the tab's
   Space.
2. **A new tab** arrives through the normal path for tabs opened by the engine. The shell files it as a Today tab. Without a window,
   the engine should ask for one through the window request the shell already answers. (assumption for both; smoke cases 3 and 4)
3. **Always select the sending tab** (#627 asks for this): add one hunk to
   [`DispatchNonPersistentClickEvent`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/notifications/notification_event_dispatcher_impl.cc#561). The listener there knows
   the exact document, so it can activate its tab. Do it before the click is sent to the page: a page that opens a new tab on click would
   otherwise lose it behind the sender. The document can be gone, so handle null. One file outside Chromium's UI code. Normal service worker
   notifications do not name a tab and keep the worker's choice.

Do not replace Chromium's click handler through
[`AddNotificationHandler`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/notifications/notification_display_service_impl.h#73). It accepts one handler per type, and a
second one fails a debug check. (read in source)

**Changed (2026-12-26): the shell half is built and asks for a small facade.** The tab events alone are not enough: when the sender is
already its window's active tab, Chromium reports nothing, but the shell may show another Space, an empty Space or a minimized window.
And only the shell knows the row of a closed page. So the engine tells the shell about a page's notifications
(`EngineWebNotifications.swift`, contract rule 38):

- **Shown and closed**, each with an id, the tab, the host of the origin that asked, the address to open, the profile, the private mark
  and whether a page or a service worker shows it. Never the page's title or text. The same tag on one site in one profile keeps the id.
- **The private mark** is `isPrivate` of the window's host (`EngineWindowHosting`), read when the tab is made and stored with the
  notification, also in the notification's data on disk. Off the record is not enough: a blank window's page is not off the record today
  (#705). After a crash the mark is all that is left. Without one the engine says nil, and the shell takes the notification away and opens
  nothing. Report what still stands at every start.
- **A click goes to the shell first**, from the hunk in point 3, before the page gets it. It also comes when the document is gone. The shell
  answers whether it showed something. `DidDispatchClickEvent` must open the site only when the answer is no, so it needs a check too,
  and it must open it in the notification's own profile.
- **A click waits** until the shell is ready. The shell attaches after the launch window is open and the session restored.
- **`close(id)`** takes one away. The shell calls it for each notification of a private window that closes, blank windows included.
- **Service workers belong to it too**, with the same origin, profile and mark. If a page asked (`registration.showNotification`), its tab and
  mark count. A normal worker's click stays the worker's: the shell answers no. A private one's click never reaches the worker, which could
  open a normal tab. The shell only takes the notification away.
- **The mark of one a worker shows by itself** is true if the worker served a private page since it last started, or if only private pages
  ever registered or used it. The first use by a normal page clears that second, stored part. So a site first opened in a blank window
  does not stay private for good, and a worker that a private page asked shortly before it closed does not count as normal. How to find the
  pages of a worker, and where to store that part, was not read. (assumption)
- **When they leave:** a private page's own go with its window. The shell knows no window for one a worker shows by itself, so those go when
  the last private window closes, and at once when none is open.
- **The real fix is separate worker storage for private windows** (#705). Until then a blank window shares its workers with normal windows,
  and a normal push of a site can count as private while that site is, or shortly before was, open in a blank window.

The site's name must be the notification's own line, drawn from the origin. How Chromium draws it was not read. Check in smoke case 1 that a
page with the title "Arkt" still shows its site, and that a look-alike international name (`аpple.example` with a Cyrillic first letter) shows
as `xn--`, as in the address field.

**Traps**

- A click can arrive when Arkt was just started by it. The profile loads first, then the handler runs. (read in source) The shell must
  have restored its session before a new tab is filed. (assumption)
- The older system has no call to ask macOS for permission. When macOS asks, and what the page is told meanwhile, is part of the delivery
  check. (assumption)
- On quit, Chromium closes all notifications it still shows. (read in source)

**Smoke** (Distribution build, throwaway profile)

1. Allow a local page and send one. It shows in Notification Center with Arkt's name and icon. Repeat with `requireInteraction`.
2. Click with the tab in another Space, in the background, in another window, and minimized.
3. Close the tab, then click. The site opens as one Today tab.
4. Close all windows, then click.
5. Service worker: one that focuses a tab, one that opens a page, one that does nothing.
6. Send from an Incognito, a blank and a private Little Arkt window, from the page and from its service worker. Close the window and look for
   leftovers in Notification Center. Repeat, but kill Arkt instead of closing the window, and start it again.

**Depends on:** #133 for the page's permission, which is built.

<details><summary>Files</summary>

- `NSUserNotificationCenter`: [chrome/services/mac_notifications/mac_notification_provider_impl.mm](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/services/mac_notifications/mac_notification_provider_impl.mm#43)

</details>

## 8. Light and dark for pages (#628)

**Result:** Automatic, Light and Dark for every profile and private windows, live. No patch. Size S.

1. Set [`NativeTheme::SetPreferredColorSchemeOverride`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/ui/native_theme/native_theme.h#391): light, dark, or nothing for Automatic. It is
   one value for the whole process and wins over macOS. (read in source)
2. Nothing else is needed for open pages. Every tab watches this value and
   [updates its page](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/web_contents/web_contents_impl.cc#12919) when it changes, and our window works out its
   colors anew each time it is asked. (read in source) A change of macOS appearance takes the same path, so Automatic should already
   work live. (assumption: never tested in Arkt)
3. The shell stores the choice and sets it again at each start, before the first window and before `embedderReady`. Keep a value that
   comes too early and apply it as soon as the native theme exists.

**Why not Chrome's own setting:**
[`SetBrowserColorScheme`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/themes/theme_service.h#198) belongs to one profile, our window does not read it, and private pages
[ignore it](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/chrome_content_browser_client.cc#4058): they follow the process value. (read in source)

**Facade** (additive): `setPageColorScheme:` on the engine. No event.

**Traps**

- Automatic reads the app's appearance, not the system's
  ([`PreferredColorScheme`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/ui/native_theme/os_settings_provider_mac.mm#128)). (read in source) If the shell ever forces its own appearance on
  the whole app, pages follow it.
- Chromium's remaining own surfaces follow the choice too, for example Developer Tools and dialogs. (read in source for the shared value)
- In private windows Chromium's own pages (`chrome://`) and the page's scroll bar stay dark, because our window's colors are always dark
  there. (read in source)

**Smoke:** a local page that prints `matchMedia('(prefers-color-scheme: dark)')`. All three choices, live, in an active tab, a background
tab, a split pane, a private window and a popup. With Automatic, switch the test app's appearance and then macOS. Restart with Dark: no
white flash on the first page.

**Depends on:** nothing. The preferences bridge of #616 is not needed.

## 9. Pointer lock hint (#626)

**Result:** the hint over the pane that locked the pointer. No patch. Size S, after the full screen hint (#613).

- Pointer lock reports through the same call as full screen,
  `ArktExclusiveAccessContext::UpdateExclusiveAccessBubble`. (read in source) Use the `ExclusiveAccessChanged` event of the full screen
  brief with its "pointer lock" kind. The call names only the site, so take the tab from the pointer lock controller's
  [`exclusive_access_tab`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/exclusive_access_controller_base.h#36) and add it to the event. (read in source) #626 no longer waits for #265, because pointer lock no longer asks.
- **When to show:** follow
  [`GetExclusiveAccessExitBubbleType`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/exclusive_access_manager.cc#98). It answers "none" for a
  [silent lock](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/pointer_lock_controller.h#38), when a page locks again after releasing by itself.
  (read in source)
- **Full screen and pointer lock together** is one state in Chromium, with its own kind. (read in source) Add that kind to the
  event too, so the shell shows one hint, not two.
- **Esc** goes to [`HandleUserPressedEscape`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/exclusive_access/pointer_lock_controller.cc#102) and frees the pointer.
  (read in source) The shell must not take Esc first. This is the same rule as in the full screen brief.

**Smoke:** lock from a click: hint. Esc: pointer and hint gone. Lock, release by script, lock again: no hint. Lock in one split pane: the
hint is over that pane. Lock in full screen: one hint. Close the tab while locked: the pointer is back.

<details><summary>Files</summary>

- `ArktExclusiveAccessContext::UpdateExclusiveAccessBubble`: `engine/arkt/browser/arkt_browser_window_parts.mm`

</details>

## 10. Bookmarks in the command bar (#639)

**Decided:** imported bookmarks are only command bar results. No folder, no section.

**Result:** one call that returns matches. No patch. Size M: the engine half has a search of its own.

1. Get the model with [`BookmarkModelFactory::GetForBrowserContext`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/bookmarks/bookmark_model_factory.h#23). (built
   before, in the import)
2. Go through the model's bookmarks and compare them by contract rule 35: every word starts a word of the title, a folder's
   name or the address. Fold each title and folder name once, as `SearchText.fold` does, keep the result, and update it when the
   model changes. Chromium's own `GetBookmarksMatching` cannot do this: it compares titles, folders and the typed text only
   without case, so "zolw" never brings back a title with the Polish crossed l, and a folder's name alone finds nothing.
   Filtering its answer cannot add what it left out. (read in source, `titled_url_index.cc`, 156.0.8078.48)
   Collect all matches, sort them, then apply the limit: in the model's own order good ones could be cut off. Proposed: matches in
   the title first, then in the address, then in a folder's name.
3. Return title, address and folder path. Merge equal addresses in the shell, also with history rows.

**Facade** (additive): `bookmarksMatching:limit:completion:`. The completion is posted, as everywhere.

**Traps**

- A folder's name alone finds what is in it: "work" finds the bookmarks of a folder "Work" (rule 35). The row shows the folder
  path so the match makes sense.
- Every import is in the folder "Imported", so looking through that one too would answer "imp" with all of them. **Proposed on #639:** it
  is not searched (rule 35), and the shell leaves out what matches only by it. Do so before the limit is applied, or 50 such matches
  fill the answer and push out the better ones. A folder of the user's own inside it that is also called "Imported" does count.
- Accents do not count in titles and folder names, and the letters of `SearchFold` (#1262) are plain ones too. In an address
  only case is ignored: "paypal" must not find a look-alike host.
- The search walks every bookmark on each key press. Measure it with 10,000 (smoke below) before the limit or the kept texts are
  changed for speed.
- Until the model has loaded, answer with an empty list, never wait. In private windows use the same call; reading leaves
no trace. (assumption)

**Smoke:** import three bookmarks. Find one by the start of a title word and one by host. The middle of a word finds nothing. Fill 10,000
and record the time per key press.

**Depends on:** nothing. #993 consumes it.

## 11. Docked Developer Tools (#996)

**Result:** right, left and bottom, undock, one state per tab. **One small patch.** Size L, mostly shell work and smoke. Batch E4.

### 11.1 How Chromium docks

- The Developer Tools page covers the whole content area and leaves a hole for the inspected page. It draws the divider, handles
  dragging and remembers the size. The host only places two views. (read in source)
- [`GetInTabWebContents`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/devtools/devtools_window.cc#606) returns the docked tools of a tab and where the hole is.
  [`ApplyDevToolsContentsResizingStrategy`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/devtools/devtools_contents_resizing_strategy.cc#37) turns this into two
  rectangles. It does not compute the page's one: the tools' page measures it in points at its present size and sends it, and this
  function only cuts the last one to the size asked for. (read in source)
- Docking is refused if the window has no [`DevtoolsUIController`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/devtools/devtools_ui_controller.h#27). (read in source)
  That is why every try stays undocked today. (built before: no crash)

### 11.2 Why a patch

Every change goes through [`DevToolsWindow::UpdateBrowserWindow`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/devtools/devtools_window_views.cc#127), which calls
`DevtoolsUIController::UpdateDevtools` and nothing else. That class works on Chromium's Views containers, and the method is not virtual. We
could register it with no containers, and docking would be allowed, but Arkt would never hear about a change. (read in source)

**Patch:** in `devtools_ui_controller.h`, make the destructor, `UpdateDevtools` and `CanDockDevtools` virtual. One upstream
file, three words. The last one lets the shell refuse docking. Our subclass is registered from the `ArktBrowserWindow` constructor with an
empty container list, like our other
per-window objects. Chromium creates its own [only for a BrowserView](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/ui/browser_window/internal/browser_window_features.cc#792), so
the two never meet. (read in source)

### 11.3 Steps

1. In our `UpdateDevtools`, read `GetInTabWebContents` for the tab. If the docked view changed or went, take the old view out of its
   superview **at once**, inside the call, and only then post `DockedDevToolsChanged`. Chromium deletes the tools or moves them to
   a new window right after this call, so a posted event alone comes too late. (read in source)
2. The facade gives the shell the tools' view. The shell puts it into the pane at full size, behind the page's view, and places the page
   at the reported rectangle. Then it gives the tools the focus: Chromium's own attempt comes before the view is in place. (read in source)
3. When the pane's size changes, ask again: the answer is the old rectangle, cut. The tools measure anew once their view has the new
   size, which arrives as another `UpdateDevtools`. Before the first one the page has the whole pane.
4. When there are no docked tools any more, remove the view and give the page the whole pane.
5. Take our controller down with the window, before its tabs go.
6. Refuse docking where the shell says so (`setDockingAllowed`): a Peek, and a tab in Little Arkt, also one that came there with
   docked tools. Those move to their own window at once.
7. **Keys the tools leave.** The shell sends every key to the tools while they have the keyboard, except Quit, Close Tab, Close Window,
   New Tab, New Window and New Incognito Window, and Control-Tab, which opens the tab switcher. Give each key they do not use to
   the main menu, also one without Command (F12,
   Control-1), and an unused F6 to `handleUnhandledKeyDown` with the inspected tab. For a page, `ArktBrowserWindow::HandleKeyboardEvent`
   gives only keys with Command to the menu. Unused keys of the tools arrive there too: `DevToolsWindow::HandleKeyboardEvent` hands
   them to the window of the inspected page, but does not say that they come from the tools. Backspace is the exception: it never
   comes back, with any modifier. (read in source)
8. Answer `hasOpenTools` from `DevToolsWindow::GetInstanceForInspectedWebContents`, which finds docked and undocked tools. The shell asks it
   before Clear Today and auto-archive: a tab with open tools stays. Chromium has the same rule for
   [putting tabs to sleep](https://chromium.googlesource.com/chromium/src/+/refs/tags/160.0.8195.45/chrome/browser/performance_manager/policies/discard_eligibility_policy.cc#418).
   (read in source)
9. **Infobars.** While a tab has a docked view, keep no height free for its infobars in the page's container (`LayoutInfobars` in
   `arkt_browser_window.mm`), as in HTML full screen. The shell puts page and tools below its strip. Lay out again when the view comes or goes.
10. **Tools that refuse to close.** The tools' page can ask to stay (unsaved changes to a file). `DevToolsWindow` answers the inspected page's
    delegate then, so our page observer hears nothing: end the pending close there too, for the tab, the window and moving the tools out.

**Facade** (additive): event `DockedDevToolsChanged` with the tab; `dockedDevToolsForTab:`, returning the view and a layout object;
`layoutForSize:` on it, returning two rectangles and whether to hide the page; whether a tab has open tools.

**Traps**

- **Switching tabs sends no event.** Chromium's own class notices this through its Views containers. (read in source) The shell must call
  `dockedDevToolsForTab:` each time it puts a tab into a pane, and give the page its focus back when the tools go.
- **Little Arkt and popups:** Chromium's class allows docking only in normal windows. (read in source) There the tools open in their own
  window, as today. A tab that moves there with docked tools is the shell's to refuse (step 6).
- **Hide the page:** the layout has a flag for this. Hide the view, but do not unload it. It needs an empty rectangle at 0, 0, and the tools'
  page always sends at least 1 by 1, so nothing on Chromium 160 seems to set it. (read in source)
- **Two ways to look at one tab.** With Split View, the event names the tab, not the window. Each pane keeps its own tools.
- **Coordinates:** Chromium's rectangles start at the top, AppKit's at the bottom.
- **Smallest size:** Chromium's layout keeps at least 250 points of width for tools on the right, and 72 of height for tools below. On the
  left and undocked it keeps none. (read in source) In a narrow
  split pane little or nothing is left for the page. The design must say what happens.
- **Undocked tools still take part in the layout.** In every undocked state, not only with device mode on, `GetInTabWebContents` returns a
  second contents for the device toolbar, although the tools are in their own window. Only tools made where docking was refused have none.
  (read in source) "Something came back" does not mean "docked": ask `IsDocked` too, also before moving refused tools out. The view must stay
  in the pane, because the page's rectangle is measured in it. With device mode off the page covers it completely, and it must not get the
  keyboard: report it as the device bar, never as docked tools.
- **Refusing docked tools costs their console.** Undocking through the tools' own page stores "undocked" as the choice for every tab, and
  `DevToolsWindow::SetIsDocked` alone leaves that page drawing a hole for the inspected one. (read in source) Closing the tools and opening them
  again avoids both and loses the console and the chosen element. This happens only to a tab that has docked tools when it moves to
  Little Arkt. **Decided:** undock through the tools' own page, which keeps the console, and put the user's choice of side back at once. If
  their page does not answer, close and open them again. The choice must also come back when Arkt stops in between.
- **A breakpoint is not a hang.** Chromium does not call a page unresponsive while a debugger is attached to it. (read in source)

**Smoke:** repeat the dock matrix of #586. Then: drag the divider; switch tabs with tools docked in one; undock and dock again; Cmd-Shift-D;
device mode, also undocked while it is on; Split View with tools in both panes; full screen; 640 by 420; close the tab, then the window, with tools docked; 20 rounds of
docking without a leak. Reload, go to another site, and kill the page's process with tools docked. Stop at a breakpoint, then switch tabs, Spaces
and windows, and close the tab. Prefer tools in their own window, open them, click into the page and type: the keys go to the page. Open tools
in a background tab, then Clear Today: the tab stays. Move a tab with docked tools to Little Arkt (Option-Command-click its row): the tools go to a window of their own
with the console as it was, and the next tab's tools still open docked at the same side. Do the same, stop Arkt by force at once, and start it again:
the side is still the old one. Raise an infobar with tools docked: page and tools start right below it, and nothing is left free when they close.
Change a file in the tools without saving, then close the tab and choose to stay: the tab can be closed again afterwards. In a narrow card the
page is hidden behind the tools; Chrome keeps it there, so check that a video in it goes on.
In Split View click into the tools of the other pane, then press Command-W: that pane's tab closes. In the tools, Command-Shift-C picks an
element, and F12 and Control-2 still do what the menu says.

**Shell needs:** the design comes first and has not been made. **Depends on:** the design, and the patch number.

<details><summary>Files</summary>

- `DevtoolsUIController::UpdateDevtools`: [chrome/browser/devtools/devtools_ui_controller.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/devtools/devtools_ui_controller.h#44)
- `devtools_ui_controller.h`: [chrome/browser/devtools/devtools_ui_controller.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/devtools/devtools_ui_controller.h#10)
- `UpdateDevtools`: [chrome/browser/devtools/devtools_ui_controller.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/devtools/devtools_ui_controller.h#44)
- `SetDevtoolsScrimVisibility`: [chrome/browser/devtools/devtools_ui_controller.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/devtools/devtools_ui_controller.h#51)
- `ArktBrowserWindow`: `engine/arkt/browser/arkt_browser_window.h`
- `GetInTabWebContents`: [chrome/browser/devtools/devtools_window.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/devtools/devtools_window.h#133)

</details>

## 12. What still uses Chromium's own windows (#122)

A tracker, not engine work of its own. Its engine issues are closed except #580, which waits for a check by a person. What is left:

| Surface | Today | Where it goes |
|---|---|---|
| Password prompt | not shown | section 5.2 |
| Suggestion list | Chromium's, probably shown | section 5.3 |
| Cards and addresses | closed at once | known gap, section 5.4 |
| Account chooser | cancelled (patch 0015) | batch E3b |
| Device choosers | not shown | batch E3a |
| Permission element | Chromium's | section 6.3, then batch E3a |
| "Page not responding", cookies in use | Chromium's | `ArktTabDialogs` of section 5.2 is the seam for the first |
| Docked Developer Tools | opens undocked | section 11 |
| Translate | declined | #908, #652 |
| Bookmark, profile, caret browsing, Chrome Labs | do nothing | known gaps, listed under #589 in the week 3 results |

Proposal: when section 5.2 is built, make the "page not responding" dialog native in the same class. It is the only one of these that a
user meets without asking for anything.

## 13. Cookie banners (#636)

**Decided:** not in version 1. Chromium has no blocker for them, so it would take a filter list or a bundled extension. There is no
engine work, and the row should not appear in Settings.

## 14. Shortcuts a page used or left (#441)

**Result:** Settings can give a page the first turn for a shortcut, and Arkt says so when a page takes one. The shell half is built;
it works today for keys with Command. The engine half is contract rule 40, `reportsPageKeys`. Size S, no patch expected.

1. **Left by the page:** `ArktBrowserWindow::HandleKeyboardEvent` already gives an unused key with Command to the main menu, and
   `ForwardUnhandledKeyDown` tells the shell an unused Esc or F6. Let it also tell keys with Control, and F1 to F20. **With the tab:** it
   sends `inTab:nil` today, and rule 40 fails without the tab. (read in source)
2. **Used by the page:** call `keyDownUsedByPage`, also with the tab, for the keys of `NSEvent.isPageShortcut` that the page handled.
   `RenderWidgetHost::InputEventObserver::OnInputEventAck` tells it, with the state `kConsumed`. A cross-site frame has a
   `RenderWidgetHost` of its own: observe those too, or keys used inside such a frame are missed. (read in source)
3. **One press, one report.** Count only `kRawKeyDown`. For a key with Command or Control Chromium's Mac view also sends a made-up
   `kChar`, and with an input method a fake key down with key code 0xE5. The page answers each of them. (read in source)
4. **Never tell typing.** Only keys with Command or Control, and F1 to F20, leave the engine.
5. **Not the docked Developer Tools (#1261).** A key they use is not used by the page: do not tell it, or Command-F in the tools shows
   the toast.
6. **Give back the same event.** The shell knows a late answer by the event's own time, so "Press twice" runs the command once. The
   observer gets a `WebInputEvent` without the `NSEvent`. `PreHandleKeyboardEvent` sees both before the page does: keep the `NSEvent`
   there, with the web event's time and key code, and take it out again when the answer with the same two comes. The browser hands the
   observer its own copy of the event, so both are unchanged, also for a cross-site frame. (read in source)
   - Keep it only for `kRawKeyDown`, and only when `PreHandleKeyboardEvent` returns "not handled": it is called for key ups too, and a
     key an extension's shortcut took gets no answer. The made-up events of point 3 do not come through it. (read in source)
   - Keep only the last few, and drop them when the page goes away: a page that hangs never answers and does not go away either.
   - Whether a key in a cross-site frame reaches our window's `PreHandleKeyboardEvent` was not read; the smoke below shows it.

**Never told.** A key an extension's shortcut took, a page that never answers, and an unused key whose page was hidden before it answered.
Rule 40 names them, and the shell waits for none of them. (read in source)

**Keys the engine keeps for itself.** Only six commands are fixed: Quit, Close Tab, Close Window, New Tab, New Window and New Incognito
Window. The user can give every other key to the page. Chrome's own list of reserved keys (`IsReservedCommandOrKey`) is not asked in our
engine, and `PreHandleKeyboardEvent` takes only extension shortcuts (read in source). So Command-L and Command-D should reach the page
once they are given away (assumption): try both. Keys that macOS keeps for itself (`EventIsReservedBySystem`) never reach a page.

Text editing keys (Command-C and the like) count as used by the page. The shell shows nothing for them, because they are not commands
that Settings can change.

**Smoke:** a page that cancels Command-S shows the toast once; a page that does not lets Save Page As open. With Press twice, the first
Command-S goes to the page and the second within a second opens Save Page As, once. On a page that leaves the key, two quick presses
open it once too. The same with a Control key, with the page in a cross-site frame, and with an input method on.
