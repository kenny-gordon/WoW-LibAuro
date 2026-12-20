# Native fast path

Supported clients are reported to offer `C_EncodingUtil` (unconfirmed on
Wrath: Titan Reforged, 38002), with CBOR serialization and Deflate compression
implemented in C. It is faster and usually compresses better, but it documents
no size limit and no behavior for malformed input. AuroCodec can use it on
request; for data from other players, keep the default Lua path unless you
have read the trade-offs below.

```lua
local packed = AuroCodec:Pack(value, {native = true})
local ok, result = AuroCodec:Unpack(packed, {allowNative = true, maxBytes = 262144})
```

Natively packed data starts with method byte `2`, so `Unpack` recognizes it
without being told.

## Trade-offs

| | Lua path (default) | Native path |
|---|---|---|
| Availability | every client | clients with `C_EncodingUtil` only |
| Speed | slower | much faster |
| Size | larger (LZ77 without entropy coding) | smaller (Deflate) |
| Output limit while decoding | enforced as it decodes | **checked only after** the client has decompressed everything |
| Spread across frames | yes, with the async functions | no; one call |
| Format | documented, strict | CBOR as the client implements it |

## Why decoding is opt-in

The client's decompressor has no output limit. AuroCodec checks the input size
before calling it and the output size afterwards, but by then the client has
already allocated the whole output. A small malicious input could therefore
use a lot of memory for a moment.

So `Unpack` refuses native data unless you pass `allowNative = true`, with
`E_UNSUPPORTED`. Turn it on only when:

- every peer that might send to you runs a client with `C_EncodingUtil`;
- you accept that a hostile peer can cause one large temporary allocation
  per message, within the limits of the AuroComm message size.

Native packing is safe to use whenever the receivers opt in.

## Behavior

- **Unavailable client.** `Pack` and `Unpack` return `E_UNAVAILABLE`.
- **Unsupported values.** If the client cannot serialize a value, `Pack`
  returns `E_UNSUPPORTED` with the client's message.
- **Bad native data.** Any failure inside the client's decompressor or CBOR
  decoder becomes `E_MALFORMED`.
- **Limits.** `maxBytes` applies to the input and the decompressed output.
  `maxDepth` and `maxItems` do not apply to native data, because the client
  builds the table itself.
- **Round trips.** CBOR may not preserve every detail the Lua format does
  (key types, `-0`, very large integers). Test round trips with your data
  before relying on it.

These client behaviors are as reported for the current API; confirm them on
the client versions you support.
