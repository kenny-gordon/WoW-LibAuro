# AuroComm-1.0 documentation

AuroComm-1.0 sends messages of up to 2 MiB between players: to a
whisper target or to guild, officer, party, raid or instance chat. It splits them into packets,
reassembles and verifies them on the other side, and can confirm delivery. On
the receiving side every resource has a hard limit, so another player cannot
make your addon buffer, hash or report without bound.

| Page | What it covers |
|---|---|
| [Getting started](getting-started.md) | Embedding, registering an endpoint, a first send and receive |
| [API reference](api.md) | Every public function, option, callback and context field |
| [Delivery and lifecycle](delivery.md) | Lanes, callbacks, receipts, cancelling, throughput and deadlines |
| [Lockdown and restricted accounts](lockdown-and-restricted-accounts.md) | Chat lockdown, frozen timers, trial accounts |
| [Security and limits](security-and-limits.md) | Authorization, receive limits, what the checksum does and does not do |
| [Wire format](wire-format.md) | The W1 packet format, for interoperability and debugging |
| [Error codes](errors.md) | Every failure code and what to do about it |
| [Testing](testing.md) | Running the offline test suite |

It depends on LibStub and
[AuroThrottle-1.0](../AuroThrottle-1.0/README.md). For
small, frequent events, use
[AuroEvents-1.0](../AuroEvents-1.0/README.md), which
builds on this library. To send Lua tables, serialize them first with
[AuroCodec-1.0](../AuroCodec-1.0/README.md).

For callers migrating from AceComm-style method names, the API reference
documents the minimal `RegisterComm` and `SendCommMessage` helpers. They use
LibAuro callbacks and are not a drop-in AceComm replacement.

## What it does not do

- **Share data or store it.** It never shares anything you did not send, and
  never touches saved variables.
- **Authenticate peers.** It decides nothing about trust; your `authorize`
  callback does.
- **Merge or apply data.** Received bytes go to your `onMessage`, and what
  happens next is up to you.

It was previously developed as LibEverComm-1.0. Its W1 wire format does not
interoperate with LibEverComm's E2.

## Supported clients

LibAuro covers every currently playable official client: interfaces 11509,
16001, 20506, 38002, 50504, 120107 and 120200 (see the [framework
README](../../README.md#supported-clients) for the client names). None has
been tested in game yet; the test suites use mock clients.

**Wrath: Titan Reforged (38002) is unconfirmed and mock-tested only.** Its API
set is not known, so the library uses feature detection and is tested against
two mock shapes: `C_ChatInfo` without the newer functions, and the pre-8.0
globals only. Prefixes are registered with
`C_ChatInfo.RegisterAddonMessagePrefix` or, failing that, the global
`RegisterAddonMessagePrefix`. `Register` succeeds only when the client
confirms the prefix: `true`, `Success`, or `DuplicatePrefix` when the prefix
is already registered; anything else returns `E_UNAVAILABLE`. Lockdown handling depends on AuroThrottle's
detection, which on this client relies on send results alone.
