# Delivery and lifecycle

## Two lanes

Every request uses one of two lanes. Both hand packets to
AuroThrottle, which decides when they actually leave.

| Lane | Carries | Behavior |
|---|---|---|
| Express | Messages that fit in one packet, receipts, version queries and replies | Up to four packets in flight at once, no extra pacing. Default priority NORMAL. |
| Bulk | Messages that need more than one packet | One packet in flight, at most one every 0.25 s, endpoints take turns. Default priority BULK. |

A small message is never stuck behind a large transfer, even on the same
endpoint. Within the bulk lane, endpoints alternate, so one addon's long
transfer cannot block another's.

## The life of a send

1. **`Send` validates and queues** the request and returns an ID. Nothing is
   sent yet.
2. **Before each packet,** the library checks `canSend` (if given), the
   deadline, and whether the remaining packets can still meet it.
3. **Each packet goes to the throttle.** When the client accepts it,
   `onProgress` reports bytes sent so far.
4. **When every packet is out:**
   - without `receipt`, `onComplete({delivery = "sent"})`;
   - with `receipt`, the request waits for the peer's acknowledgment, then
     `onComplete({delivery = "received"})`.
5. **Anything that stops the request** (cancel, `canSend` returning false, a
   deadline, a send failure) ends it with a single `onError`.

Exactly one of `onComplete` or `onError` is called for each accepted request.
Callbacks run on later frames, in the order they were scheduled.

Large payloads (over 4 KiB) are checksummed a slice at a time across frames
before sending starts, and verified the same way after they arrive, so no
single frame does all the work.

## Receipts

`receipt = true` works on whispers only. The receiver sends an acknowledgment
once the whole message has arrived, matched its checksum and passed
`authorize`. A receipt confirms reassembly by the peer's transport. It does
not mean their addon accepted or saved the data; if you need that, have the
peer send an application-level reply.

## Cancelling and closing

`endpoint:Cancel(id)` and `endpoint:Close()` stop library-owned work at once:

- **Packets still queued in the throttle are withdrawn.**
- **Packets already handed to the client cannot be recalled.** The peer may
  receive part of a transfer, but it is discarded there after the idle
  timeout.

No automatic retries happen at the application level. Make repeated
operations safe to apply twice.

## Throughput

Data packets carry about 190-200 payload bytes. Only NUL and `\001` need
escaping, so binary payloads cost little extra.

| Route | Main limit | Rough throughput |
|---|---|---|
| Whisper, outside instances | AuroThrottle bandwidth (about 2.7 packets/s) | about 500 bytes/s, 1.8 MB/hour |
| Guild, party, raid; whispers inside instances | Per-prefix allowance (10 up front, then 1/s) | about 190 bytes/s, 700 KB/hour |

Other addons' traffic, other transfers and client throttling all reduce these
numbers.

## Deadlines

`deadline` is a `GetTime()` value after which the request must not continue.

- **Checked up front.** `Send` returns `E_DEADLINE` if the message could not
  arrive in time even at the fastest possible rate. That rate assumes pacing
  only for whispers outside instances, and the per-prefix allowance for
  everything else.
- **Checked during the transfer.** A transfer that falls so far behind that it
  can no longer finish in time is stopped with `E_DEADLINE`.
- **When the deadline passes,** the request fails with `E_TIMEOUT`, or
  `E_LOCKDOWN` if chat lockdown is in effect.

A deadline does not recall packets already sent. Passing the up-front check
does not guarantee completion; other traffic can still delay the transfer.

## Timeouts without a deadline

Requests without a deadline still end eventually:

- **Idle timeout:** 120 seconds without progress.
- **Total lifetime:** 120 seconds plus time for every packet at the slower rate
  for the route, multiplied by the 64 transfers that could be competing.

Both timeouts stand still during chat lockdown; see
[Lockdown and restricted accounts](lockdown-and-restricted-accounts.md).

## Ordering

The library does not promise ordering between messages. Small messages can
overtake large ones by design, and endpoints take turns. If order matters,
number your messages or wait for each `onComplete` before sending the next.

## Idle cost

When nothing is queued, in flight, arriving or remembered, the library's frame
stops running. Duplicate and rate records are kept for 5 minutes, so it stops
about 5 minutes after the last traffic and starts again on the next send or
incoming packet.
