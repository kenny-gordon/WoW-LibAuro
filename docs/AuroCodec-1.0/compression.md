# Compression

`Compress` finds repeated sequences of four or more bytes within the last
64 KiB and replaces them with back-references (LZ77). It then writes the
result in whichever of three forms is smallest:

- **Huffman coded** (method 3): the back-references and literal bytes are
  entropy coded, as in Deflate. This is what larger data uses.
- **Plain** (method 1): the same tokens as simple numbers. Used for small
  inputs, where Huffman tables (about 200 bytes) wouldn't pay for themselves.
- **Stored** (method 0): the input unchanged, when nothing shrinks it.

It is plain Lua 5.1 and works on every client.

## What to expect

On 2,000 roster-style records (107 KB serialized), output is 34% of the
input, the same as LibDeflate. Compressing takes about as long as
LibDeflate; decompressing takes up to twice as long. Random or already
compressed data doesn't shrink and costs 2-5 bytes.

For more than about 100 KB, use `PackAsync` and `UnpackAsync` to spread the
work across frames.

Data compressed by AuroCodec-1.0 MINOR 1 (methods 0 and 1) still decodes.
Older copies can't decode method 3, so peers need MINOR 2 or later.

## Format

```text
method byte   0 = stored, 1 = LZ77, 3 = LZ77 + Huffman
varint        total output size
stored:       the bytes
LZ77:         tokens until the output is complete:
                varint literal count, the literal bytes
                (if output is not yet complete)
                varint match length - 4, varint distance (1 to 65535)
LZ77+Huffman: a bit stream, lowest bit first, of the same tokens:
                4-bit code lengths for the literal (256), run, length and
                distance (50 each) alphabets; canonical codes as in Deflate
                each number: its code (below 4: the number; otherwise
                2 * floor(log2 x) + the next bit), then floor(log2 x) - 1
                extra bits; zero padding to a whole byte
```

## Decompression bombs

A decompression bomb is a small input that expands to an enormous output.
The decoder defends in layers:

1. **Size up front.** The declared total is compared with `maxBytes` before
   anything is decoded. A bomb claiming 1 GiB fails immediately with
   `E_LIMIT`.
2. **Every token checked.** Code lengths that don't form a valid prefix
   code, an unknown code, a literal or match that would pass the declared
   total, a distance of zero or beyond the data written so far, or a literal
   running past the end of the input fails with `E_MALFORMED`.
3. **Exact end.** The stream must end exactly when the output is complete; any
   trailing bytes are an error.
4. **Bounded memory.** Back-references read from a 64 KiB ring buffer, and
   output is built in chunks, so memory use stays close to the output size.

Together these guarantee that decoding never produces more than `maxBytes`
of output and never takes more than a fixed amount of work per output byte.
