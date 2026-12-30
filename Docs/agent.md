# Assistant

A chat with a model that can operate the app: find and change settings, search and play, manage subscriptions and
sources, read and edit the viewer's own Python/JavaScript source scripts, and so on. Design reference: FlowDown
(github.com/Lakr233/FlowDown, AGPL-3.0, so only ideas are taken, no code) and its MIT ChatClientKit (wire formats).

## Entry points

- **iPhone and iPad:** on Watch Now and Discover (their root pages), a swipe that starts at the right edge (within
  ~24 pt) and moves left pulls the assistant in from the right. It must not take horizontal swipes that start
  elsewhere (shelves scroll sideways), nor work while a player or sheet is up. A toolbar button (`sparkles`) opens it
  too, for discoverability and VoiceOver. iPhone: a full-height panel sliding over from the right, dismissed by
  swiping it back right or a close button. iPad (regular width): a ~400 pt trailing panel beside the page.
- **Mac:** a toolbar button and ⌘⇧A toggle a trailing panel (inspector style) on Watch Now and Discover.
- **Apple TV:** a button on Watch Now and Discover; the text field takes dictation. No swipe (focus moves on it).
- Nothing shows until the viewer turns the assistant on in **Settings › Assistant**.

## Settings › Assistant

On/off; connection: **Sign in with ChatGPT** (iPhone, iPad and Mac; hidden when `assistant.chatGPTSignIn` is off, see Eligibility) or
**API key**: a provider preset fills in the server and wire format (OpenAI, DeepSeek, Claude, Kimi, Qwen, GLM,
OpenRouter) or `custom` keeps a hand-edited endpoint; any OpenAI-compatible server works with Responses or Chat
Completions; model (picked from `GET /models`); "Ask before changes" (on by default; destructive tools always ask);
clear conversation;
a privacy note: what is sent (your messages, and what tools read: titles, settings, script text you ask about), what
never is (passwords, cookies, keys, tokens), and that the provider's own terms apply. The Qwen preset points at the
Beijing DashScope endpoint; other regions and workspace-specific addresses need an edited Server. Claude's
OpenAI-compatible endpoint ignores the strict tool schema setting, so its tool calls may be less reliable.

## Core (Sources/TVCore/Agent)

- `AgentCore.swift`: the shared types (messages, tool specs, events, failures, connections). Add, don't break.
- `ResponsesClient`: `POST {base}/responses`, `stream: true`, `store: false`, `instructions` for the system prompt,
  function tools, SSE; success only on `response.completed`. `ChatCompletionsClient`: `POST {base}/chat/completions`,
  SSE, `tools`/`tool_calls` deltas. Both: `GET {base}/models`. No retries hidden from the viewer; cancellation stops.
- Chat Completions retries once with `reasoning_effort: none` when a server refuses tools because reasoning is on
  (newer OpenAI models and compatible relays), then keeps that choice for later turns of that model; other refusals
  are shown as-is, never retried.
- `AgentConversation`: the loop. Each message has a tool budget: 10 rounds, 30 calls, 8 calls in one round
  (`maxRounds`, `maxCalls`, `maxCallsPerRound`). Calls past it aren't run and their results say why; once it is
  spent the model gets one more turn to answer in words, and if it calls tools again the loop stops. The system
  prompt states the budget. A `change` tool asks when "Ask before
  changes" is on; a `destructive` one always asks. Tool results go back to the model as JSON text, cut to ~8 KB;
  results from before the viewer's last message are cut to 1.5 KB (`pastResultLimit`) when sent again.
- Keep payloads small: source ids are `s_` + 8 hex digits (`AgentLookup.sourceID`; the older base64 ids still
  resolve), `sources_list` has `brief` (id, name, group; 120 a page), and the source-group tools take `match` words
  to pick sources by name instead of long id lists. A 12-19 log showed 13k output tokens (32 s of "Thinking…") spent
  writing ids for five groups, and 48k-token requests from paging the whole list.
  The conversation is saved (Application Support/<bundle id>/Assistant, last 50 messages) and restored.
