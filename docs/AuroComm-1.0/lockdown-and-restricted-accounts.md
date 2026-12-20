# Lockdown and restricted accounts

Both are detected by AuroThrottle; see its
[lockdown page](../AuroThrottle-1.0/lockdown-and-restricted-accounts.md)
for the signals and the reported client behavior. This page covers what
AuroComm adds on top.

## Chat lockdown

During chat lockdown no packet leaves the client. AuroComm changes how its
timers behave so that transfers survive a long encounter or Mythic+ run:

| Timer | During lockdown |
|---|---|
| Idle timeout (120 s without progress) | stands still |
| Total lifetime of a request | stands still |
| Version-query collection window | stands still |
| Queued receipts and version replies | stand still |
| Incoming partial transfers | stand still (the sender is usually locked too) |
| **Your `deadline`** | **keeps running** |

When lockdown ends, transfers continue where they stopped.

If your `deadline` passes during lockdown, the request fails with
**`E_LOCKDOWN`** (retryable) rather than `E_TIMEOUT`, so you can tell "the
encounter got in the way" from "it was too slow".

`Send` keeps accepting requests during lockdown, up to the usual limits.

### Recommendations

- **Leave out the deadline for data that can wait.** It will go out after the
  lockdown.
- **Retry `E_LOCKDOWN` failures later**, for example on
  `ENCOUNTER_END` or when `AuroThrottle:IsLocked()` turns false, if the data is
  still relevant.
- **For values that change often, use AuroEvents.** It holds them during
  lockdown and sends only the latest afterwards, not a backlog.

## Restricted accounts

On clients where trial and veteran accounts cannot send addon messages
(reported for Retail 12.1.7+ and WoW: Forever 1.60.1+):

- `Send` and `CheckVersions` return `nil` with **`E_UNAVAILABLE`**.
- Automatic replies are skipped silently: no receipts, no version replies, and
  no error is raised for them.
- Receiving works normally; `onMessage` and `onVersion` are still called.

Check `LibStub("AuroThrottle-1.0"):IsRestrictedAccount()` to adjust your
interface, for example to hide a "share" button.
