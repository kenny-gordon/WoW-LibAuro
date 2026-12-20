# API reference

```lua
local AuroComm = LibStub("AuroComm-1.0")
```

All functions are methods: call them with `:`. Failures are tables with
`code`, `message`, `retryable` and sometimes `nativeResult`; see
[Error codes](errors.md).

---

## AuroComm:Register(prefix, options)

Creates an endpoint and registers `prefix` with the client.

| Parameter | Type | Description |
|---|---|---|
| `prefix` | string | 1-16 letters, digits or underscores. One endpoint per prefix. |
| `options` | table | See below. |

| Option | Type | Required | Description |
|---|---|---|---|
| `protocol` | integer | yes | Your data-format version, 1-9999. Peers must match. |
| `authorize` | function | yes | `authorize(peer, context)` returns true to allow. See [Callbacks](#callbacks). |
| `onMessage` | function | yes | `onMessage(message, context)` for each verified message. |
| `onError` | function | yes | `onError(failure, context)` for incoming problems and outgoing ones without their own handler. |
| `maxMessageBytes` | integer | no | Largest message accepted, in either direction: 1 to 2097152. Default 262144. |
| `version` | table | no | Enables the version service: `{release = "major.minor.patch", build = integer, onVersion = function}`. Each part of `release` is at most 9999; `build` is 0-999999. |

**Returns** an endpoint, or `nil, failure`: `E_ARGUMENT`, `E_REGISTERED`
(prefix already has an endpoint), or `E_UNAVAILABLE` (the client refused the
prefix).

---

## AuroComm:RegisterComm(prefix, options)

A minimal AceComm-inspired registration helper. This is not a drop-in
AceComm API: callbacks use LibAuro message/context objects, and protocol and
error handling remain explicit.

| Option | Type | Required | Description |
|---|---|---|---|
| `onMessage` | function | yes | `onMessage(message, context)`, as for `Register`. |
| `onError` | function | yes | `onError(failure, context)`, as for `Register`. |
| `authorize` | function | no | `authorize(peer, context)` returns true to allow. Defaults to allowing every peer. |
| `protocol` | integer | no | Data-format version, 1-9999. Defaults to 1. |
| `maxMessageBytes` | integer | no | Same limit as `Register`. |
| `version` | table | no | Same version service as `Register`. |

It returns the same endpoint as `Register`. Because authorization defaults to
allow-all, provide `authorize` when incoming peers need to be restricted.

---

## AuroComm:SendCommMessage(prefix, messageType, payload, distribution, target, options)

Looks up an endpoint registered by `Register` or `RegisterComm`, then delegates
to `endpoint:Send`. `distribution` is one of `WHISPER`, `GUILD`, `OFFICER`,
`PARTY`, `RAID`, `INSTANCE_CHAT` or `GROUP` (see below). `target` is required
for `WHISPER` and must be omitted for the others. The options and callbacks are
the same as `endpoint:Send`, including its required `onComplete`.

**Returns** a request ID, or `nil, failure`. Returns `E_NOT_FOUND` when the
prefix has no open endpoint.

---

## AuroComm:GroupChannel()

Returns the group channel to use now: `"INSTANCE_CHAT"` in an instance group
(dungeon finder, battleground), else `"RAID"`, else `"PARTY"`, or `nil` when
the player isn't in a group.

A route of `{channel = "GROUP"}` (or the `GROUP` distribution) uses this when
the message is sent. Outside a group, `Send` and `CheckVersions` return
`E_ARGUMENT` with the message "Not in a group."

---

## endpoint:Send(messageType, payload, route, options)

Queues a message.

| Parameter | Type | Description |
|---|---|---|
| `messageType` | string | 1-16 letters, digits or underscores. Delivered as `message.type`. |
| `payload` | string | Any bytes, up to the endpoint's `maxMessageBytes`. |
| `route` | table | `{channel = "WHISPER", target = "Name-Realm"}`, or `{channel = "GUILD"}`, `"OFFICER"`, `"PARTY"`, `"RAID"`, `"INSTANCE_CHAT"` or `"GROUP"` without a target. `GROUP` sends to the group you are in now; see `GroupChannel`. |
| `options` | table | See below. |

| Option | Type | Default | Description |
|---|---|---|---|
| `onComplete` | function | required | `onComplete(result, context)`; `result.delivery` is `"sent"` or `"received"`. |
| `onError` | function | endpoint's | `onError(failure, context)`. |
| `onProgress` | function | none | `onProgress({sent = bytes, total = bytes}, context)` after each packet. |
| `receipt` | boolean | false | Whispers only. Complete as `"received"` once the peer reassembled and verified it. |
| `deadline` | number | none | A future `GetTime()` value. See [Delivery](delivery.md#deadlines). |
| `canSend` | function | none | `canSend(context)` is called before every packet; return false to stop (`E_CANCELLED`). |
| `priority` | string | NORMAL or BULK | `ALERT`, `NORMAL` or `BULK`. Defaults to NORMAL for single-packet messages and BULK for larger ones. |
| `single` | boolean | false | Refuse with `E_OVERSIZE` unless the message fits in one packet. |

**Returns** a request ID (string), or `nil, failure`.

**Immediate failures:** `E_CLOSED`, `E_ARGUMENT`, `E_OVERSIZE`,
`E_UNAVAILABLE` (restricted account), `E_QUEUE_FULL` (retryable),
`E_DEADLINE`.

**Later failures:** `E_CANCELLED`, `E_AUTHORIZATION`, `E_TIMEOUT`,
`E_LOCKDOWN`, `E_DEADLINE`, and the AuroThrottle's `E_NATIVE_SEND`, `E_OFFLINE`,
`E_THROTTLED`, `E_ARGUMENT`, `E_UNAVAILABLE`.

```lua
local id = endpoint:Send("snapshot", data, {channel = "WHISPER", target = name}, {
    receipt = true,
    deadline = GetTime() + 120,
    canSend = function() return SharingEnabled() and IsFriend(name) end,
    onProgress = function(p) bar:SetValue(p.sent / p.total) end,
    onComplete = function(result) print("delivered:", result.delivery) end,
    onError = function(failure) print("failed:", failure.code) end,
})
```

---

## endpoint:FitsSinglePacket(messageType, payload)

**Returns** `true` if a message of this type and payload is certain to travel
as one packet, whatever request ID it is given. Single packets use the express
lane and arrive fastest. AuroEvents uses this to refuse oversized
events up front.

---

## endpoint:CheckVersions(route, options)

Asks peers for their version. Requires the `version` option at registration.

| Option | Type | Description |
|---|---|---|
| `onComplete` | function, required | `onComplete({reports = n}, context)` after the collection window. |
| `onError` | function | Falls back to the endpoint's. |
| `canSend` | function | Checked before the query is sent. |
| `deadline` | number | A future `GetTime()` value. |

Peers reply by whisper. Each peer is counted once, and replies arriving within
15 seconds of sending go to `onVersion`. For a whisper route, only replies from
that player count.

**Returns** a request ID, or `nil, failure`: `E_CLOSED`, `E_ARGUMENT` (also
when the version service is off), `E_UNAVAILABLE`, `E_QUEUE_FULL`.

---

## endpoint:Cancel(id)

Stops a send or version query. Packets still waiting in the throttle are
withdrawn; packets already handed to the client may still arrive. The
request's `onError` is called with `E_CANCELLED`.

**Returns** `true`, or `nil, failure` with `E_NOT_FOUND`.

---

## endpoint:Close()

Cancels the endpoint's requests, withdraws its queued replies, drops its
partial incoming transfers, and frees the prefix for a new `Register`. The
prefix stays registered with the client.

**Returns** `true`, or `nil, failure` with `E_CLOSED`.

---

## Callbacks

All callbacks run on a later frame, never inside the call that caused them.
An error inside a callback goes to the client's error handler and does not
stop other callbacks.

### authorize(peer, context)

Return true to allow. Called:

- for every incoming packet (`context.direction == "incoming"`, `context.messageType` is the message type, or `"versionQuery"`, `"versionReply"` or `"receipt"`);
- again after a message is reassembled, before `onMessage`;
- before each outgoing receipt and version reply (`context.direction == "outgoing"`).

It is called often, so keep it cheap. An error inside it counts as "deny".

### onMessage(message, context)

`message.type` and `message.payload` are strings. `context.phase` is
`"received"`.

### onVersion(report, context)

| Field | Description |
|---|---|
| `release` | The peer's release string |
| `build` | The peer's build number |
| `comparison` | -1, 0 or 1: the peer's version relative to yours |
| `protocol` | The peer's application protocol |
| `compatible` | `protocol` equals yours |

These are unverified claims made by the peer.

### The context table

| Field | Description |
|---|---|
| `prefix` | The endpoint's prefix |
| `peer` | The other player (`Name-Realm` for incoming traffic; your target for outgoing) |
| `channel` | `WHISPER`, `GUILD`, `OFFICER`, `PARTY`, `RAID` or `INSTANCE_CHAT` |
| `direction` | `"incoming"` or `"outgoing"` |
| `requestID` | The request or transfer ID |
| `phase` | `"authorize"`, `"sending"`, `"received"`, `"version"` or `"terminal"` |
| `messageType` | The message type, where known |

---

## AuroComm.limits

Read-only: `packet` (255), `maxMessage` (2097152), `defaultMessage`
(262144), `maxTotal` (4194304), `maxQueue` (64), `pacing` (0.25),
`timeout` (120). A newer copy of the library refills the same table, as it
does `AuroComm.Endpoint`, the method table of every endpoint.

## Internal functions

`AuroComm:_Tick()` and `AuroComm:_Receive(...)` are driven by the library's
frame. Do not call them, and do not modify `AuroComm.state` or
`AuroComm.endpoints`.
