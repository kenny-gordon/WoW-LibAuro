# Error codes

Every failure is a table:

| Field | Type | Meaning |
|---|---|---|
| `code` | string | One of the codes below |
| `message` | string | A human-readable explanation; do not parse it |
| `retryable` | boolean | `true` if the same request may succeed later |
| `nativeResult` | number or nil | The raw value the client returned, when there was one |

## Returned immediately by Send

| Code | Retryable | Cause | What to do |
|---|---|---|---|
| `E_ARGUMENT` | no | Invalid prefix, text, channel, target or options, including secret values | Fix the call. |
| `E_UNAVAILABLE` | no | The account cannot send addon messages | Disable sending for this player. |
| `E_QUEUE_FULL` | yes | A queue limit was reached | Back off and retry, or send less. |
| `E_NOT_FOUND` | no | `Cancel` for a handle that is not queued (already sent, settled or cancelled) | Nothing. |

## Reported later through onResult

| Code | Retryable | Cause | What to do |
|---|---|---|---|
| `E_CANCELLED` | no | `Cancel` was called | Nothing. |
| `E_TIMEOUT` | yes | The `deadline` passed while queued | Retry if still useful. |
| `E_LOCKDOWN` | yes | The `deadline` passed during chat lockdown | Retry after the lockdown. |
| `E_THROTTLED` | yes | The client kept throttling the prefix (8 times) | Slow down; retry later. |
| `E_OFFLINE` | no | Whisper target is offline (`TargetOffline`, 12) | Stop sending to that player. |
| `E_ARGUMENT` | no | Not in a group (`NotInGroup`, 5) or guild (`NotInGuild`, 10) for the channel | Check membership before sending. |
| `E_UNAVAILABLE` | no | `InvalidPrefix` (1), or `SendAddonMessage` is missing | Register the prefix. |
| `E_NATIVE_SEND` | no | Any other client result, `false`, or an error raised by the client | Inspect `nativeResult` and `message`. |

## How client results are read

| Client returned | Treated as |
|---|---|
| nothing, `true`, or `Success` (0) | sent (older clients return nothing or a boolean) |
| `AddonMessageThrottle` (3), `ChannelThrottle` (8) | retried with backoff |
| `AddOnMessageLockdown` (11) | held until lockdown ends |
| other values | the failures above |

Enum names are used when the client defines `Enum.SendAddonMessageResult`;
the numbers in parentheses are used otherwise.
