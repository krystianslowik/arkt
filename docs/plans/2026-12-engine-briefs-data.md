# Engine briefs: history, clearing, passwords, permissions and page settings

> **Draft.** #631 and #637 are ready to read. #632, #133, #629, #265, #627, #628, #626, #639, #996, #122 and #636 follow in
> this pull request.

Second file of the build-ready briefs, written on 2026-12-25 while no engine build was possible. Nothing here was
compiled or run. It uses the form, marks and rules of `docs/plans/2026-12-engine-briefs-pages.md` (sections 1 and 2):

- **read in source:** seen in Chromium's or our code at the pin, but not run by us;
- **built before:** already works in Arkt;
- **assumption:** inferred. Turn it into a smoke result before building on it.

Facade names, shell work, sizes and smoke cases are proposals and carry no mark. Links are at our pin, `156.0.8078.48`.

## 1. Summary

**By reading, neither history nor clearing needs a Chromium patch.**

| Order | Work | Issue | Size | Patch | Waits for |
|---|---|---|---|---|---|
| 1 | Clear browsing data | #637 | M | none | nothing |
| 2 | History: list, search, delete | #631 | M | none | nothing |

Sizes: S is up to a day of engine work, M is two to four days, L is a week or more, each with its smoke run.

The two share one piece, the history task of section 3.2. #637 needs it only to say whether imported pages are among those
counted, so it can land first and answer "no" until #631 is in.

## 2. What both have in common

