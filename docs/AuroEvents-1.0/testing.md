# Testing

## Running the tests

From the LibAuro folder (the suite also loads AuroThrottle, AuroComm and
AuroCodec):

```text
lua tests/AuroEvents-1.0/run.lua
```

`lua tests/run_all.lua` runs every LibAuro suite.

The suite is written for Lua 5.1 through 5.4 and has been run on Lua 5.4. It
prints failing tests and a summary, and exits with status 1 on failure.

See the [real-client validation checklist](../real-client-validation.md)
before release. The offline suite does not verify behavior in WoW.

`tests/AuroEvents-1.0/harness.lua` simulates several WoW clients with a shared clock and
network; see [AuroComm's testing page](../AuroComm-1.0/testing.md)
for details. Tests run the real AuroThrottle, AuroComm, AuroCodec and AuroEvents on two
peers.

## What is covered

- **Delivery:** published events reach subscribers.
- **Routes:** `OFFICER` and `INSTANCE_CHAT` events reach subscribers with the
  correct channel context.
- **Undefined events:** refused when publishing, ignored when received.
- **Coalescing:** rapid publishes coalesce to the latest value; different keys
  and routes do not.
- **Size:** values that do not fit in one packet are refused.
- **Validators:** rejected values never reach handlers.
- **Malformed input:** undecodable or oversized values are reported as
  `E_MALFORMED`.
- **Receive limits:** senders beyond the burst are dropped until it refills.
- **Handlers:** removal, and one failing handler not stopping the rest.
- **Close:** unsent events are dropped.
- **Slot cap:** unsent events are capped.
- **Lanes:** events are not held up by a large transfer on the same client.
- **Authorization:** comes from the bus owner.
- **Lockdown:** values published during lockdown coalesce into one packet
  afterwards.
- **Bad arguments:** non-table definitions and options return `E_ARGUMENT`.
- **Wrath: Titan Reforged (38002):** publishing, coalescing and receiving,
  against two mock shapes (`C_ChatInfo` without the newer functions, and the
  pre-8.0 globals only).
- **Hardening:** secret values give `E_UNSUPPORTED` and secret names, keys,
  targets and definition fields `E_ARGUMENT`; an upgrade refills the same
  `Bus` table, and existing buses keep working.

## Limits of the offline tests

Client behavior is simulated from reported behavior. Confirm event delivery,
rate limits and lockdown handling between real clients before release.
- **Secret values are mocked** as objects that claim to be strings or numbers
  and raise when used. The mock cannot reproduce how the client treats a
  secret used as a table key or passed to `tonumber`, so the guards for those
  cases are not exercised.
