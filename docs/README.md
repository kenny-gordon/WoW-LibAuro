# LibAuro documentation

Each library has its own folder of guides. Start with the library's index page.
[Testing](testing.md) covers the offline tests for all libraries. They don't
verify behavior in WoW; the [real-client validation checklist](real-client-validation.md) does.

| Library | Start here | Use it for |
| --- | --- | --- |
| AuroThrottle-1.0 | [Index](AuroThrottle-1.0/README.md) | Sending addon messages without hitting the client's rate limits or losing them to lockdown |
| AuroComm-1.0 | [Index](AuroComm-1.0/README.md) | Messages larger than one packet, peer authorization, delivery reports, version checks |
| AuroCodec-1.0 | [Index](AuroCodec-1.0/README.md) | Turning Lua values into compact strings and back, safely |
| AuroEvents-1.0 | [Index](AuroEvents-1.0/README.md) | Broadcasting small, frequent state to your group |
| AuroClient-1.0 | [Index](AuroClient-1.0/README.md) | Code that runs on every client: detection, secret values, auras, lockdown checks |

## Which libraries do I need?

- **Sharing data with other players:** AuroComm (which needs AuroThrottle). Add AuroCodec to send Lua tables instead of strings.
- **Broadcasting frequent small updates,** such as cooldowns or ready states: AuroEvents. It needs AuroThrottle, AuroComm and AuroCodec.
- **Sending your own raw addon messages,** with lockdown and rate limits handled: AuroThrottle alone.
- **Saving or exporting data** as a compact string, such as an import/export code: AuroCodec alone.
- **Supporting several clients,** or handling Midnight's secret values: AuroClient. It works alone and with any of the others.

## How the libraries fit together

```text
AuroEvents ──> AuroComm ──> AuroThrottle ──> client addon message API
     │
     └──────> AuroCodec

AuroClient    (independent)
```

Each library is a separate LibStub library with its own version, so an addon can embed only what it uses. See the [main README](../README.md) for embedding and load order.

## How errors are reported

The libraries follow two rules, chosen to fit what each one does:

- **AuroThrottle, AuroComm, AuroCodec and AuroEvents** never raise an error for a bad call. A call that can't go ahead returns `nil` plus a failure table with an error `code` (such as `E_ARGUMENT`), and failures that happen later, such as a timed-out send, reach your `onResult` or `onError` callback (in AuroCodec, the callback you pass to `PackAsync` or `UnpackAsync`, as `callback(nil, failure)`). Sending can fail at runtime for reasons outside your control, so your code should check every result. Each library's `errors.md` lists its codes.
- **AuroClient** returns a safe fallback (`nil`, `false` or `0`) when the client lacks an API or the input can't be used, such as a secret value. It raises an error only for a programming mistake that a fallback would hide: `Aura.ForEach` without a callback.

In the four messaging libraries, errors raised inside your callbacks are caught and reported through WoW's error handler, so one addon's bug doesn't stop the library working for other addons. AuroClient's `Aura.ForEach` runs your callback directly, inside your own call, so its errors reach you unchanged.
