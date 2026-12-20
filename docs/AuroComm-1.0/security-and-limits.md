# Security and limits

Anyone in your guild or group can send packets with your prefix. AuroComm is
built so that such traffic cannot make your addon use unbounded memory or CPU,
and cannot reach your `onMessage` without passing `authorize`.

## Authorization

Your `authorize(peer, context)` is the only trust decision. It is called:

1. **For every incoming packet**, before any state is created for it.
   Unauthorized packets are dropped silently.
2. **After a message is reassembled and verified,** just before `onMessage`.
   If you revoke permission mid-transfer, the message is not delivered.
3. **Before every automatic reply** (receipts and version replies), with
   `context.direction == "outgoing"`.

For your own sends, pass `canSend` to recheck consent before each packet.

Your addon should still check permissions again when it applies data, because
callbacks run on a later frame and the situation may have changed.

## Receive limits

| Resource | Limit | When exceeded |
|---|---|---|
| Message size | the endpoint's `maxMessageBytes` (default 256 KiB, at most 2 MiB) | packet ignored |
| Partial transfers, all senders | 64, and 4 MiB of declared size | `E_QUEUE_FULL`, reported once per transfer |
| Partial transfers, one sender | 8, and 2 MiB | `E_QUEUE_FULL`, reported once per transfer |
| Fragments per transfer | declared size / 85, rounded up | packet ignored |
| Bytes per transfer | the declared size; more is `E_MALFORMED` | transfer dropped |
| Packets per sender | 40 burst, 20 per second | packets ignored |
| Senders tracked for rate limiting | 1000 | packets from new senders ignored |
| Version replies sent | one per peer every 5 seconds | query ignored |
| Completed transfer IDs remembered (duplicate protection) | 1024, for 5 minutes | `E_QUEUE_FULL` |
| Rejected transfer IDs remembered | 1024, for 5 minutes | reported again |
| Idle partial transfer | 120 s | `E_TIMEOUT` |

The fragment bound works because every fragment except the last carries at
least 85 payload bytes, even when every byte needs escaping. A sender cannot
claim thousands of tiny fragments for a small message.

**Rejections are reported once.** A transfer rejected as malformed, over
capacity or for its protocol is remembered, and its later fragments are
dropped silently. One bad transfer produces one `onError` call.

## Strict decoding

Each packet has exactly one valid encoding. Packets that do not match the
canonical form are dropped before any state is created:

- numbers with leading zeros or out of range;
- a request ID longer than 32 characters or with other characters than
  letters, digits and `-`;
- a digest that is not 8 lowercase hex digits;
- a raw NUL, a dangling escape, or an escape of a byte that did not need one;
- a receipt request outside a whisper;
- fragments that claim more bytes than declared, leave gaps, or disagree with
  earlier fragments of the same transfer.

## What the checksum does not do

The Adler-32 digest catches accidental corruption and fragments mixed up from
different transfers. It is not a signature: anyone can compute it. AuroComm
does not authenticate who sent a message beyond the name the client reports.
If you need to know that data really came from a particular player and was not
altered by a relay, add your own scheme on top.

## Names and realms

The client reports senders as `Name-Realm`, with the realm normalized (no
spaces or hyphens, for example `AzjolNerub`). AuroComm compares names in that
form everywhere: self-echo checks, receipts, targeted version replies,
duplicate protection and per-sender limits. A whisper target given as
`Bob-Azjol-Nerub` or `Bob` (same realm) matches a sender `Bob-AzjolNerub`.

## Your own outgoing limits

| Limit | Value |
|---|---|
| Active requests | 64 |
| Payload bytes staged | 4 MiB |
| Queued automatic replies | 64 |

Beyond these, `Send` returns `E_QUEUE_FULL` (retryable).
