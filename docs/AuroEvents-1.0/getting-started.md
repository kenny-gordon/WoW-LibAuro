# Getting started

## Embedding

Embed LibStub and the four LibAuro libraries, in this order:

```text
## In your .toc
Libs\LibAuro\LibStub\LibStub.lua
Libs\LibAuro\AuroThrottle-1.0\AuroThrottle-1.0.xml
Libs\LibAuro\AuroComm-1.0\AuroComm-1.0.xml
Libs\LibAuro\AuroCodec-1.0\AuroCodec-1.0.xml
Libs\LibAuro\AuroEvents-1.0\AuroEvents-1.0.xml
```

Loading AuroEvents without the other three raises an error at load time.

## Creating a bus

A bus is your addon's event channel on one prefix. It registers a
AuroComm endpoint for that prefix, so do not register the same
prefix with AuroComm yourself.

```lua
local AuroEvents = LibStub("AuroEvents-1.0")

local bus = assert(AuroEvents:Register("MyAddonEv", {
    protocol = 1,
    authorize = function(peer, context)
        return UnitInParty(Ambiguate(peer, "none")) -- only group members
    end,
    onError = function(failure, context)
        Debug(failure.code, failure.message, context.event)
    end,
}))
```

## Defining events

Both sides must define an event before they can send or receive it.

```lua
bus:Define("cooldown", {
    interval = 1,  -- send at most once per second per key and route
    validate = function(value)
        return type(value) == "table" and type(value.spell) == "number"
            and type(value.remaining) == "number" and value.remaining >= 0
    end,
})
```

## Subscribing

```lua
local token = bus:On("cooldown", function(value, context)
    UpdateCooldownBar(context.peer, value.spell, value.remaining)
end)

-- later
bus:Off(token)
```

Handlers receive only values that passed decoding, rate limits,
`authorize` and `validate`.

## Publishing

```lua
bus:Publish("cooldown", {spell = 31884, remaining = 120}, {channel = "RAID"},
    {key = 31884})
```

- **`key`** keeps different values apart: each spell above has its own
  pending slot, so a burst of updates for one spell does not replace another
  spell's update.
- **Within the interval,** publishing the same event, key and route again
  replaces the pending value, and `Publish` returns `true, "coalesced"`.
- **The value is serialized immediately,** so you can reuse or change your
  table straight after `Publish`.

## Rules of thumb

- **Keep values small.** About 180 bytes serialized at most. Larger values are
  refused with `E_OVERSIZE`; send those with AuroComm.
- **Always set `validate`.** The value comes from another player.
- **Unknown events are ignored.** You can add new events in a later version
  without breaking older clients. Bump `protocol` only when existing events
  change meaning.

## Next steps

- [Coalescing and rate limits](coalescing-and-rate-limits.md) to pick
  intervals.
- [Validation and security](validation-and-security.md).
