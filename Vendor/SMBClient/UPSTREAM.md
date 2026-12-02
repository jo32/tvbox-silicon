# SMBClient

Upstream: https://github.com/kishikawakatsumi/SMBClient, commit 66eafaa6d17e034e8036dee4b3ebc1b52cb53919
(2026-04-27), MIT license.

A pure-Swift SMB 2 client (dialects 2.0.2 and 2.1, NTLMv2 sign-in, HMAC-SHA256 signing) on the Network framework.
Only `Sources/SMBClient` is vendored, unmodified. It is compiled in the Swift 5 language mode: its classes predate
strict concurrency. `Sources/TVCore/SMB.swift` is this project's side: it keeps one client per share and calls each
one from a single task at a time.

SMB 3 is not spoken, so a share that insists on SMB 3 encryption doesn't open. libsmb2, which speaks SMB 3, is LGPL.
