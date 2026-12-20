# Bandwidth and fairness

Three separate limits decide when a queued message is sent. A message goes out
only when all three allow it.

## 1. The bandwidth bucket

The client disconnects players who send too much chat and addon traffic. The
throttle keeps everyone under a conservative budget:

- The bucket holds up to **4000** characters and refills at **800** per second.
- A message costs `#prefix + #text + 40`.
- A message is sent only when the bucket holds at least its cost. Nothing is
  skipped to let a smaller message through first, so large messages are not
  starved.

A queue of 255-byte messages therefore goes out at about 13 at once, then
about 2.7 per second.

### Sharing the budget with other addons

The budget is shared by every addon on the client, not just yours. The
throttle post-hooks the client's send functions with `hooksecurefunc` and
charges other addons' traffic to the same bucket:

| Hooked (namespaced version preferred) | Cost charged |
|---|---|
| `C_ChatInfo.SendAddonMessage` (or global `SendAddonMessage`) | prefix + text + 40 |
| `C_ChatInfo.SendAddonMessageLogged` | prefix + text + 40 |
| `C_ChatInfo.SendChatMessage` (or global `SendChatMessage`) | text + 40 |
| `C_BattleNet.SendGameData` (or global `BNSendGameData`) | prefix + text + 40 |

How the hooks behave:

- **Run after the original.** A post-hook runs after the original function with
  the same arguments, and can neither block nor change the send.
- **Installed once per session.** A newer copy of the library keeps using the
  same hooks.
- **Only the namespaced version** is hooked when it exists, so a global alias
  that calls it is not counted twice.
- **Own sends are excluded.** The throttle's own sends are flagged and not
  charged again.
- **Errors stay inside.** The hook runs inside the other addon's call, so any
  error in it goes to the error handler instead of interrupting that addon.
- **Secret text is charged in full.** A secret prefix or text (Retail 12.x)
  cannot be measured, so it is charged as the largest possible message.

ChatThrottleLib uses the same cost formula and also counts every send. With
both loaded, each charges the other's traffic, and together they stay inside
the budget. `GetStats().foreign` shows how much other addons have used.

The budget can go negative after a burst of foreign traffic; the throttle then
waits until it refills.

## 2. The per-prefix allowance

Current clients also limit each prefix separately. As reported, the allowance
is **10 messages up front, refilled at 1 per second**:

- It is shared by all priorities of a prefix.
- **Whispers outside instances are exempt.** Inside an instance they count
  like any other message.
- A prefix that has used its allowance waits; other prefixes keep sending.

This is the limit that matters most for group traffic. A long transfer on
`GUILD`, `OFFICER`, `PARTY`, `RAID` or `INSTANCE_CHAT` runs at about one packet
per second per prefix.

## 3. AuroThrottle results from the client

If the client still answers `AddonMessageThrottle` or `ChannelThrottle`, the
prefix pauses for 1 second, doubling up to 16 seconds while it keeps
happening. The message stays first in its lane and is retried. After 8
throttle results it fails with `E_THROTTLED` (retryable). A successful send
resets the pause.

Throttling one prefix never pauses another.

## Fairness

**Between priorities:** a fixed rotation of ALERT, ALERT, ALERT, ALERT,
NORMAL, NORMAL, BULK. A priority with nothing ready is skipped. When all three
are busy, BULK still gets one send in seven; when only BULK has traffic, it
gets everything.

**Between prefixes:** within a priority, prefixes take turns, so one addon
with hundreds of queued messages cannot delay another addon's single message
by more than a turn.

**Within a prefix and priority:** first in, first out.

## Queue limits

| Limit | Value | When reached |
|---|---|---|
| Messages per prefix and priority | 256 | `Send` returns `E_QUEUE_FULL` |
| Messages in total | 2048 | `Send` returns `E_QUEUE_FULL` |
| Text bytes in total | 512 KiB | `Send` returns `E_QUEUE_FULL` |
| Sends per frame | 16 | The rest wait for the next frame |

`E_QUEUE_FULL` is retryable: wait and try again, or slow down.

## Idle cost

The throttle's frame runs only while messages are queued or a lockdown is
being waited out. With an empty queue it costs nothing per frame.
