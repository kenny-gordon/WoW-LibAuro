# API reference

```lua
local AuroThrottle = LibStub("AuroThrottle-1.0")
```

All functions are methods: call them with `:`.

Failures are tables:

```lua
{code = "E_QUEUE_FULL", message = "AuroThrottle queue is full.", retryable = true, nativeResult = nil}
```

`nativeResult` is set when the failure came from a value the client returned.
See [Error codes](errors.md).

---

## AuroThrottle:Send(prefix, text, channel, target, options)

Queues one addon message.

| Parameter | Type | Description |
|---|---|---|
| `prefix` | string | 1-16 bytes, no control characters or `|`. Register it with the client yourself. |
| `text` | string | 0-255 bytes, no NUL. |
| `channel` | string | `WHISPER`, `CHANNEL`, `GUILD`, `OFFICER`, `PARTY`, `RAID` or `INSTANCE_CHAT`. |
| `target` | string, number or nil | Required for `WHISPER` (a player name, at most 100 bytes) and `CHANNEL` (a channel number, 1 or more). Must be nil for the others. |
| `options` | table or nil | See below. |

| Option | Type | Default | Description |
|---|---|---|---|
| `priority` | string | `"NORMAL"` | `ALERT`, `NORMAL` or `BULK`. |
| `deadline` | number | none | A `GetTime()` value. A message still queued at that time fails with `E_TIMEOUT`, or `E_LOCKDOWN` if chat lockdown is in effect. |
| `onResult` | function | none | `onResult(ok, info)`. On success `info.attempts` is how many tries it took; on failure `info` is a failure table. |

**Returns** a handle (string), or `nil, failure`.

**Immediate failures:** `E_ARGUMENT` (invalid arguments), `E_UNAVAILABLE`
(the account cannot send addon messages), `E_QUEUE_FULL` (retryable).

**Later failures, through `onResult`:** `E_NATIVE_SEND`, `E_OFFLINE`,
`E_ARGUMENT` (not in a group or guild), `E_UNAVAILABLE` (prefix not allowed),
`E_THROTTLED`, `E_TIMEOUT`, `E_LOCKDOWN`, `E_CANCELLED`.

```lua
local handle, failure = AuroThrottle:Send("MyAddon", "ping", "WHISPER", "Bob-AzjolNerub", {
    priority = "ALERT",
    deadline = GetTime() + 5,
    onResult = function(ok, info)
        if not ok and info.retryable then ScheduleRetry() end
    end,
})
```

---

## AuroThrottle:Cancel(handle)

Withdraws a message that is still queued. Its `onResult` is called with
`E_CANCELLED`.

| Parameter | Type | Description |
|---|---|---|
| `handle` | string | A handle returned by `Send`. |

**Returns** `true`, or `nil, failure` with `E_NOT_FOUND` if the message was
already sent, already failed, or never existed.

---

## AuroThrottle:GetStats()

**Returns** a table:

| Field | Description |
|---|---|
| `queued` | Messages waiting. |
| `bytes` | Text bytes waiting. |
| `available` | Bandwidth budget available, in characters, rounded down, never negative. |
| `locked` | `true` while chat lockdown is in effect. |
| `foreign` | Total bandwidth cost charged for other addons' sends this session. |

`available` is updated on each frame while messages are queued, so it can be
out of date when the queue is empty.

---

## AuroThrottle:IsLocked()

**Returns** `true` while sending is paused for chat lockdown. That is the case
when the restriction event reported the Chat restriction active,
`C_ChatInfo.InChatMessagingLockdown()` returns true, or a send recently
returned the lockdown result. See
[Lockdown and restricted accounts](lockdown-and-restricted-accounts.md).

---

## AuroThrottle:IsRestrictedAccount()

**Returns** `true` for trial and veteran accounts on clients where those
accounts cannot send addon messages (Retail 12.1.7+ and WoW: Forever 1.60.1+).
`Send` refuses such accounts with `E_UNAVAILABLE`.

---

## AuroThrottle.limits

A read-only table of the values in use. A newer copy of the library refills the
same table, so a cached reference stays current.

| Field | Value | Meaning |
|---|---|---|
| `cps` | 800 | Bandwidth refill, characters per second |
| `burst` | 4000 | Bandwidth bucket size |
| `overhead` | 40 | Added to each message's cost |
| `maxText` | 255 | Longest text |
| `maxLane` | 256 | Messages per prefix and priority |
| `maxQueued` | 2048 | Messages in total |
| `maxBytes` | 524288 | Text bytes in total |
| `maxThrottled` | 8 | AuroThrottle results before a message fails |
| `prefixBurst` | 10 | Per-prefix allowance up front |
| `prefixRate` | 1 | Per-prefix allowance refill, per second |

---

## Internal functions

`AuroThrottle:_Tick()` and `AuroThrottle:_Foreign(prefix, text)` are called by the
library's frame and hooks. Do not call them. `AuroThrottle.state` holds the queue
and is shared with newer copies of the library; do not modify it.
