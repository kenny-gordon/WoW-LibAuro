# Testing

## Running the tests

From the LibAuro folder (the suite also loads AuroThrottle):

```text
lua tests/AuroComm-1.0/run.lua
```

`lua tests/run_all.lua` runs every LibAuro suite.

The suite is written for Lua 5.1 through 5.4 and has been run on Lua 5.4. It
prints failing tests and a summary, and exits with status 1 on failure.

See the [real-client validation checklist](../real-client-validation.md)
before release. The offline suite does not verify behavior in WoW.

## How it works

`tests/AuroComm-1.0/harness.lua` simulates several WoW clients in one process:

- **A shared clock and timers,** with frames whose scripts run as the world
  steps forward.
- **A network.** `C_ChatInfo.SendAddonMessage` delivers packets to the other
  clients on the next step: whispers to the target only, group channels to
  everyone else.
- **Normalized realms.** Senders arrive as `Name-Realm` when a realm is set,
  like the real client.
- **Client state:** lockdown, restriction events, instance state, trial
  accounts and the build number.
- **Injected packets.** `world:inject(client, prefix, text, channel, sender)`
  delivers hand-made packets for the malformed-input tests.

Most tests use two peers, Alice and Bob, running the real AuroThrottle and
AuroComm.

## What is covered

- **Callbacks:** order, exactly one terminal callback, and errors inside
  callbacks.
- **Round trips:** binary payloads (all 256 byte values, `|`, escape bytes),
  receipts, and payload efficiency.
- **Routes:** `OFFICER` and `INSTANCE_CHAT` sends and receives, including
  rejection of a target on group channels.
- **Compatibility helpers:** `RegisterComm`/`SendCommMessage`, LibAuro callback
  objects, default allow-all authorization and explicit denial.
- **Authorization:** unauthorized senders, own echoes, revoking permission
  during verification.
- **Duplicates:** protection against packets delivered twice.
- **Cancelling:** including withdrawing a packet still in the throttle.
- **Failures:** client send failures and size limits.
- **Deadlines:** checked up front, during the transfer, and against the group
  allowance (also for whispers inside instances).
- **`canSend`:** revoking it stops the transfer.
- **Version checks.**
- **Malformed input:** conflicting, gapped and oversized fragments, impossible
  fragment indexes, and every strict-format rule, each with valid checksums so
  only the targeted rule can reject it.
- **Receive limits:** per-sender limits, and one report per rejected transfer.
- **Lanes:** the express lane overtaking bulk, endpoints taking turns, and the
  express in-flight cap.
- **Close:** withdrawing queued and in-flight replies.
- **Incremental verification** of large payloads.
- **Hyphenated realms:** receipts, echoes, version replies, and display-form
  targets.
- **Chat lockdown:** frozen timers and `E_LOCKDOWN`.
- **Restricted accounts.**
- **The idle frame:** it stops when idle and wakes for work.
- **Upgrade** during an active transfer.
- **Wrath: Titan Reforged (38002):** registration, a whisper with receipt and
  a group send, against two mock shapes (`C_ChatInfo` without the newer
  functions, and the pre-8.0 globals only).
- **Hardening:** secret values in every public argument are refused with
  `E_ARGUMENT`; an upgrade refills the same `limits` and `Endpoint` tables,
  and existing endpoints keep working.

## Limits of the offline tests

- **Lua 5.4 vs 5.1.** The suite runs on Lua 5.4, which is more permissive than
  WoW's Lua 5.1.
- **Client behavior is simulated** from reported behavior, not observed.
  Confirm transfers, receipts and lockdown handling between real clients
  before release.
- **Secret values are mocked** as objects that claim to be strings or numbers
  and raise when used. The mock cannot reproduce how the client treats a
  secret used as a table key or passed to `tonumber`, so the guards for those
  cases are not exercised.
