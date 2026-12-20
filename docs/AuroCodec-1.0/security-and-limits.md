# Security and decode limits

Data from another player, an import string or an old saved variable is
untrusted. Older libraries can be made to freeze or run out of memory by
small inputs: a 10 KB string that decompresses to gigabytes, or a few bytes
that declare a table with millions of entries. AuroCodec rejects these before
doing the work.

## What each limit protects

| Attack | Defense |
|---|---|
| Decompression bomb: small input, huge output | The output size is declared up front and checked against `maxBytes` before decompressing. Every match is checked, so the output can never exceed the declared size. |
| Huge declared table or string | Table and string sizes are checked against the bytes actually left in the input before anything is allocated. |
| Many small tables | `maxItems` counts every entry in the whole value. |
| Deep nesting (stack overflow) | `maxDepth`, checked before entering each table. |
| Invalid back-references | Rejected as `E_MALFORMED`, not followed. |
| Long frame stalls | Use `UnpackAsync`, which processes a bounded amount of work per frame. |
| Raised errors inside your code | Nothing is raised; every failure is returned. |

## Choosing limits

The defaults (1 MiB, depth 32, 65536 items) are generous fallbacks. Set
limits to what your data actually needs:

```lua
-- A sync message that should never exceed 64 KiB, nested at most 5 deep.
local ok, value = AuroCodec:Unpack(payload, {maxBytes = 65536, maxDepth = 5, maxItems = 5000})
```

- **`maxBytes`**: the largest legitimate serialized size, with some headroom.
  With AuroComm, the endpoint's `maxMessageBytes` already bounds
  the compressed input, but not the decompressed output; set `maxBytes`
  anyway.
- **`maxDepth`**: the depth of your data structure plus one or two.
- **`maxItems`**: the most entries you would ever legitimately store.

Even within the limits, decoding 16 MiB synchronously takes a long time. For
anything over about 100 KB, use `UnpackAsync`.

## Strict decoding

Every value has exactly one valid encoding, and anything else is rejected:

- non-canonical lengths and integers (for example a small integer written in
  the long form);
- integers written as floats, or floats that should have been integers;
- duplicate keys, `nil` values, and hash keys that belong in the array part;
- trailing bytes after the value;
- unknown type tags or format versions.

This means two peers can compare packed data byte for byte (with
`deterministic = true`), and no malformed input is half accepted.

## What AuroCodec does not check

- **Meaning.** A decoded value has the right shape for Lua, not for your
  addon. Check types, keys and ranges before you use it.
- **Origin.** There is no signature or encryption. Anyone can produce data
  that decodes successfully.
- **Native data.** `C_EncodingUtil`'s decompressor has no output limit; see
  [Native fast path](native.md) before turning on `allowNative`.