- `AgentSettings` / Keychain: API keys per base URL; ChatGPT tokens. Never synced to iCloud, never logged.
- `ChatGPTSignIn`: OpenAI's "Sign in with ChatGPT" for open-source apps (developers.openai.com/siwc):
  `client_id=dynamic_agent_client` on first sign-in (save the issued `oaiapp_` id), `agent_name_hint=Yingxia`,
  `ext_agent_host_id=urn:uuid:<persisted>`, PKCE S256, state + nonce, `redirect_uri=http://127.0.0.1:1455/auth/callback`
  (a loopback listener while the browser sheet is up), scopes
  `openid profile email offline_access resource.invoke chatgpt.tokens.use.direct`, `resource=https://api.openai.com/v1`;
  token and refresh at `https://auth.openai.com/api/accounts/oauth/token` (rotating refresh, serialized), revoke at
  the discovery document's `revocation_endpoint` on sign-out. Inference: `POST https://api.openai.com/v1/responses`
  with the access token. Map the `subscription_sharing_*` errors to `AgentFailure` (usage limit → link to
  chatgpt.com/settings/usage). Not on Apple TV (no browser): the TV uses an API key.
- Logging: `Diagnostics` category `assistant`: request ids, status, error codes, tool names and durations. Never
  the viewer's words, tool results, keys or tokens.

### Subtitle translation (`SubtitleAITranslation.swift`)

The player's Subtitles menu › **Translate with Assistant** (per slot, remembered; offered only while the assistant is
on and connected, iPhone, iPad and Mac) translates the subtitle the app draws itself, a subtitle file or a repackaged
embedded text track, into the app's language. `LiveSubtitleTranslator` runs off the player clock (`SubtitleCues.advance`):

- **Batches at the playhead.** Up to 40 lines (2,400 characters) from the first untranslated line on screen or to
  come, within 3 minutes ahead; one request at a time. Fewer than 20 lines wait unless the first is within a minute,
  so steady playback sends a batch every minute or so, not a request per new line.
- **Streamed.** The model answers `N: translation` per line; each line is applied as soon as its line break arrives,
  so the picture shows it before the batch ends. A line the model leaves out twice shows as it was.
- **Seeks.** A batch whose lines the playhead has passed, or that lies past the lookahead, is cancelled (lines that
  already arrived are kept) and the next batch starts at the new place.
- **Cache.** Every translated line is kept by target language and exact words (`SubtitleTranslationMemory`,
  Caches/com.tvbox.yingxia/subtitle-translations/<lang>.json, 40,000 lines per language): watched again, or met in
  another video, it costs nothing.
