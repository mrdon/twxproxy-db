# Not ported

One line per `NotPorted(...)` call: name, location, reason, plan.

- `PostNotification dispatch (event queued, no event loop until Phase 2)`: `core/TWXEvents.pas` `PostEvent` (called by `Core.PostNotification`, only caller `Script.pas:986`). The original posted `WM_USER` to the VCL message pump. Events are queued FIFO but not dispatched. Plan: the Phase 2 event loop calls `ProcessPostedEvents`.
