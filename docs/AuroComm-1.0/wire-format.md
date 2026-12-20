# Wire format W1

You only need this page to debug traffic or write a compatible
implementation. Every packet is one addon message of at most 255 bytes, sent
under the endpoint's prefix.

## Packet types

```text
W1|D|id|index|bytes|digest|type|receipt|protocol|data   data fragment
W1|Q|id                                                 version query
W1|V|id|protocol|release|build                          version reply (whisper)
W1|A|id                                                 receipt (whisper)
```

| Field | Format |
|---|---|
| `id` | 1-32 characters from letters, digits and `-`. Generated as `session-serial` in base 36, unique per sender. |
| `index` | Fragment number, starting at 1, decimal without leading zeros. |
| `bytes` | Total payload size in bytes, decimal without leading zeros. |
| `digest` | Adler-32 of the whole payload: 8 lowercase hex digits, the high 16 bits (b) first, then the low 16 bits (a). |
| `type` | The message type: 1-16 letters, digits or underscores. |
| `receipt` | `1` to request a receipt (whispers only), otherwise `0`. |
| `protocol` | The application protocol, 1-9999. |
| `data` | Everything after the ninth `|`; it may itself contain `|`. |
| `release`, `build` | The replying peer's version (`major.minor.patch`, integer). |

## Data encoding

The client rejects NUL bytes, so `data` escapes exactly two bytes:

| Byte | Sent as |
|---|---|
| `\0` | `\001@` (escape, then the byte plus 64) |
| `\001` | `\001A` |

Every other byte is sent as is. Decoding is strict: a raw NUL, a lone `\001`
at the end, or `\001` followed by anything else invalidates the packet.

## Fragmentation

The sender fills each fragment with as many payload bytes as fit in 255
characters after the header. Fragment sizes vary with the header length and
with how many bytes need escaping.

The receiver:

- reads `bytes` from any fragment, so fragments may arrive in any order;
- rejects an `index` greater than `ceil(bytes / 85)` (a non-final fragment
  always carries at least 85 bytes, even if every byte is escaped);
- rejects a fragment that would make the total exceed `bytes`;
- treats the transfer as complete when the received bytes equal `bytes`, and
  then requires fragments 1 to the highest index with no gaps;
- verifies the digest, then calls `authorize` before delivering.

An empty payload is one fragment with `bytes` 0 and empty data.

## Version service

- A query (`Q`) can go to a group channel or a whisper target.
- A peer with the version service enabled replies by whisper (`V`), at most
  once every 5 seconds per querying player.
- The asking side accepts one reply per peer while the query is collecting.

## Receipts

When a fragment arrives with `receipt` set to `1` and the message completes
and passes `authorize`, the receiver whispers `W1|A|id` back. The sender
accepts it only from the original target, and only while it is waiting for
that request.

## Compatibility

`W1` is a clean break. Packets starting with anything else, including
LibEverComm's `E2`, are ignored.
