# Coalescing and rate limits

## Slots: latest value wins

Each combination of **event, key and route** has at most one pending value,
called a slot. The route's whisper target is compared without regard to case.

- **No pending value:** `Publish` creates a slot and returns `true`.
- **A pending value exists:** `Publish` replaces it and returns
  `true, "coalesced"`. The old value is never sent.

Slots are sent on the library's next frame, oldest first, once they are due.
Publishing several times in the same frame therefore sends only the last
value.

Values that become due together are sent in the order their slots were
created. There is no ordering guarantee between different events, keys or
routes beyond that.

## Intervals

`interval` sets the minimum time between sends for one slot:

```text
t=0.0  Publish(hp=90)   sent on the next frame
t=0.2  Publish(hp=80)   pending (interval 1 s)
t=0.5  Publish(hp=60)   replaces 80, returns "coalesced"
t=1.0                   hp=60 sent
```

With `interval = 0` (the default), every value goes out on the next frame;
only same-frame publishes coalesce.

Choose the interval from how stale a value may be. Most status displays work
well with 0.5-2 seconds. A raid of 20 players each sending one event per
second on one prefix already exceeds the client's per-prefix allowance of one
message per second sustained (see
[AuroThrottle's bandwidth page](../AuroThrottle-1.0/bandwidth-and-fairness.md)),
so be generous.

## Keys

Use `key` when one event carries several independent values, such as one
cooldown per spell. Without a key, updates for different spells would replace
each other. Each key uses a slot; a bus has at most 256 pending slots.

## Receive limits

When an event's `interval` is above 0, each sender gets a token bucket per
event on your side:

- it starts full with `burst` tokens (default 8);
- each delivered event uses one token;
- tokens refill at two per `interval`, up to `burst`;
- events arriving with no token left are dropped silently.

The receiver cannot see the sender's keys (they travel inside the value), so
the limit is per sender and event, not per key. Set `burst` to at least the
number of keys a sender may update at once.

Events with `interval = 0` have no per-event receive limit. AuroComm's
per-sender packet limit (40 burst, 20 per second) still applies.

At most 4096 sender-and-event buckets are tracked per bus. Buckets unused for
an hour are removed; when the table is full, events from new senders are
dropped until space frees up.

## Lockdown

During chat lockdown (see
[AuroThrottle's lockdown page](../AuroThrottle-1.0/lockdown-and-restricted-accounts.md)),
pending values stay in their slots and keep coalescing. When lockdown ends,
each slot sends only its latest value. A 10-minute encounter therefore
produces one packet per slot afterwards, not a 10-minute backlog.

## Retries and failures

- **Retryable rejections** by AuroComm, such as a full queue, are tried again
  every 0.5 seconds; the slot keeps coalescing meanwhile.
- **Permanent rejections,** such as a restricted account, drop the slot and
  are reported to `onError`.
- **Once a value is handed to AuroComm,** later send failures (for example an
  offline whisper target) go to `onError`, and the value is not retried.

## Idle cost

When no slots are pending, the library's frame stops running, apart from a
cleanup pass that runs at most every 10 seconds while it is active.
