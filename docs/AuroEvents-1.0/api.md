# API reference

```lua
local AuroEvents = LibStub("AuroEvents-1.0")
```

All functions are methods: call them with `:`. Failures are returned as
`nil, failure`, where `failure` is `{code, message, retryable}`; see
[Error codes](errors.md).

---

## AuroEvents:Register(prefix, options)

Creates a bus and registers a AuroComm endpoint for `prefix`, with
a message size of one packet.

| Option | Type | Required | Description |
|---|---|---|---|
| `protocol` | integer 1-9999 | yes | Your event-format version. Peers must match. |
| `authorize` | function | yes | `authorize(peer, context)` returns true to allow. Passed to AuroComm, so it is called for every incoming packet. |
| `onError` | function | yes | `onError(failure, context)`: incoming problems and send failures. |
| `version` | table | no | Enables `CheckVersions`; same as AuroComm's `version` option. |

**Returns** a bus, or `nil, failure`: `E_ARGUMENT`, or AuroComm's
`E_REGISTERED` and `E_UNAVAILABLE`.

---

## bus:Define(event, definition)

Declares an event. Calling it again for the same event replaces the
definition; subscribers are kept.

| Parameter | Type | Description |
|---|---|---|
| `event` | string | 1-16 letters, digits or underscores |
| `definition` | table or nil | See below |

| Field | Type | Default | Description |
|---|---|---|---|
| `interval` | number 0-3600 | 0 | Minimum seconds between sends for one event, key and route. Also enables receive limiting when above 0. |
| `burst` | integer 1-64 | 8 | Receive limit: how many of this event one sender may deliver at once. Refills at two per `interval`. |
| `maxDepth` | integer 1-32 | 8 | Table nesting allowed, when publishing and when decoding |
| `maxItems` | integer 1-4096 | 256 | Total table entries accepted when decoding |
| `validate` | function | none | `validate(value, context)` returns true to accept |

**Returns** `true`, or `nil, failure`: `E_CLOSED`, `E_ARGUMENT`.

---

## bus:On(event, handler)

Subscribes `handler(value, context)` to a defined event. At most 64 handlers
per event.

**Returns** a token, or `nil, failure`: `E_CLOSED`, `E_ARGUMENT` (event not
defined), `E_QUEUE_FULL`.

## bus:Off(token)

**Returns** `true`, or `nil, failure` with `E_NOT_FOUND`.

---

## bus:Publish(event, value, route, options)

Serializes `value` and queues it for sending.

| Parameter | Type | Description |
|---|---|---|
| `event` | string | A defined event |
| `value` | any serializable value | See [AuroCodec's supported values](../AuroCodec-1.0/serialization-format.md) |
| `route` | table | `{channel = "WHISPER", target = "Name-Realm"}`, or `{channel = "GUILD"}`, `"OFFICER"`, `"PARTY"`, `"RAID"`, `"INSTANCE_CHAT"` or `"GROUP"` (the group you are in when the value is sent; `E_ARGUMENT` outside a group) |
| `options` | table or nil | See below |

| Option | Type | Description |
|---|---|---|
| `key` | string or number | Separates pending values within one event (for example, one per spell) |
| `priority` | `"ALERT"`, `"NORMAL"`, `"BULK"` | AuroThrottle priority. Default `NORMAL`. |
| `canSend` | function | `canSend(context)` is checked just before sending; return false to drop the value |

A value whose event, key and route already have a pending value replaces it.
The replacement also takes the new `priority` and `canSend`.

**Returns** `true` (queued), `true, "coalesced"` (replaced a pending value),
or `nil, failure`:

- `E_CLOSED`, `E_ARGUMENT`;
- `E_UNSUPPORTED` or `E_LIMIT` (the value cannot be serialized);
- `E_OVERSIZE` (it does not fit in one packet);
- `E_QUEUE_FULL` (retryable; 256 values pending on this bus).

Problems after this point go to the bus's `onError`; see
[Error codes](errors.md).

---

## bus:CheckVersions(route, options)

Same as AuroComm's `endpoint:CheckVersions`. Requires the
`version` option at registration.

---

## bus:Close()

Drops all pending values, closes the AuroComm endpoint, and frees the prefix.
Pending values are not sent.

**Returns** `true`, or `nil, failure` with `E_CLOSED`.

---

## The context table

Handlers, validators and `onError` receive AuroComm's context (`prefix`,
`peer`, `channel`, `direction`, `requestID`, `phase`, `messageType`; see
[AuroComm's API](../AuroComm-1.0/api.md#the-context-table))
with one addition:

| Field | Description |
|---|---|
| `event` | The event name |

For a send failure reported by AuroEvents itself, the context has `prefix`,
`direction = "outgoing"`, `event`, `channel`, `peer` (whisper target) and
`phase = "sending"`.

## Internal functions

`AuroEvents:_Tick()` and `bus:Deliver(...)` are driven by the library and the
transport. Do not call them, and do not modify `AuroEvents.state`.
