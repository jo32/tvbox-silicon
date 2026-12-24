#pragma once
/// Keeps what ended the app by a signal (a bad memory access, a trap, an abort) in `path` for the next launch, then lets
/// the system end it as it would have. For Apple TV, which has no MetricKit. `origin` is written first (the app's version).
void crash_signal_install(const char *path, const char *origin);
