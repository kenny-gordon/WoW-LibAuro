# Validation and security

Every event comes from another player's client, which may be modified. An
incoming event passes these checks in order, and your handlers run only if all
of them pass:

| Step | Check | On failure |
|---|---|---|
| 1 | AuroComm: packet format, per-sender packet rate, your `authorize` | dropped silently |
| 2 | AuroComm: protocol matches yours | `E_PROTOCOL` to `onError` |
| 3 | The event is defined on your side | dropped silently |
| 4 | The sender has a token for this event (when `interval` > 0) | dropped silently |
| 5 | Decoding within one packet, `maxDepth` and `maxItems` | `E_MALFORMED` to `onError` |
| 6 | Your `validate` | `E_REJECTED` to `onError` |
| 7 | Your handlers, one by one | errors go to the client's error handler |

## Authorization

`authorize(peer, context)` is passed to AuroComm and called for every
incoming packet, before anything is decoded. Typical rules: the sender is in
your group, guild or friend list, and the user has enabled the feature. Keep
it cheap; it runs often.

For outgoing events, `canSend` on `Publish` is checked just before the value
is sent, which may be up to `interval` seconds later.

## Decode limits

Event values are decoded with AuroCodec, with limits sized for a single
packet:

- input at most 255 bytes;
- nesting at most `maxDepth` (default 8, at most 32);
- at most `maxItems` table entries (default 256, at most 4096).

Malformed or over-limit values never reach `validate`. See
[AuroCodec's security page](../AuroCodec-1.0/security-and-limits.md)
for what decoding guarantees.

## Writing validators

A validator receives the decoded value and the context, and returns true to
accept it. Check everything your handler relies on:

```lua
bus:Define("status", {
    interval = 1,
    validate = function(value, context)
        if type(value) ~= "table" then return false end
        if type(value.hp) ~= "number" or value.hp ~= value.hp then return false end  -- rejects NaN
        if value.hp < 0 or value.hp > 100 then return false end
        if value.note ~= nil and (type(value.note) ~= "string" or #value.note > 40) then return false end
        return true
    end,
})
```

Watch for:

- **NaN and infinities** (`value ~= value`, `math.abs(value) == math.huge`);
- **unexpected types** for every field you read;
- **unbounded strings** that you display or store;
- **extra keys:** ignore them rather than iterating blindly.

If `validate` raises an error, the event is dropped and the error goes to the
client's error handler; it is not reported as `E_REJECTED`.

## Identity

`context.peer` is the name the client reports for the sender. It cannot be
spoofed through the addon channel, but the content of the value can say
anything. Never trust a player name or other identity carried inside the
value; use `context.peer`.

## Handlers

Handlers run on a later frame than the packet's arrival, in the order they
were registered. One handler raising an error does not stop the others. All
handlers for an event receive the same decoded table, so do not modify it;
copy it first if you need to. Handlers added or removed while an event is
being delivered take effect from the next event.
