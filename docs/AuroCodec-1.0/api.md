# API reference

```lua
local AuroCodec = LibStub("AuroCodec-1.0")
```

All functions are methods: call them with `:`. Failures are returned as
`nil, failure`, where `failure` is `{code, message, retryable}`; see
[Error codes](errors.md). Invalid options or argument types give
`E_ARGUMENT`.

## Options and limits

**Encoding options** (`Serialize`, `Pack`, `PackAsync`):

| Option | Type | Default | Description |
|---|---|---|---|
| `maxDepth` | integer 1-128 | 32 | Deepest table nesting allowed. The top-level table is depth 1. |
| `deterministic` | boolean | false | Sort table keys so equal tables give identical output. |
| `native` | boolean | false | `Pack` only: use the client's `C_EncodingUtil`. See [Native fast path](native.md). |

**Decoding limits** (`Deserialize`, `Decompress`, `Unpack`, `UnpackAsync`):

| Limit | Type | Default | Maximum | Description |
|---|---|---|---|---|
| `maxBytes` | integer | 1048576 (1 MiB) | 16777216 (16 MiB) | Largest serialized or decompressed size accepted |
| `maxDepth` | integer | 32 | 128 | Deepest table nesting accepted |
| `maxItems` | integer | 65536 | 4194304 | Total table entries (array and hash) in the whole value |
| `allowNative` | boolean | false | | `Unpack` only: accept natively packed data |

`Decompress` uses only `maxBytes`.

---

## AuroCodec:Serialize(value, options)

Converts a value to a binary string.

**Returns** the string, or `nil, failure`:

- `E_UNSUPPORTED`: a function, userdata, thread, a cycle, or a table key that
  is not a string, number or boolean;
- `E_LIMIT`: nesting deeper than `maxDepth`.

```lua
local data = AuroCodec:Serialize({name = "Bob", scores = {10, 20}}, {deterministic = true})
```

---

## AuroCodec:Deserialize(data, limits)

**Returns** `true, value`, or `nil, failure`: `E_LIMIT` (input over
`maxBytes`, nesting or item count exceeded) or `E_MALFORMED` (anything that is
not exactly what `Serialize` produces).

```lua
local ok, value = AuroCodec:Deserialize(data, {maxDepth = 4, maxItems = 1000})
```

---

## AuroCodec:Compress(data)

Compresses a string of up to 16 MiB. If compression would not make it
smaller, the data is stored as is, so the output is never more than a few
bytes larger than the input.

**Returns** the compressed string, or `nil, failure` with `E_LIMIT` (input
over 16 MiB).

---

## AuroCodec:Decompress(data, limits)

**Returns** the original string, or `nil, failure`:

- `E_LIMIT`: the declared size exceeds `maxBytes`. This is checked before any
  work is done.
- `E_MALFORMED`: an unknown method, a corrupt stream, or trailing data.

---

## AuroCodec:Pack(value, options)

`Serialize` followed by `Compress`, the usual way to prepare a value for
storage or sending. With `native = true`, uses `C_EncodingUtil` instead.

**Returns** a binary string, or `nil, failure`: the `Serialize` failures,
`E_LIMIT` (serialized form over 16 MiB), and with `native`, `E_UNAVAILABLE`
or `E_UNSUPPORTED`.

---

## AuroCodec:Unpack(data, limits)

Reverses `Pack`. `maxBytes` limits the decompressed size; `maxDepth` and
`maxItems` limit the value.

**Returns** `true, value`, or `nil, failure`: the `Decompress` and
`Deserialize` failures, and for native data `E_UNSUPPORTED` (without
`allowNative`) or `E_UNAVAILABLE`.

```lua
local ok, value = AuroCodec:Unpack(payload, {maxBytes = 65536, maxDepth = 6, maxItems = 2000})
```

---

## AuroCodec:EncodeChannel(data) / AuroCodec:DecodeChannel(text)

Makes binary data safe for addon messages by escaping the only byte the
client rejects (NUL) and the escape byte itself (`\001`). Data without those
bytes is returned unchanged.

`DecodeChannel` returns the original data, or `nil, failure` with
`E_MALFORMED` for a raw NUL, a dangling escape, or an escape of any other
byte.

This does not split data into 255-byte messages; use a transport for that.

---

## AuroCodec:EncodePrintable(data) / AuroCodec:DecodePrintable(text)

Standard base64 (`A-Z a-z 0-9 + /`, `=` padding), for chat links, edit
boxes and import strings.

`DecodePrintable` accepts only canonical, padded base64: no whitespace, no
missing padding, no non-zero padding bits. It returns the data, or
`nil, failure` with `E_MALFORMED`. Remove whitespace from user input first.

---

## AuroCodec:PackAsync(value, options, callback)

Like `Pack`, but the work is spread across frames. `options` also accepts
`workPerFrame` (integer, default 32768, at most 16777216): roughly how many
values or bytes to process per frame.

`callback(packed)` on success, `callback(nil, failure)` on failure, always on
a later frame. The value is read while the job runs, so do not change it until
the callback.

**Returns** a handle, or `nil, failure`: `E_ARGUMENT`, or `E_QUEUE_FULL`
(retryable; at most 32 jobs at once).

The native path does all its work in one step and is not spread out.

---

## AuroCodec:UnpackAsync(data, limits, callback)

Like `Unpack`, spread across frames. `limits` also accepts `workPerFrame`.

`callback(true, value)` on success, `callback(nil, failure)` on failure.

**Returns** a handle, or `nil, failure` (`E_ARGUMENT`, `E_QUEUE_FULL`).

---

## AuroCodec:CancelAsync(handle)

Stops a job. Its callback will not be called.

**Returns** `true`, or `nil, failure` with `E_NOT_FOUND` (already finished or
cancelled).

---

## AuroCodec.limits

Read-only: `maxDepth` (128), `maxItems` (4194304), `maxBytes` (16777216),
`defaultDepth` (32), `defaultItems` (65536), `defaultBytes` (1048576). A newer
copy of the library refills the same table.

Do not modify `AuroCodec.state`.
