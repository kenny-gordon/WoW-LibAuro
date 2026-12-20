# Testing

## Running the tests

From the LibAuro folder:

```text
lua tests/AuroThrottle-1.0/run.lua
```

`lua tests/run_all.lua` runs every LibAuro suite.

The suite is written for Lua 5.1 through 5.4 and needs nothing else. So far
it has been run on Lua 5.4 only. It prints one
line per failing test and a summary, and exits with status 1 if anything
failed.

## How it works

`tests/AuroThrottle-1.0/harness.lua` simulates a WoW client offline:

- **Clock and timers.** A controllable clock, with `GetTime`, `C_Timer.After`
  and frames whose `OnUpdate` and `OnEvent` scripts run as the world steps
  forward.
- **The network.** `C_ChatInfo.SendAddonMessage` delivers to the other
  simulated clients on the next step. It returns `Success`, or whatever a
  test's `nativeResult` function returns.
- **Client state.** The lockdown query, restriction events
  (`world:fire(client, event, ...)`), instance state, trial accounts, build
  number and realm names.
- **Hooks.** `hooksecurefunc` behaves like the client's: the original runs
  first, then the hook.

Each test builds a fresh world, so tests do not affect each other.

## What is covered

- **Callbacks:** asynchronous, exactly once.
- **Arguments:** validation.
- **Bandwidth:** burst and sustained rate.
- **Fairness:** between priorities (BULK not starved) and between prefixes.
- **Per-prefix allowance:** including the whisper exemption inside and outside
  instances.
- **AuroThrottle results:** backoff, retry and the final `E_THROTTLED`.
- **Result codes:** mapping, with the raw value attached.
- **Chat lockdown:** by send result, by event and by query, and `E_LOCKDOWN`
  for a deadline that passes during lockdown.
- **Restricted accounts:** by build number.
- **Cancel, deadlines and queue limits.**
- **Other addons' traffic:** counted once, own sends not counted, chat
  messages counted.
- **Upgrade:** a newer copy keeps the queue and does not install the hooks
  twice.
- **Wrath: Titan Reforged (38002):** loading, sending, foreign-traffic hooks
  and the lockdown result without the lockdown query, event or enums, against
  two mock shapes (`C_ChatInfo` without the newer functions, and the pre-8.0
  globals only).
- **Hardening:** an error in the hook never reaches the other addon's call;
  secret values are refused or charged in full; an upgrade refills the same
  `limits` table.

## Limits of the offline tests

- **Lua 5.4 vs 5.1.** Lua 5.4 allows things WoW's Lua 5.1 does not, such as
  yielding across `pcall`. Code that relies on them would pass here and fail in
  game.
- **Client behavior is simulated** from the reported behavior described in
  these docs, not observed. Confirm in game before relying on it, especially
  the allowance and lockdown handling.
- **Secret values are mocked** as objects that claim to be strings or numbers
  and raise when used. The mock cannot reproduce how the client treats a
  secret used as a table key or passed to `tonumber`, so the guards for those
  cases are not exercised.
