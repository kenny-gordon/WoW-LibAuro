# Compression

`Compress` uses byte-oriented LZ77: repeated sequences of four or more bytes
within the last 64 KiB are replaced by a back-reference. It is written in
plain Lua 5.1 and works on every client.

## What to expect

- **Repetitive data** (serialized records, logs, settings with repeated keys)
  shrinks considerably. Ratios depend on the data; measure with your own.
- **Random or already compressed data** does not shrink. `Compress` then
  stores it as is, at a cost of 2-5 bytes.
- **Compared with Deflate** (LibDeflate, `C_EncodingUtil`), output is usually
  larger, because there is no entropy coding. In exchange, decoding is simple
  and strictly bounded. If size matters more than portability, see the
  [native fast path](native.md).

Speed scales with input size. For more than about 100 KB, use `PackAsync`
and `UnpackAsync` to spread the work across frames.

## Format

```text
method byte   0 = stored, 1 = LZ77
varint        total output size
stored:       the bytes
LZ77:         tokens until the output is complete:
                varint literal count, the literal bytes
                (if output is not yet complete)
                varint match length - 4, varint distance (1 to 65535)
```

## Decompression bombs

A decompression bomb is a small input that expands to an enormous output.
The decoder defends in layers:

1. **Size up front.** The declared total is compared with `maxBytes` before
   anything is decoded. A bomb claiming 1 GiB fails immediately with
   `E_LIMIT`.
2. **Every token checked.** A literal or match that would pass the declared
   total, a distance of zero or beyond the data written so far, or a literal
   running past the end of the input fails with `E_MALFORMED`.
3. **Exact end.** The stream must end exactly when the output is complete; any
   trailing bytes are an error.
4. **Bounded memory.** Back-references read from a 64 KiB ring buffer, and
   output is built in chunks, so memory use stays close to the output size.

Together these guarantee that decoding never produces more than `maxBytes`
of output and never takes more than a fixed amount of work per output byte.
