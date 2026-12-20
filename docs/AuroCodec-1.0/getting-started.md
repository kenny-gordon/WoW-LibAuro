# Getting started

## Embedding

```text
## In your .toc
Libs\LibAuro\LibStub\LibStub.lua
Libs\LibAuro\AuroCodec-1.0\AuroCodec-1.0.xml
```

```lua
local AuroCodec = LibStub("AuroCodec-1.0")
```

## Conventions

- **Failures are returned, not raised.** Functions return `nil, failure`,
  where `failure` has `code`, `message` and `retryable`.
- **Decoders return two values on success.** `Deserialize` and `Unpack` return
  `true, value`, because a decoded value can be `nil` or `false`. Always test
  the first return value, not the value itself.

```lua
local ok, value = AuroCodec:Unpack(data)
if not ok then
    print("rejected:", value.code)  -- value is the failure table here
    return
end
```

## Recipe: sending a table with AuroComm

```lua
local packed, failure = AuroCodec:Pack(snapshot, {deterministic = true})
if not packed then return print(failure.message) end
endpoint:Send("snapshot", packed, route, {onComplete = function() end})

-- In onMessage. Set maxBytes to the largest value you expect, not the default.
local ok, value = AuroCodec:Unpack(message.payload, {maxBytes = 262144, maxDepth = 8})
if ok then ApplySnapshot(value) end
```

## Recipe: export and import strings

```lua
-- Export: compact, and safe to paste into chat, edit boxes and websites.
local text = AuroCodec:EncodePrintable(assert(AuroCodec:Pack(profile)))

-- Import: every stage checks its input.
local packed, failure = AuroCodec:DecodePrintable(userInput:gsub("%s", ""))
if not packed then return ShowError("Not a valid import string.") end
local ok, value = AuroCodec:Unpack(packed, {maxBytes = 1048576})
if not ok then return ShowError(value.message) end
if not IsValidProfile(value) then return ShowError("Not a profile.") end
```

AuroCodec checks the structure of the data, not its meaning. Always validate
decoded values before you use them: the right types, known keys, and sensible
ranges.

## Recipe: other comm libraries

If the transport cannot carry NUL bytes (raw `SendAddonMessage`, AceComm),
encode the packed data first:

```lua
local text = AuroCodec:EncodeChannel(assert(AuroCodec:Pack(data)))
-- ...send text...
local packed = AuroCodec:DecodeChannel(received)
local ok, value = packed and AuroCodec:Unpack(packed, {maxBytes = 65536})
```

Channel encoding adds about 1% to typical compressed data; printable
encoding adds 33%.

## Recipe: large values without a frame spike

```lua
local handle = AuroCodec:PackAsync(hugeTable, {deterministic = true}, function(packed, failure)
    if not packed then return print(failure.code) end
    Save(packed)
end)

AuroCodec:UnpackAsync(data, {maxBytes = 4194304}, function(ok, value)
    if ok then Apply(value) else print(value.code) end
end)
```

The callback always runs on a later frame. `AuroCodec:CancelAsync(handle)` stops
a job, and its callback is then never called.

## Next steps

- [Security and decode limits](security-and-limits.md) before decoding data
  from other players.
- [Serialization format](serialization-format.md) for what survives a round
  trip.