- **Profile.** Both act on the normal profile the engine started with, never on a private one.
- **Retention.** Chromium deletes visits older than 90 days,
  [`kExpireDaysThreshold`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_backend.h#216). "All time" means at most that. (read in source)
- **No failure result.** The calls that delete history report only that they finished. (read in source)
- **Always answer.** At shutdown Chromium can drop a history request without calling back. The facade must then answer by
  itself, as `HistoryImport` does. (read in source; built before for the import)
- **Open tabs.** Every history deletion, except Chromium's own expiry, also runs
  [`RemoveNavigationEntries`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/browsing_data/navigation_entry_remover.cc#218): matching back and forward entries
  leave every open tab, but never the page shown. It also trims Chromium's list of closed tabs and deletes its last
  session. (read in source) Arkt's own session, Archive and sidebar are the shell's and stay. The shell must expect back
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
   [`KEEP_ALL_DUPLICATES`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_types.h#408). Each row carries its source. Read in chunks,
   and return `false` from `RunOnDBThread` between them, so other history work gets its turn. (read in source)
4. **With text**, call [`HistoryBackend::QueryHistory`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_backend.h#325) inside the task,
   then [`GetVisitsSource`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/visit_database.h#290) for the visit ids found. (read in source)
5. Filter by source first, then keep the newest visit per address and local day. In this order a page visited here and also
   imported on the same day shows up under both filters.
6. **Paging.** The cursor is the last visit's time and address. Start each page at the end of the cursor's day, drop rows
   up to the cursor, then collect `limit` rows. This closes the duplicate gap and costs at most one day of rows per page.
7. **Search pages.** Chromium reads the whole address table for every text query and does not page it. (read in source) Keep
   the finished result for the current text in the facade, serve pages and the count from it, and drop it on any change.
8. **Count.** Without text or source filter use
   [`GetHistoryCount`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service.h#416), which counts each address once per local day.
   (read in source) Otherwise count what steps 3 to 5 find.
9. **Delete a visit:** [`ExpireHistory`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service.h#536) with one
   [`ExpireHistoryArgs`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_types.h#730) per row, its address, and `SetTimeRangeForOneDay`.
   It removes every visit to that address on that local day, from every source. (read in source)
10. **Delete a day or everything:** [`ExpireHistoryBetween`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service.h#524) with no
    addresses. The start is included, the end is not. Null times mean everything. (read in source)
11. **Icons:** [`GetRawFaviconForPageURL`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/favicon/core/favicon_service.h#74), one call per address. Ask only for
    rows on screen.
12. **Changes:** observe [`OnURLVisited`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service_observer.h#41),
    [`OnURLsModified`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service_observer.h#67) (titles) and
    [`OnHistoryDeletions`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service_observer.h#72). Merge them into one posted event.

**Facade** (additive)

- `queryHistory:after:limit:completion:`, `countHistory:completion:`, `deleteHistoryVisits:completion:`,
  `deleteHistoryFrom:to:completion:`, `historyFaviconsForURLs:completion:`.
- One event, `HistoryChanged`, without details.
- Each completion can say "not available".

This matches the `EngineBrowsingHistory` protocol being built for #631.

**Traps**

- **Search matches the start of words.** "lich" finds "lichen", "chen" does not. Words under three letters must match whole
  unless `matching_algorithm` is set to [`ALWAYS_PREFIX_SEARCH`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/query_parser/query_parser.h#34); set it, because the
  list filters while the user types. Case is ignored, accents are not. The fakes and the search tint must follow the same
  rule. (read in source)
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
5. Delete one row, then a day. The rows are gone, `HistoryChanged` came, and an open tab lost the matching back entry but kept
   its page.
6. Open a page in a private window. The list does not change.
7. Fill 100,000 visits over 90 days. Record the time of the first page, of a search and of a count, and whether the command
   bar still answers meanwhile.
8. Quit during a search. The app ends, and the completion was called.

**Shell needs:** the History section, its sheets and the command bar's History group (#993), which can use the same query with
a small limit. Ranking by frequency is not in this API; Chromium's own ranking is a separate question for #993.

**Depends on:** nothing. The import (#566) already writes the source used here,
[`SOURCE_OS_MIGRATION_IMPORTED`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_types.h#58). (built before)

<details><summary>Files</summary>

- `BrowsingHistoryService`: [components/history/core/browser/browsing_history_service.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/browsing_history_service.h#46)
- `ServiceAccessType::EXPLICIT_ACCESS`: [components/keyed_service/core/service_access_type.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/keyed_service/core/service_access_type.h#25)
- `RunOnDBThread`: [components/history/core/browser/history_db_task.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_db_task.h#28)
- `SetTimeRangeForOneDay`: [components/history/core/browser/history_types.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_types.h#737)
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
| History | [`DATA_TYPE_HISTORY`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/browsing_data/chrome_browsing_data_remover_constants.h#24) | visits from every source, and what section 2 says about open tabs |
| Cookies and site data | [`DATA_TYPE_SITE_DATA`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/browsing_data/chrome_browsing_data_remover_constants.h#56) | cookies, local storage, databases, service workers, and saved file access permissions |
| Cached files | [`DATA_TYPE_CACHE`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#89) | the page cache, and compiled scripts |
| Downloads list | [`DATA_TYPE_DOWNLOADS`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#90) | finished and stopped entries; files and active downloads stay |

(read in source)

**Steps to count**

- **Pages:** [`GetHistoryCount`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/history/core/browser/history_service.h#416). Do not use Chromium's `HistoryCounter`:
  at our pin it [counts sites, not pages](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/browsing_data/core/counters/history_counter.cc#56). (read in source)
- **Sites:** [`SiteDataCountingHelper`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/browsing_data/counters/site_data_counting_helper.h#34). It counts hosts
  with cookies created, or storage changed, in the range. It deletes itself when done. (read in source)
- **Cache size:** [`ConditionalCacheCountingHelper::Count`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/browsing_data/content/conditional_cache_counting_helper.h#34).
  The Mac uses [the simple cache](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/net/disk_cache/backend_experiment.h#16), which can measure a range, so the size is not just an
  upper limit. A negative result is an error: answer "cannot tell". (read in source)
- **Downloads:** count the download manager's items ourselves and leave out active ones. Chromium's own
  [`DownloadsCounter`](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/browsing_data/counters/downloads_counter.cc#57) includes them, but clearing
  [skips them](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/browser/download/download_manager_impl.cc#1231). (read in source)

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
7. Quit while clearing. The app ends, and the next start is clean.

**Shell needs:** the sheet, built first against the fakes. For "Today", pass local midnight. Work out `since` once and use it for
both calls, so what was counted is what goes.

**Depends on:** nothing.

<details><summary>Files</summary>

- `BrowserContext::GetBrowsingDataRemover()`: [content/public/browser/browser_context.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browser_context.h#149)
- `ORIGIN_TYPE_UNPROTECTED_WEB`: [content/public/browser/browsing_data_remover.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/content/public/browser/browsing_data_remover.h#179)
- `ORIGIN_TYPE_EXTENSION`: [chrome/browser/browsing_data/chrome_browsing_data_remover_constants.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/chrome/browser/browsing_data/chrome_browsing_data_remover_constants.h#122)
- `HistoryCounter`: [components/browsing_data/core/counters/history_counter.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/156.0.8078.48/components/browsing_data/core/counters/history_counter.h#24)

</details>
