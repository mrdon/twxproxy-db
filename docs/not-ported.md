# Not ported

One line per `NotPorted(...)` call: name, location, reason, plan.

- `PostNotification dispatch (event queued, no event loop until Phase 2)`: `core/TWXEvents.pas` `PostEvent` (called by `Core.PostNotification`, only caller `Script.pas:986`). The original posted `WM_USER` to the VCL message pump. Events are queued FIFO but not dispatched. Plan: the Phase 2 event loop calls `ProcessPostedEvents`.
- `rdtsc`: `core/Utility.pas` `rdtsc` on CPUs other than i386/x86_64 (e.g. macOS arm64). The original is an x86 `rdtsc` instruction; only `ScriptCmd.pas:1659` uses it. Returns 0. Plan: a monotonic high-resolution counter if a script needs it.
