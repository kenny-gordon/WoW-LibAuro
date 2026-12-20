# Error codes

Every failure is a table with `code`, `message` (human-readable; do not parse
it), `retryable`, and sometimes `nativeResult`.

## Returned immediately

| Code | Retryable | From | Cause |
|---|---|---|---|
| `E_ARGUMENT` | no | all | Invalid prefix, event name, definition, route, options or callback, including secret values; or an undefined event |
| `E_CLOSED` | no | all but `Off` | The bus was closed |
| `E_NOT_FOUND` | no | `Off` | Unknown token |
| `E_QUEUE_FULL` | no | `On` | 64 handlers already registered for the event |
| `E_QUEUE_FULL` | yes | `Publish` | 256 values pending on the bus |
| `E_UNSUPPORTED` | no | `Publish` | The value cannot be serialized (function, cycle, secret value, ...) |
| `E_LIMIT` | no | `Publish` | The value is nested deeper than `maxDepth` |
| `E_OVERSIZE` | no | `Publish` | The serialized value does not fit in one packet |
| `E_REGISTERED`, `E_UNAVAILABLE` | no | `Register` | From AuroComm |

## Through onError: incoming

| Code | Cause | What to do |
|---|---|---|
| `E_MALFORMED` | The value could not be decoded or exceeded the decode limits | Nothing; the sender is broken or hostile. |
| `E_REJECTED` | `validate` returned false | Same. |
| `E_PROTOCOL` | The sender uses a different `protocol` | Ask users to update. |

AuroComm's other incoming reports (see
[AuroComm's error codes](../AuroComm-1.0/errors.md))
also arrive here, though most cannot occur for single-packet events.

## Through onError: outgoing

| Code | Retryable | Cause |
|---|---|---|
| `E_UNAVAILABLE` | no | The account cannot send addon messages, or the client refused the prefix |
| `E_CANCELLED` | no | `canSend` returned false |
| `E_AUTHORIZATION` | no | `canSend` raised an error |
| `E_OFFLINE` | no | The whisper target is offline |
| `E_THROTTLED` | yes | The client kept throttling the prefix |
| `E_NATIVE_SEND`, `E_ARGUMENT` | no | The client rejected the packet (for example, not in a group) |
| `E_TIMEOUT` | yes | The packet could not be sent within AuroComm's timeouts |

Retryable rejections at hand-off are retried by AuroEvents and not reported.
Failures after hand-off are reported, and the value is not resent; publish
again if it still matters.
