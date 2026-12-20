# Error codes

Every failure is a table with `code`, `message` (human-readable; do not parse
it) and `retryable`. AuroCodec never raises errors for bad data or options.

| Code | Retryable | Cause | What to do |
|---|---|---|---|
| `E_ARGUMENT` | no | Wrong argument types, secret input strings, or options and limits out of range | Fix the call. |
| `E_UNSUPPORTED` | no | The value has a function, userdata, thread, cycle or unsupported key type, or a secret value or key; native data without `allowNative`; or the client could not pack the value natively | Change the data, or opt in to native decoding. |
| `E_LIMIT` | no | A size, nesting or item limit was exceeded | Raise the limit if the data is legitimate; otherwise reject it. |
| `E_MALFORMED` | no | Corrupt, truncated, non-canonical or crafted input | Reject the data. |
| `E_UNAVAILABLE` | no | `C_EncodingUtil` is not available on this client | Use the Lua path. |
| `E_QUEUE_FULL` | yes | 32 async jobs are already running | Retry on a later frame. |
| `E_NOT_FOUND` | no | `CancelAsync` for a job that is not running | Nothing. |
| `E_INTERNAL` | no | An unexpected Lua error inside an async job. The error also goes to the client's error handler. | Report it as a bug. |

Errors raised inside your async callback go to the client's error handler;
they do not affect other jobs.