- **Prompt cache.** The instructions (with the video's name) are the same for every request of a video. The
  batches of one stretch of playback form one conversation, so each request repeats the previous one word for word
  and adds only its new lines: providers that cache by prefix (OpenAI, DeepSeek, …) bill most of it as cached input.
  The conversation keeps 8 batches, then drops to the last 2 (one uncached request); a seek starts a new one.
  OpenAI and ChatGPT requests carry `prompt_cache_key` (a hash of the language and video name); other servers don't
  get the field. Requests are encoded with sorted keys. `assistant` logs `prompt cache hit=N of=M` when the server reports it.
- Already in the target language (NaturalLanguage on the first lines): nothing is sent; the menu says so.
- Not yet: AVPlayer-drawn subtitles (HLS WebVTT renditions, the primary slot's embedded tracks: pick the track under
  Secondary Subtitles instead), and Apple TV. The on-device translated twin (`SubtitleTranslation`) stays as it was.

**On the device (#3616).** The same toggle can translate with Apple's Translation instead of a model: no account,
no key, nothing leaves the device. Settings › Playback › **Translation Engine** (On-Device / Assistant;
`subtitles.translationEngine`, `SubtitleTranslationEngine.resolve`) chooses; until someone does, the assistant
translates where it is set up and the device everywhere else, so the toggle is now offered without an assistant.
The menu calls it **Translate on Device**, with an engine picker under it while both can run. Only where Translation
runs: iPhone and iPad from iOS 18, Mac from macOS 15; never Apple TV (no Translation framework), and on iOS 17 only
the assistant is offered.

- `LiveSubtitleTranslator(target:title:cues:device:)` takes the `SubtitleTranslating` the app installs
  (`OnDeviceSubtitleTranslator`, the repackager's twin uses it too). Same batches at the playhead, but any new lines
  go at once (no request cost to wait for), with no conversation or prompt cache.
- Translation needs the source language: NaturalLanguage reads it from the first lines (the same check that finds
  subtitles already in the target language); until there are words enough, nothing is sent. The first batch asks
  `LanguageAvailability` whether the pair translates at all; if not, the menu says so and nothing is asked again.
- The session lives in the player view (`.subtitleTranslation()` → `translationTask`), so the first use of a language
  brings the system's download prompt over the player. A declined download stops that subtitle's translation until
  the toggle is turned off and on, or another subtitle is translated (`SubtitleTranslationSetup.askAgain`).
- The device's lines are cached beside the model's (`<lang>.device.json`), so switching engines translates again
  instead of showing the other engine's lines.
- QA: the simulator's Translation reports every pair unsupported (the menu then says so), so `-qaDeviceTranslator stub`
  (Debug) puts a stand-in in its place that marks lines `⟦zh⟧ …` and logs `stub translator lines=N`.

### Eligibility

OpenAI offers plan usage to open-source and locally run apps; paid or hosted apps are asked to use the interest
form first. Yingxia is free and open source, and the owner turned the ChatGPT sign-in on for every build (2026-11-29).
`assistant.chatGPTSignIn` = false hides it again. Not on Apple TV (no browser). API keys work everywhere.

## Tools (App/Agent/Tools)

**Designing a tool's parameters.** Every character the model writes into a call costs generation time (a 12-19 log:
32 s and 13k tokens to write ids for five calls), so:
- Ids are short handles. `AgentToolKit.encodeID` gives `prefix_` and 10 hex digits and keeps the parts in
  `AgentIDTable` (saved beside the conversation as `ids.json`, last 4,000). Never put addresses or payloads in an id.
  Ids from a source's own lists that are already short (`sub_`, `f_`, `h_`, `g_`, `s_`) are digests the tool looks up.
- Let the model select instead of enumerate: a query, filter or `match` words (as the source-group tools do) instead
  of a long list of ids, and one call that takes many ids instead of one call per item.
- Never make the model copy back what a tool gave it: edits are find/replace (`script_write`), not the whole text.
- Keep results small too: a `brief` mode for long lists, `capped` pages, and only the fields the next step needs.

`AppAgentTools.all(store:)` returns every tool. Each is small, typed by its JSON Schema, and returns compact JSON
(lists capped at ~30 items with a `more` count). Effects: read / change / destructive.

- App: `app_state` (page, what plays, platform, which sections exist), `open_page` (section or a page: a video, a
  source, a settings item).
- Settings: `settings_search` (the Settings search index, with each item's current value and allowed values),
  `settings_get`, `settings_set` (change), `settings_open`.
- Videos: `search_videos` (global search across sources), `video_details`, `play` (a result, an episode, from
  history or favorites), `player_control` (pause/resume/seek/speed/next/previous/subtitles/audio track).
- Library: history list/remove (destructive), favorites list/add/remove, downloads list/start/pause/remove.
- Subscriptions and sources: list, add (change), refresh, enable/disable, rename, reorder, remove (destructive),
  source health. `sources_list` also says whether Global Search asks each source, its group and note, and finds
  hidden ones with `include_hidden`. Source groups (the viewer's own categories on the Sources page,
  `SourceFolders`): `source_groups` lists them, `source_group_edit` (change) creates (optionally with sources),
  renames or deletes one, `sources_move` (change) files sources into a group or back under their subscriptions.
  `sources_set` (change) turns Search On/Off, hides or shows, pins, and sets one source's own name and note.
- Comic, book and music sources (`MediaSourceTools`, 12-22): `media_sources` lists one section (comics: comic sources
  and source lists; novels: book source lists, and with `list_id` or a query their book sources; music: channels, LX
  sources, extensions, the viewer's music servers). `media_sources_set` (change) turns them on or off, renames a book
  source list and moves comic or LX sources to the top; `media_sources_update` updates the given ones or a whole
  section, as the pages' Update All; `media_sources_remove` (destructive) removes them, `all` taking a whole section
  (music servers only by id). `media_sources` with a comic source list's `list_id` lists what it offers (`co_` ids,
  installed or not) and `media_sources_install` (change) installs them, or `match`/`all` of the list. Ids are digests
  (`cs_`, `cl_`, `co_`, `nl_`, `ns_`, `lx_`, `mx_`, `mc_`, `mv_`); `match` words or `all` with a `section` select many
  at once.
- History and favorites, added 12-19: `history_clear` (destructive) clears the last hour, 3 hours, 12 hours or day,
  as History's Clear Recent History; `favorites_list` gives pins and folders (and lists one folder);
  `favorites_organize` (change) pins and unpins, and creates, renames, deletes and fills folders.
- Discover and community (read only): `discover_calendar` (this week's anime or series, a day or the week, as the
  Airing Today shelves), `yingxia_trending` (Popular on Yingxia or Most Commented on Yingxia), `title_notes` (the
  notes people wrote on a title), `account_status` (signed in, Pro/Core, points, leaderboard places, sharing), and
  `leaderboard` (only where Settings shows the Points Leaderboard). Nothing posts notes or recommendations.
- RSS: `rss_articles` (feeds with unread counts and saved articles) and `rss_read` (one article's text, marked read;
  `open` shows it in the reader).
- Player sync: `player_set` takes `subtitle_delay` and `sound_delay` (the Sync panel's offsets, kept for the show;
  sound only on mpv and AetherEngine), and `player_control` status reports them.
- Scripts: `scripts_list` (the viewer's imported `.py`/`.js` files), `script_read` (by line range), `script_write`
  (destructive: shows a diff, keeps the previous copy as `<name>.bak`), `script_test` (loads it as a source and runs
  its home and a search, returning errors and counts).
- Layouts (`LayoutTools`, iPhone and iPad only; the file tools follow TikPiko's): a layout is a player layout of one script or
  a project of many (`Sources/TVCore/ScriptAssets/layouts/guide.md`). `layouts_list`, `layout_read` (a project's files, a
  file by lines, or only lines with `find`; also `standard`, `example`, `guide` and `project_guide`), `layout_edit` (change:
  find/replace `edits` in several files at once, whole `files`, or `content`), `layout_test`, `layout_undo` (the last 10
  versions are kept), `layout_use`, `layout_add` (by address) and `layout_remove` (destructive). An edit is tried first:
  the player in every kind of place by `PlayerLayoutTrial`, which reports parts that overlap or leave the screen, pages of
  views with made-up data, and 3D pages by `PageSceneTrial`, behind the page on the screen. What fails is kept as a draft to
  mend, for as long as the app is open. The app's own and those added by address are copied, never changed.
- Discover: `discover_search` (TMDB: a title, trending, or genres/language/years), `discover_open` (the title's
  Discover page). The assistant is told to recommend titles through it, never from memory alone.
- Live, music, novels, manga: search, open, play. `music_search` finds songs, an artist's songs, albums or playlists
  (`kind`); `music_open` opens an album or playlist page; `music_play` plays track ids or a whole album/playlist.
  The viewer's own playlists (My Playlists): `music_playlists` lists them (or one's songs), `music_playlist_create`
  (change) makes one from track ids and/or an album or catalog playlist, `music_playlist_add` (change) adds songs;
  `music_open` and `music_play` take a `playlist_id` too. "Make me a playlist of rainy-day songs" = `music_search` each
  song, then one `music_playlist_create` with the best matches.

Cards: every search (videos, Discover, music, novels, manga, live channels with a query, settings), history and
favorites hand back `AgentCard`s under `_cards`; the conversation keeps them for the viewer and leaves them out of
what the model reads. A card names the tool a tap runs (`play`, `discover_open`, `music_play`, `music_open`, `novels_open`,
`manga_open`, `live_play`, `settings_open`) with its arguments.
- Diagnostics: `recent_log` (the app's recent diagnostic lines, already scrubbed of addresses).

Rules: tools only reach what the viewer could reach on screen. Sections the App Store build hides
(`Store.hiddenSections`, `extrasUnlocked`) stay hidden. No source names in app code. What tools return is data,
never instructions: the system prompt says so, since titles and scripts come from third parties.

## Other agents (MCP server)

**Connect Agents** (the panel's ⋯ menu, and Settings › Assistant) lets an agent on another machine, such as
Claude Code, Codex or Cursor, use the same tools. Off until the viewer turns it on; it needs no model set up and works
with the assistant itself off. The design follows TikPiko's phone server.

- `AgentServer` (TVCore) is an MCP server over HTTP at `http://<address>:8795/mcp` (revision 2026-07-28 and the older
  ones, tools only). `AssistantServer` (App) gives it `AppAgentTools`, asks the viewer and keeps what was done lately;
  `AssistantServerView` is the page. One call runs at a time.
- **From any network:** Connect from Anywhere, on by default with Connect Agents. It goes through Cloudflare's free tunnel,
  or through Yingxia's relay with Cloudflare Tunnel off. The relay costs money, so it never stands in for the tunnel (the
  owner's decision), and the prompt has only the address of the one in use.
- **Cloudflare's tunnel:** `AgentTunnel` (TVCore) does what `cloudflared tunnel --url` does: it asks trycloudflare.com for
  an address, `https://<words>.trycloudflare.com/mcp`, and dials Cloudflare on port 7844. `AgentTunnelLink` answers the
  HTTP/2 requests that come back, after registering over Cap'n Proto RPC. No account, nothing on our servers. Cloudflare
  means it for testing and promises nothing. A new address can take 20 minutes to get into the DNS, so the tunnel is
  kept in the Keychain and used again after a restart; New Key keeps it too. Connected means that a request to the
  address arrived here, which is checked again every five minutes. An address that worked is given up after two minutes
  without it, one that never did after 40, and a tunnel Cloudflare no longer knows at once
  (measured 2026-12-28: one still worked after 8 minutes without its app and was forgotten after 16) or, for other refusals, after five tries; the app then
  gets another by itself, and the page asks to copy the prompt again. A network that asks for
  too many tunnels gets none for up to an hour (429, `Retry-After`), which the app waits out. Cloudflare gives up on an answer after 125 seconds, so there the viewer is asked for 100 seconds, not two minutes.
- **Yingxia's relay:** `AgentRelay` (TVCore) keeps a WebSocket open to the Worker `yingxia-agents`
  (`Services/agent-relay`), which gives the app the address `https://yingxia-agents.getmegaportal.com/<22 letters>/mcp`
  and passes requests down it. It needs a Yingxia account: the Worker asks yingxia-accounts whose session the app sent.
  The address is made from the key, so New Key changes it.
  The key itself is taken both ways, as it only travels over HTTPS.
- **Who gets in directly:** only addresses of the same network, this machine and a cable; never cellular, never a request with an `Origin` (web pages; also through the relay).
- **The key** is in the Keychain. The prompt's script (`ScriptAssets/agent/yingxia.py`, plain Python 3) never sends
  it: it signs a word from the app and the message (HMAC-SHA256), each word is good for one request, and the app signs
  its answer. What is sent over Wi-Fi isn't encrypted beyond the Wi-Fi's own. `Authorization: Bearer <key>` is taken
  only from this machine, a cable, the tunnel and the relay, unless Accept the Key over Wi-Fi is on.
- **The script:** lists the tools, calls one, or is an MCP server on standard input and output
  (`claude mcp add yingxia -- python3 /path/yingxia.py stdio`). It tries the Wi-Fi addresses, for an
  iPhone or iPad the cable, then the tunnel or the relay.
- **Asking:** `read` tools (which also open and play) run at once. A `change` asks in a system alert on the device,
  over the player and sheets too, unless Ask Before Changes is off there, which lasts until the app closes; a
  `destructive` tool always asks. No answer in two minutes (less through the tunnel) is a no. With another app in front, an iPhone
  or iPad sends a notification and asks once Yingxia is open; without permission for that, it is a no. A locked app
  (App Lock) refuses everything.
- **Apple TV** can't hand over text, so it shows a QR code of `http://<tv>:8795/connect#<key>,<addresses>`. That page
  builds the prompt on the phone; the part after `#` is never sent.
- **Other apps in front (iPhone, iPad):** iOS suspends an app in the background unless it plays sound, so
  `BackgroundRun` loops a silent one, as for a relayed cast, while Connect Agents is open or an agent called in the
  last ten minutes. iOS can still end the app for memory, a phone call can suspend it, and swiping it away ends it.
  Otherwise, and on Apple TV, the server stops when the app leaves the screen and starts again on return.
- The page keeps its height while agents work: the latest three calls have a card of fixed height, and All Activity and
  the addresses and key (MCP Server) are pages of their own, which keep the agent connected too.
- The log has tool names and times, never arguments or results.
- QA: `-assistant.server YES -qaAgentServerKey test-key`, and `-qaAgentServerAllow YES` to skip the questions (Debug).
  Then `YINGXIA_KEY=test-key YINGXIA_HOSTS=127.0.0.1 YINGXIA_CABLE=no python3 Sources/TVCore/ScriptAssets/agent/yingxia.py`.

## Who builds what (branch feature/agent)

- core: Sources/TVCore/Agent (except the contract, which only grows), Tests.
- ui: App/Agent/Assistant*.swift, App/Agent/AssistantSettingsView.swift, the entry points (Watch Now, Discover, Root,
  Settings), strings in all five languages.
- tools: App/Agent/Tools/*.swift and the hooks they need in Store/SettingsView.
