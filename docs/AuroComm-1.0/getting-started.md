# Getting started

## Embedding

Embed LibStub, AuroThrottle-1.0 and AuroComm-1.0, in that
order:

```text
## In your .toc
Libs\LibAuro\LibStub\LibStub.lua
Libs\LibAuro\AuroThrottle-1.0\AuroThrottle-1.0.xml
Libs\LibAuro\AuroComm-1.0\AuroComm-1.0.xml
```

Loading AuroComm without AuroThrottle raises an error at load time. If several
addons embed the library, LibStub keeps the newest copy, and it carries over
transfers already in progress.

## Registering an endpoint

An endpoint is your addon's connection on one prefix. Registering it also
registers the prefix with the client.

```lua
local AuroComm = LibStub("AuroComm-1.0")

local endpoint, failure = AuroComm:Register("MyAddon", {
    protocol = 1,

    -- Called for every incoming packet, again before a reassembled message is
    -- delivered, and before every automatic reply. Return true to allow.
    authorize = function(peer, context)
        return IsInMyGuild(peer) and SharingEnabled()
    end,

    onMessage = function(message, context)
        -- message.type: the type you gave to Send ("ledger" below)
        -- message.payload: the bytes, exactly as sent
        -- context.peer: who sent it, as "Name-Realm"
        HandleLedger(context.peer, message.payload)
    end,

    onError = function(failure, context)
        -- Problems with incoming traffic, and outgoing ones without their own onError.
        Debug(failure.code, failure.message)
    end,
})
assert(endpoint, failure and failure.message)
```

`protocol` is your own version number for the data format. Peers must use the
same protocol to exchange data; a mismatch is reported as `E_PROTOCOL`. Change
it when you change the meaning of your payloads incompatibly.

## Sending

```lua
local id, failure = endpoint:Send("ledger", payload, {channel = "GUILD"}, {
    onComplete = function(result, context)
        print("done:", result.delivery) -- "sent"
    end,
    onError = function(failure, context)
        print("failed:", failure.code)
    end,
})
```

To a single player, with confirmation that their client reassembled it:

```lua
endpoint:Send("ledger", payload, {channel = "WHISPER", target = "Bob-AzjolNerub"}, {
    receipt = true,
    onComplete = function(result) print(result.delivery) end, -- "received"
})
```

Things to know from the start:

- **`onComplete` is required.** Every accepted send ends in exactly one call to
  `onComplete` or `onError`, always on a later frame.
- **Rejections are immediate.** If `Send` returns `nil, failure`, nothing was
  queued and no callback follows.
- **Payloads are any bytes**, including NUL, up to 256 KiB by default (raise it
  with `maxMessageBytes`, up to 2 MiB).
- **"received" means reassembled, not applied.** The peer's transport has the
  whole message; it does not mean their addon accepted the data.

## Sending Lua tables

AuroComm carries bytes. Serialize first:

```lua
local AuroCodec = LibStub("AuroCodec-1.0")

local packed = assert(AuroCodec:Pack(myTable))
endpoint:Send("ledger", packed, {channel = "GUILD"}, {onComplete = function() end})

-- receiving side, in onMessage:
local ok, value = AuroCodec:Unpack(message.payload, {maxBytes = 262144})
if ok then Apply(value) end
```

Do not use AuroCodec's channel encoding with AuroComm; AuroComm already handles
any bytes.

## Checking peers' versions

```lua
AuroComm:Register("MyAddon", {
    -- ...
    version = {
        release = "1.4.2", build = 7,
        onVersion = function(report, context)
            if report.comparison > 0 then
                print(context.peer, "has a newer version:", report.release)
            end
        end,
    },
})

endpoint:CheckVersions({channel = "GUILD"}, {
    onComplete = function(result) print(result.reports, "replies") end,
})
```

Replies are collected for 15 seconds. They are claims made by the peer, not
verified facts.

## Next steps

- [Delivery and lifecycle](delivery.md) for how fast things go and how
  deadlines behave.
- [Security and limits](security-and-limits.md) before you accept data from
  people you don't know.
