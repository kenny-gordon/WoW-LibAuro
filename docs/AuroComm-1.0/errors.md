# Error codes

Every failure is a table with `code`, `message` (human-readable; do not parse
it), `retryable`, and `nativeResult` when the client returned a value.

## Rejected requests (returned immediately)

| Code | Retryable | Cause |
|---|---|---|
| `E_ARGUMENT` | no | Invalid prefix, message type, payload, route, options or callbacks, including secret values; or `CheckVersions` without the version service |
| `E_REGISTERED` | no | The prefix already has an endpoint |
| `E_CLOSED` | no | The endpoint was closed |
| `E_NOT_FOUND` | no | `Cancel` for an inactive request, or `SendCommMessage` for an unregistered prefix |
| `E_OVERSIZE` | no | Payload over `maxMessageBytes`, or over one packet with `single = true` |
| `E_DEADLINE` | no | The deadline cannot be met even at the fastest possible rate |
| `E_UNAVAILABLE` | no | The account cannot send addon messages, or the client refused the prefix |
| `E_QUEUE_FULL` | yes | Too many active requests or bytes staged |

## Outgoing failures (through onError)

| Code | Retryable | Cause | What to do |
|---|---|---|---|
| `E_CANCELLED` | no | `Cancel` or `Close` was called, or `canSend` returned false | Nothing. |
| `E_AUTHORIZATION` | no | `canSend` raised an error (also sent to the error handler) | Fix the callback. |
| `E_DEADLINE` | no | The transfer fell too far behind to finish in time | Retry with more time, or send less. |
| `E_TIMEOUT` | yes | Deadline, idle timeout or lifetime ran out | Retry if still useful. |
| `E_LOCKDOWN` | yes | Your deadline passed during chat lockdown | Retry after the lockdown. |
| `E_NATIVE_SEND` | no | The client rejected a packet; see `nativeResult` | Inspect and fix. |
| `E_OFFLINE` | no | The whisper target is offline | Stop sending to that player. |
| `E_THROTTLED` | yes | The client kept throttling the prefix | Slow down; retry later. |
| `E_ARGUMENT` | no | Not in the group or guild for the channel | Check membership first. |
| `E_UNAVAILABLE` | no | The client refused the prefix | Check the prefix registration. |

## Incoming problems (through the endpoint's onError)

| Code | Retryable | Cause |
|---|---|---|
| `E_PROTOCOL` | no | A peer sent data with a different application protocol |
| `E_MALFORMED` | no | Conflicting fragments, fragments with gaps, too many bytes, or a checksum mismatch |
| `E_QUEUE_FULL` | yes | Incoming limits reached, or the duplicate cache is full |
| `E_TIMEOUT` | yes | A partial transfer went idle for 120 s |

Each rejected incoming transfer is reported once. Packets that fail the
strict format checks, come from unauthorized senders or exceed the per-sender
rate are dropped without any report, so unwanted traffic cannot flood your
error handler.

Automatic replies (receipts and version replies) that cannot be queued report
`E_QUEUE_FULL`; ones that time out report `E_TIMEOUT` or `E_LOCKDOWN`; ones
the client rejects report the AuroThrottle's codes. All of these go to the
endpoint's `onError`.
