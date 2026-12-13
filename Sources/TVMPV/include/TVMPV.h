// libmpv's client API for the second player engine (Docs/mpv-player-plan.md, Sources/TVCore/MPVPlayer.swift).
// The library comes from Scripts/build-apple-mpv.sh (Vendor/MPV).
#ifndef TVMPV_H
#define TVMPV_H

#include <mpv/client.h>
#include <mpv/stream_cb.h>

/// The client API version libmpv was built with, for the log.
unsigned long tvmpv_client_api_version(void);

#endif
