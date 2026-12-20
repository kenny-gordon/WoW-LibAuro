# Getting started

## Embedding

AuroThrottle is part of the LibAuro framework. Copy LibAuro into your addon,
usually as `Libs/LibAuro/`, and load LibStub and the libraries you use:

```text
## In your .toc
Libs\LibAuro\LibStub\LibStub.lua
Libs\LibAuro\AuroThrottle-1.0\AuroThrottle-1.0.xml
```

`AuroThrottle-1.0.xml` loads `AuroThrottle-1.0.lua`. If several addons
embed the library, LibStub keeps the newest copy, and that copy takes over the
queue of any older one, so nothing queued is lost.

LibAuro can also be installed as a standalone addon through `LibAuro.toc`.
Release packages leave out `tests/` and `docs/`.

## Sending a message

Register your prefix with the client first; the throttle does not do this for
you.

```lua
local PREFIX = "MyAddon"
C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)

local AuroThrottle = LibStub("AuroThrottle-1.0")

local handle, failure = AuroThrottle:Send(PREFIX, "hello", "GUILD", nil, {
    priority = "NORMAL",
    onResult = function(ok, info)
        if ok then
            print("sent after", info.attempts, "attempt(s)")
        else
            print("not sent:", info.code, info.message)
        end
    end,
})

if not handle then
    -- Rejected immediately (bad arguments, full queue, restricted account).
    -- No onResult call follows.
    print("rejected:", failure.code)
end
```

Things to know from the start:

- **One callback per message.** Every message that `Send` accepts gets
  exactly one `onResult` call: sent, failed, cancelled or expired. It always
  runs on a later frame, never inside `Send`.
- **Rejections are immediate.** If `Send` returns `nil, failure`, there is no
  callback.
- **Text limits.** At most 255 bytes, no NUL bytes. Use
  [AuroComm](../AuroComm-1.0/README.md) for
  anything larger or binary.
- **Order** is kept within one prefix and priority. Messages in different
  priorities may overtake each other.

## Choosing a priority

| Priority | Use for | Share when the queue is busy |
|---|---|---|
| `ALERT` | Time-critical, small: interrupts, pulls | 4 of every 7 sends |
| `NORMAL` | Most traffic (the default) | 2 of 7 |
| `BULK` | Large or background transfers | at least 1 of 7 |

Empty priorities are skipped, so a priority alone in the queue gets the whole
budget. See [Bandwidth and fairness](bandwidth-and-fairness.md).

## Cancelling and deadlines

```lua
local handle = AuroThrottle:Send(PREFIX, text, "WHISPER", "Name-Realm", {
    deadline = GetTime() + 10, -- give up if still queued after 10 seconds
    onResult = function(ok, info) end,
})

AuroThrottle:Cancel(handle) -- withdraws it if it is still queued
```

A message that has already been handed to the client cannot be withdrawn.

## Next steps

- [API reference](api.md) for every function and option.
- [Lockdown and restricted accounts](lockdown-and-restricted-accounts.md)
  before you rely on sends during encounters or Mythic+.
