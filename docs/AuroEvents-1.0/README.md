# AuroEvents-1.0 documentation

AuroEvents-1.0 is for small, frequent addon messages: cooldowns,
statuses, ready checks, pings. You declare each event up front, publish Lua
values, and subscribers on other clients receive them. Rapid updates are
coalesced so only the latest value is sent, and incoming traffic is rate
limited, decoded with tight limits and validated before your handlers run.

| Page | What it covers |
|---|---|
| [Getting started](getting-started.md) | Embedding, a bus, defining, publishing and subscribing |
| [API reference](api.md) | Every public function, option and callback |
| [Coalescing and rate limits](coalescing-and-rate-limits.md) | Latest-value-wins, intervals, keys, receive limits, lockdown |
| [Validation and security](validation-and-security.md) | Authorization, decode limits, validators |
| [Error codes](errors.md) | Every failure code and what to do about it |
| [Testing](testing.md) | Running the offline test suite |

It depends on LibStub,
[AuroThrottle](../AuroThrottle-1.0/README.md),
[AuroComm](../AuroComm-1.0/README.md) and
[AuroCodec](../AuroCodec-1.0/README.md).

## When to use it

| You want to send | Use |
|---|---|
| A value that changes often, where only the latest matters | AuroEvents |
| A value of up to about 180 bytes serialized | AuroEvents |
| A large table, a sync snapshot, or anything that must arrive in full | AuroComm with AuroCodec |
| A message whose delivery you must confirm | AuroComm with `receipt` |

Events are fire-and-forget: there is no completion callback, and a value
replaced by a newer one is never sent.

## Supported clients

LibAuro covers every currently playable official client: interfaces 11509,
16001, 20506, 38002, 50504, 120107 and 120200 (see the [framework
README](../../README.md#supported-clients) for the client names). None has
been tested in game yet; the test suites use mock clients.

**Wrath: Titan Reforged (38002) is unconfirmed and mock-tested only.** Its API
set is not known, so the library uses feature detection and is tested against
two mock shapes: `C_ChatInfo` without the newer functions, and the pre-8.0
globals only. It needs nothing beyond what AuroComm and AuroCodec use;
publishing, coalescing and receiving work in both mock shapes.
