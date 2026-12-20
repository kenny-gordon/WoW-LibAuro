# Addon chat lockdown

## What it is

Midnight-era clients can temporarily block addons from sending addon messages. While the block is on, `C_ChatInfo.SendAddonMessage` doesn't send and returns `Enum.SendAddonMessageResult.AddOnMessageLockdown` (`11`).

Blizzard hasn't documented exactly when this happens. Community reports name instance boss encounters, active Mythic+ keystones and PvP matches. Treat those as examples, not a complete list, and don't hard-code them.

## Checking the state

```lua
if BC.Chat.InLockdown() then
    -- don't send now
end
```

`Chat.InLockdown()` wraps `C_ChatInfo.InChatMessagingLockdown`:

- Returns `true` only when the client reports lockdown.
- Returns `false` if the client API errors or returns anything else.
- Returns `false` on clients without the API. Check `BC.Supports("Chat.InLockdown")` if you need to tell "not locked" apart from "can't tell".

## Handling lockdown

Checking before each send isn't enough on its own: lockdown can start between your check and the send. Handle both:

1. **Before sending**, check `InLockdown()` and queue the message if it's `true`.
2. **After sending**, check the result. If it is `AddOnMessageLockdown`, queue the message.
3. **When lockdown ends**, send the queue.

The client announces changes with the `ADDON_RESTRICTION_STATE_CHANGED` event, which has two arguments, `type` and `state`. It fires as a restriction activates and again after it deactivates. A sketch:

```lua
local queue = {}
local frame = CreateFrame("Frame")

local function Send(prefix, text, channel, target)
    if BC.Chat.InLockdown() then
        queue[#queue + 1] = { prefix, text, channel, target }
        return
    end
    local result = C_ChatInfo.SendAddonMessage(prefix, text, channel, target)
    if result == Enum.SendAddonMessageResult.AddOnMessageLockdown then
        queue[#queue + 1] = { prefix, text, channel, target }
    end
end

local function Flush()
    local pending = queue
    queue = {}
    for _, m in ipairs(pending) do Send(m[1], m[2], m[3], m[4]) end
end

frame:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")
frame:SetScript("OnEvent", function()
    if not BC.Chat.InLockdown() then Flush() end
end)
```

Re-checking `InLockdown()` in the event handler, instead of interpreting `type` and `state` yourself, keeps working if Blizzard adds new restriction types.

In real code, also:

- Drop messages that are stale by the time lockdown ends. A cooldown update from three minutes ago is usually worthless.
- Send the queue at a measured pace. Addon messages are rate limited per prefix, and a large burst gets throttled.
- Expect your peers to be locked down too. Messages sent to the group during lockdown may not arrive or be answered until it ends.

[AuroThrottle-1.0](../AuroThrottle-1.0/README.md) does all of this for you if you'd rather not write it, and [AuroComm-1.0](../AuroComm-1.0/README.md), which is built on it, does too.

## Why not AreOutgoingAddonChatMessagesRestricted?

`C_ChatInfo.AreOutgoingAddonChatMessagesRestricted` looks like the obvious check, but WoW: Forever 1.60.1 reports it as `true` in the open world while sends still succeed. AuroClient uses `InChatMessagingLockdown` instead.

## Trial and veteran accounts

Separately from lockdown, trial and veteran (lapsed subscription) accounts can't send addon messages on recent Retail and Forever clients. That's a permanent state, not a lockdown, so `InLockdown()` doesn't report it. Check `IsTrialAccount()` and `IsVeteranTrialAccount()` directly if your addon depends on sending.

## What hasn't been confirmed

These points come from documentation and community reports, not from testing in game:

- the full list of lockdown triggers;
- whether incoming addon messages (`CHAT_MSG_ADDON`) still arrive during lockdown;
- the exact result code a trial account gets from a blocked send.

Test lockdown handling in a real encounter before relying on it.
