# Testing

## Running the tests

From the LibAuro folder:

```text
lua tests/AuroCodec-1.0/run.lua
```

`lua tests/run_all.lua` runs every LibAuro suite.

The suite is written for Lua 5.1 through 5.4 and has been run on Lua 5.4. It
loads no other LibAuro library. It prints failing tests and a summary, and
exits with status 1 on failure.

`tests/AuroCodec-1.0/harness.lua` provides a simulated client with a frame clock for the
async functions. The native tests install a stand-in for `C_EncodingUtil`
that checks the wiring, not CBOR itself.

## What is covered

- **Round trips:** every supported value type, including `-0`, NaN, infinities,
  integer boundaries and NUL bytes; randomly generated doubles keep every bit.
- **String references:** repeated strings are stored once.
- **Unsupported values and limits:** each one reported with the right code.
- **Strict decoding:** non-canonical encodings are rejected, and corrupted
  serializations fail without raising.
- **Deterministic output:** independent of insertion order.
- **Compression:** round trips, and repetitive data shrinks.
- **Decompression bombs:** rejected before any work is done; crafted streams
  (bad distances, overlong literals, trailing data) rejected quickly.
- **Channel and printable encodings:** lossless and strict.
- **`Pack` and `Unpack`:** limits enforced across both stages.
- **Async work:** spread across frames, same result as the synchronous
  functions; failures, cancellation and the job limit.
- **Native path:** opt-in on both ends; input and output size checks against a
  small input that expands to a large output.
- **Wrath: Titan Reforged (38002):** the Lua path, async work, and
  `E_UNAVAILABLE` from the native path, against two mock shapes (`C_ChatInfo`
  without the newer functions, and the pre-8.0 globals only).
- **Hardening:** secret values and keys give `E_UNSUPPORTED`, secret input
  strings and limits `E_ARGUMENT`; an upgrade refills the same `limits` table.

## Limits of the offline tests

- **Yields on Lua 5.4 vs 5.1.** Lua 5.4 can yield across `pcall` and C
  functions; WoW's Lua 5.1 cannot. The async code only yields from plain Lua
  loops, but the tests cannot catch a change that breaks this. Run the async
  functions in the game after modifying them.
- **The native path uses a mock** of `C_EncodingUtil`. Confirm it on real
  clients.
- **Secret values are mocked** as objects that claim to be strings or numbers
  and raise when used. The mock cannot reproduce how the client treats a
  secret used as a table key or passed to `tonumber`, so the guards for those
  cases are not exercised.
