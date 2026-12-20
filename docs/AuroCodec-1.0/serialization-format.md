# Serialization format

## Supported values

| Lua value | Supported | Notes |
|---|---|---|
| `nil` | yes | At the top level only, or as nothing at all inside tables (see below) |
| booleans | yes | |
| integers | yes | Exact for magnitudes below 2^53 |
| other numbers | yes | All bits preserved, including `-0`, `inf`, `-inf` and NaN |
| strings | yes | Any bytes, including NUL |
| tables | yes | Keys must be strings, numbers (not NaN) or booleans |
| functions, userdata, threads | no | `E_UNSUPPORTED` |
| cyclic tables | no | `E_UNSUPPORTED` |

## What survives a round trip

- **Shared tables are copied.** A table that appears twice is written twice
  and decoded as two separate tables. Only cycles are rejected.
- **Metatables are ignored.** Fields are read with `rawget` and `next`, so
  `__index` and `__pairs` have no effect, and decoded tables have no
  metatable.
- **The array part** is the run of keys `1, 2, 3, ...` up to the first `nil`.
  Any other keys, including integer keys after a gap, are stored as hash keys
  and come back with the same keys.
- **Key order.** Lua tables have no order. With `deterministic = true`, keys
  are sorted (booleans, then numbers, then strings) so equal tables produce
  identical bytes. Without it, output follows `pairs` order, which is faster.

## Size

- Integers 0-239 take one byte; other integers take a tag plus a variable-length
  integer (7 bits per byte).
- Non-integer numbers are written as `%.17g` text, typically 18-24 bytes.
- Every string of two or more bytes is stored once; later copies are written
  as a reference to it (up to 65536 distinct strings). Repeated keys such as
  `"name"` in a list of records cost one or two bytes after the first.
- Compressing the result shrinks it further; `Pack` does both.

## Byte layout (format 1)

The first byte is the format version, `1`. A single value follows:

| Tag byte | Value | Followed by |
|---|---|---|
| 0 | `nil` | |
| 1 / 2 | `false` / `true` | |
| 3 | integer 240 to 2^53 - 1 | varint |
| 4 | integer -1 to -(2^53 - 1) | varint of its magnitude |
| 5 | non-integer number | varint length (1-32), then text: `%.17g`, `nan`, `inf`, `-inf` or `-0` |
| 6 | string | varint length, then the bytes |
| 7 | string reference | varint index (1 = first string of 2+ bytes) |
| 8 | table | varint array count `n`, varint hash count `h`, `n` values, then `h` key/value pairs |
| 16-255 | integer 0-239 | (the value is the tag minus 16) |

Varints are little-endian base-128, at most 8 bytes, with no trailing zero
byte. Each value has exactly one valid encoding; see
[Security and decode limits](security-and-limits.md#strict-decoding).

## Compatibility

Data starts with the format byte, so a future format can be told apart. This
format does not interoperate with LibSerialize, AceSerializer or CBOR.
