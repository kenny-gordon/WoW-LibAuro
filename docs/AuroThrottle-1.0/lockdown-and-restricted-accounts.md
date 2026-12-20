# Lockdown and restricted accounts

## Chat lockdown

Current Retail clients stop addon messages in some situations; the community
reports instance encounters, active Mythic+ runs and rated PvP matches, but
not ordinary combat. The throttle detects lockdown in three ways and holds
every queued message until it ends.

| Signal | Effect |
|---|---|
| `ADDON_RESTRICTION_STATE_CHANGED` with the Chat restriction type | Sending pauses when the state is anything but Inactive, and resumes the moment it becomes Inactive. |
| `C_ChatInfo.InChatMessagingLockdown()` returns true | Checked before each round of sends; sending pauses while it is true. |
| A send returns `AddOnMessageLockdown` (11) | That message stays first in its lane, sending pauses, and it is tried again after 5 seconds (or sooner if the event reports the end). |

While locked:

- **Nothing is dropped or reordered.** Messages wait in the queue.
- **Your `deadline` keeps running.** A message whose deadline passes during
  lockdown fails with **`E_LOCKDOWN`** (retryable), so you can tell it apart
  from an ordinary timeout.
- **`Send` still accepts messages**, up to the queue limits.
- **Check it with `AuroThrottle:IsLocked()`** or `GetStats().locked`.

Details that matter if you build on this:

- **The event payload is trusted.** While the event is being dispatched, the
  client's restriction query does not yet report the type that fired.
- **Older clients don't know the event.** It is registered inside `pcall`
  there.
- **Clients without the Chat restriction type** rely on the lockdown query and
  the send result instead. The pause can then start one send later.
- **`C_ChatInfo.AreOutgoingAddonChatMessagesRestricted` is not used.** On WoW:
  Forever 1.60.1 it reports true in the open world while sends succeed.

AuroComm builds on this: its own timeouts stand still during
lockdown. See its
[lockdown page](../AuroComm-1.0/lockdown-and-restricted-accounts.md).

### What your addon should do

- Treat `E_LOCKDOWN` as "try again after the encounter". Retry it then, or
  drop it if the data is stale by then.
- Don't use short deadlines for data that can wait. Without a deadline,
  messages simply go out when the lockdown ends.
- For state that changes often, use AuroEvents. During lockdown it
  keeps only the latest value instead of queueing every change.

## Restricted accounts

As reported, trial and veteran (free) accounts cannot send addon messages on
Retail 12.1.7+ and WoW: Forever 1.60.1+. The send result for this is not
documented, so the throttle checks up front:

```lua
if AuroThrottle:IsRestrictedAccount() then
    -- hide sharing features, or explain why they are unavailable
end
```

On those clients `Send` returns `nil` with **`E_UNAVAILABLE`** for such
accounts, and no message is queued. On other clients (for example Classic Era)
trial accounts are not treated as restricted.

Receiving is not affected; a restricted account still gets messages from
others.
