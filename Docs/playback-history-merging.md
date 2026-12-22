# Playback History: Merge by Film (#8581)

Switching a line or source for the same film used to leave one history row per source, making the
history page long and scattering the viewer's progress. The History page now offers **Merge by Film**
and **Original List** views over the same saved records.

## Film identity

`PlaybackHistoryMerger.groups(_:)` groups records by:

1. `TitleMatch.normalize(videoName)` — case, spacing, punctuation, full/half width and
   Traditional/Simplified characters are folded, so `猫鼬 · 正片` and `猫鼬 · HD`, or
   `MISSION: IMPOSSIBLE` and `mission impossible`, meet on one card.
2. Release year when known: years within one year of each other (sources sometimes disagree by one)
   share a card; a remake years apart stays separate. Records without a year join the newest known
   year of that title.
3. Records without a title are never merged into one another.

Saved records are unchanged: no migration, no deletion, and sync/iCloud/resume caches keep their
existing `PlaybackHistoryEntry.id` keys. The merge is a display-time grouping.

## What a merged card shows

- One row per source (`origin | sourceKey | videoID`, or the drive for Cloud Files), newest first,
  holding that source's most recent record and its record count.
- **Most recent** marks the source used last; **Resume default** marks the card's progress source.
- The default progress is the furthest *unfinished* record among the source rows, with the newest
  record breaking ties. Finished or whole-title-watched records start over on resume, so they do
  not hide an unfinished one; when every source is finished, the newest one is shown.
- Tapping the card resumes the default source; expanding the card lists each source with its
  progress and status, and tapping a row resumes from that exact source.

## View toggle and management

- **Merge by Film / Original List** chips sit at the top of Playback History; the choice is stored in
  `UserDefaults` (`playbackHistory.mergeByFilm`, default on) and included in backup/restore settings.
- Filtering by All / Videos / Music and searching by title or source work in both views.
- In Manage mode, selecting a merged film selects all of its source records, so deleting it clears
  every copy of that film; the Original List keeps per-row selection.

## Verification

`Tests/TVCoreTests/PlaybackHistoryMergingTests.swift` covers cross-source folding, title
normalization, year separation, progress inheritance, latest-record-per-source and untitled
records. UI and platform build verification remain with CI and device testing.
