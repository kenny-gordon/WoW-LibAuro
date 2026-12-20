# AuroThrottle-1.0 documentation

AuroThrottle-1.0 queues addon messages and hands them to the client at
a rate the client accepts. It is the bottom layer of the LibAuro family and
can also be used on its own, in place of ChatThrottleLib.

| Page | What it covers |
|---|---|
| [Getting started](getting-started.md) | Embedding the library and sending your first message |
| [API reference](api.md) | Every public function, its parameters, returns and errors |
| [Bandwidth and fairness](bandwidth-and-fairness.md) | The bandwidth bucket, the per-prefix allowance, priorities, and sharing the budget with other addons |
| [Lockdown and restricted accounts](lockdown-and-restricted-accounts.md) | What happens during chat lockdown and on trial accounts |
| [Error codes](errors.md) | Every failure code and what to do about it |
| [Testing](testing.md) | Running the offline test suite |

## What it does differently

- **Every message is reported exactly once.** Each accepted message gets one
  `onResult` call (sent, failed, cancelled or expired), always on a later
  frame.
- **BULK is never starved.** Priorities take turns 4 : 2 : 1 (ALERT, NORMAL,
  BULK), so bulk traffic gets at least one send in seven while the others are
  busy.
- **Prefixes take turns** within a priority, so one addon cannot crowd out
  another. Order is kept within a prefix and priority.
- **It follows the client's rules:** the per-prefix allowance, chat lockdown,
  throttle results and restricted accounts.
- **It shares one budget with every other addon.** It post-hooks the client's
  send functions and charges other addons' traffic to its own bucket, as
  ChatThrottleLib does, so the two together stay inside the client's limit.

## The family

| Library | Role |
|---|---|
| **AuroThrottle-1.0** | Single packets: pacing, fairness, client rules |
| AuroComm-1.0 | Messages up to 2 MiB, split into packets, with receipts and version checks |
| AuroCodec-1.0 | Serialization and compression with hard decode limits |
| AuroEvents-1.0 | Small, frequent events with coalescing and rate limits |

Each library depends only on LibStub and the family members below it.

## A note on client facts

The per-prefix allowance, the chat lockdown signals and the trial-account
restriction described in these pages are as reported by the community for
current clients (December 2026). Blizzard has not documented all of them, and
the server can change them. The values are named constants at the top of
`AuroThrottle-1.0.lua`.

## Supported clients

LibAuro covers every currently playable official client: interfaces 11509,
16001, 20506, 38002, 50504, 120107 and 120200 (see the [framework
README](../../README.md#supported-clients) for the client names). None has
been tested in game yet; the test suites use mock clients.

**Wrath: Titan Reforged (38002) is unconfirmed and mock-tested only.** Its API
set is not known, so the library uses feature detection and is tested against
two mock shapes: `C_ChatInfo` without the newer functions, and the pre-8.0
globals only. Without `C_ChatInfo.InChatMessagingLockdown` and
`ADDON_RESTRICTION_STATE_CHANGED`, chat lockdown is detected only from an
`AddOnMessageLockdown` (11) send result, so `IsLocked()` stays false until one
occurs. Missing send functions are not hooked, numeric result codes replace
missing enums, and the trial-account restriction does not apply.
