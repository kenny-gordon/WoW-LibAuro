# AuroCodec-1.0 documentation

AuroCodec-1.0 turns Lua values into compact strings and back. It has
three stages, which you can use together or on their own:

1. **Serialize:** Lua values (tables, strings, numbers, booleans) become a
   binary string, and back.
2. **Compress:** a string is compressed (LZ77 with Huffman coding, like Deflate), and back.
3. **Encode:** binary text becomes text that is safe for an addon channel or
   for copy and paste, and back.

Every decoder enforces hard limits on size, nesting and item count, so data
from another player or an import string cannot freeze or exhaust the client.
Large values can be processed across several frames.

| Page | What it covers |
|---|---|
| [Getting started](getting-started.md) | Embedding and the common recipes |
| [API reference](api.md) | Every public function, option and return value |
| [Security and decode limits](security-and-limits.md) | What the limits protect against and how to choose them |
| [Serialization format](serialization-format.md) | Supported values, what survives a round trip, the byte layout |
| [Compression](compression.md) | The LZ77 format, compression ratios, decompression bombs |
| [Native fast path](native.md) | Using the client's `C_EncodingUtil` and its trade-offs |
| [Error codes](errors.md) | Every failure code and what to do about it |
| [Testing](../testing.md) | Running the tests (shared by all libraries) |

AuroCodec depends only on LibStub. It has no frame and uses no time when idle.

## Where it fits

- **With [AuroComm](../AuroComm-1.0/README.md):**
  use `Pack` and `Unpack`. AuroComm carries any bytes, so channel encoding is
  not needed.
- **With [AuroEvents](../AuroEvents-1.0/README.md):**
  AuroEvents serializes values itself; you don't call AuroCodec.
- **For import and export strings:** `Pack` then `EncodePrintable`.
- **For other comm libraries or raw `SendAddonMessage`:** `Pack` then
  `EncodeChannel`.

## Supported clients

The [main README](../../README.md#supported-clients) lists the clients. None has been tested in game yet; the tests use mock clients.

**Wrath: Titan Reforged (38002) is unconfirmed and mock-tested only.** Its API
set is not known, so the library uses feature detection and is tested against
two mock shapes: `C_ChatInfo` without the newer functions, and the pre-8.0
globals only. The Lua path works everywhere. If `C_EncodingUtil` is missing,
the native path returns `E_UNAVAILABLE`.
