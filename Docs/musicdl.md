# musicdl-format Python music sources

Music Settings › Music Extensions accepts, besides Listenify extensions (.js), a single Python file that defines one
subclass of musicdl's `BaseMusicClient`. Yingxia ships no such sources: the listener adds a file they chose, by address
(an HTTP(S) link or a GitHub file page) on every platform, or from a file on iPhone, iPad and Mac. Adding one runs the
script to find its client, so add only scripts you trust.

## What works

- Song search, with pages when the client takes a `page`, and playback of the HTTP(S) audio address it returns.
  Albums, playlists, charts, sign-ins, downloads, transcoding and encrypted media are not part of this interface.
- A saved song keeps its search words, page and ID. When its address has expired, or after a restart, the same page is
  searched again and the song found by its ID; if the site has reordered its results, search again.
- Each source runs in the app's own Python host (`Runtime/PythonHost/base/music.py`), one request at a time, with the
  same timeouts and cancellation as Python spiders. Where the platform has no Python runtime, adding or using one shows
  an error instead.

## Helper modules

Some source files import helper modules from musicdl's `utils` package. The host fetches only the helpers listed in
`Runtime/PythonHost/base/music_helpers.py`, from one pinned musicdl commit, and runs a helper only when its SHA-256
matches the one recorded there, also when it is read back from the cache. Downloads have a size limit and a time limit,
run in the Python host (never on the main thread), and are kept in the source's profile under the app's Caches folder.
A helper that is not listed, fails its checksum, or needs a library the host doesn't have makes the source fail with an
error; nothing else is affected.

The pure-Python libraries these files import (`json-repair`, `pathvalidate`, `platformdirs`) are pinned in
`Runtime/PythonHost/requirements.txt`; a Python runtime built before they were added reports the missing module.

## Storage

Everything a source keeps (its helpers and what its client writes to `work_dir`) is under
`Caches/com.tvbox.yingxia/MusicPython`, so the system may clear it; it is fetched again when needed. iCloud sync
carries the extension list, and a file added from the device, as it does for Listenify extensions; never a source's
profile.

## Checks

`python3 -B Scripts/test-python-music.py` runs the host tests offline. `swift test --filter 'musicdl|musicPythonHost|musicExtension'`
checks the extension library, sync and host protocol.
