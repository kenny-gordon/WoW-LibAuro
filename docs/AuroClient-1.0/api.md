# API reference

All functions are called with a dot, not a colon: `BC.Client.Has("C_Spell")`.

In this page `BC` is the library table:

```lua
local BC = LibStub("AuroClient-1.0")
```

- [Library](#library)
- [Client](#client)
- [Secret](#secret)
- [Aura](#aura)
- [Chat](#chat)
- [UI](#ui)

## Library

### BC.Supports(name)

Reports whether a helper has a native implementation on the running client.

| Parameter | Type | Description |
| --- | --- | --- |
| `name` | string | `"Module.Func"`, for example `"Aura.ForEach"` |

**Returns:** `true` if the helper is backed by a real client API; `false` otherwise, including for names the library doesn't know.

Names that can return `true`:

| Name | True when the client has |
| --- | --- |
| `Aura.GetByIndex`, `Aura.GetBuff`, `Aura.GetDebuff`, `Aura.ForEach` | `C_UnitAuras.GetAuraDataByIndex` or `UnitAura` |
| `Chat.InLockdown` | `C_ChatInfo.InChatMessagingLockdown` |
| `UI.GetMouseFocus` | `GetMouseFoci` or `GetMouseFocus` |

The answers are fixed when the library loads.

```lua
if not BC.Supports("Chat.InLockdown") then
    -- this client has no lockdown API; InLockdown() will always return false
end
```

### BC.supported

The table behind `Supports`, keyed by name. Read it for debugging; don't write to it.

## Client

### Fields

| Field | Type | Description |
| --- | --- | --- |
| `Client.version` | string | Client version, for example `"12.1.7"` (first value of `GetBuildInfo()`) |
| `Client.build` | number | Build number (second value of `GetBuildInfo()`, converted to a number) |
| `Client.date` | string | Build date (third value of `GetBuildInfo()`) |
| `Client.interface` | number | Interface number, for example `120107` |
| `Client.flavor` | string | `"RETAIL"`, `"FOREVER"`, `"CLASSIC_ERA"` or `"CLASSIC_PROG"` |
| `Client.isRetail` | boolean | `flavor == "RETAIL"` |
| `Client.isForever` | boolean | `flavor == "FOREVER"` |
| `Client.isClassicEra` | boolean | `flavor == "CLASSIC_ERA"` |
| `Client.isClassicProg` | boolean | `flavor == "CLASSIC_PROG"` |

All fields are set once, at load. If the client has no `GetBuildInfo`, `interface` is `0` and `flavor` is `"CLASSIC_ERA"`. How the flavor is chosen is described in [Client detection](client-detection.md#flavors).

### Client.Has(feature)

Reports whether a global API exists.

| Parameter | Type | Description |
| --- | --- | --- |
| `feature` | string | A dotted global path such as `"C_EncodingUtil"` or `"C_Spell.GetSpellName"`, or the special name `"SecretValues"` |

**Returns:** `true` if the path resolves to a non-`nil` value, otherwise `false`. `"SecretValues"` is `true` when the global `issecretvalue` function exists.

Notes:

- The path is looked up in `_G`, one segment at a time. If any segment along the way isn't a table, the answer is `false`.
- Any non-`nil` value counts, not only functions. `Has("C_Spell")` is `true` if `C_Spell` is a table.
- Anything other than a non-empty string returns `false`.
- Positive answers are cached. Negative answers are checked again on every call, so APIs added later by load-on-demand Blizzard addons are found.

```lua
if BC.Client.Has("C_EncodingUtil.CompressString") then
    -- use native compression
end
```

### Client.NormalizeName(name)

Returns a player name in the form the client uses for senders of addon messages.

| Parameter | Type | Description |
| --- | --- | --- |
| `name` | string | `"Name"` or `"Name-Realm"` |

**Returns:** a string, or `nil` if `name` is secret, isn't a string, or is empty.

| Client and input | Result |
| --- | --- |
| Forever, any name | `name`, unchanged; no realm is added |
| `"Name-Realm Name"` | `"Name-RealmName"`: spaces and hyphens removed from the realm part |
| `"Name"` | `"Name-" .. GetNormalizedRealmName()` |
| `"Name"`, realm unavailable or secret | `"Name"` |
| Anything after a hyphen that doesn't parse (such as `"Name-"`) | `name`, unchanged |

The name is split at its first hyphen. See [Client detection](client-detection.md#player-names) for why Forever is treated differently.

## Secret

See [Secret values](secret-values.md) for when values are secret and how to use these helpers.

### Secret.IsSecret(value)

**Returns:** `true` if `value` is a secret value, otherwise `false`. Always `false` on clients without `issecretvalue`.

### Secret.CanAccessTable(t)

**Returns:** `true` if `t` is a table the addon may read, otherwise `false`.

It returns `false` when `t` is secret or isn't a table. Otherwise it asks the client: `canaccesstable(t)` if that exists, else `not issecrettable(t)` if that exists, else `true`.

### Secret.Number(value, fallback)

**Returns:** `value` if it is a number and not secret, otherwise `fallback`.

### Secret.String(value, fallback)

**Returns:** `value` if it is a string and not secret, otherwise `fallback`.

### Secret.Boolean(value, fallback)

**Returns:** `value` if it is a boolean and not secret, otherwise `fallback`.

`fallback` can be anything, including `nil`. These helpers never raise.

```lua
local stacks = BC.Secret.Number(aura.applications, 0)
local isStealable = BC.Secret.Boolean(aura.isStealable, false)
```

## Aura

See [Auras](auras.md) for the differences between clients and the `AuraData` fields you can rely on.

### Aura.GetByIndex(unit, index, filter)

Returns one aura as an `AuraData` table, with the same parameters as `C_UnitAuras.GetAuraDataByIndex`.

| Parameter | Type | Description |
| --- | --- | --- |
| `unit` | string | Unit token, such as `"player"` or `"target"` |
| `index` | number | 1-based aura index |
| `filter` | string or nil | Aura filter, such as `"HELPFUL"`, `"HARMFUL"` or `"HELPFUL\|PLAYER"` |

**Returns:** an `AuraData` table, or `nil` when there is no aura at that index.

- Where `C_UnitAuras.GetAuraDataByIndex` exists, `Aura.GetByIndex` **is** that function. Its errors and secret data reach you unchanged.
- Otherwise it calls `UnitAura` and builds an `AuraData` table from the result. See [Auras](auras.md#the-legacy-adapter).
- On a client with neither, it always returns `nil`.

### Aura.GetBuff(unit, index, filter)

Same as `GetByIndex`, with `"HELPFUL"` added to the filter: `filter` becomes `"HELPFUL|" .. filter`, or just `"HELPFUL"` when `filter` is `nil`, empty, or not a string.

### Aura.GetDebuff(unit, index, filter)

Same as `GetByIndex`, with `"HARMFUL"` added to the filter the same way.

### Aura.ForEach(unit, filter, callback)

Calls `callback(aura, index)` for each aura on `unit` that matches `filter`.

| Parameter | Type | Description |
| --- | --- | --- |
| `unit` | string | Unit token |
| `filter` | string or nil | Aura filter |
| `callback` | function | `callback(aura, index)`; return `true` to stop |

**Returns:** the number of auras passed to `callback`.

Behaviour:

- Indices 1 to 255 are queried in order. The scan stops at the first index with no aura.
- Each query runs inside `pcall`. If the query raises an error, the scan stops quietly and returns the count so far.
- Aura tables that fail `Secret.CanAccessTable` are skipped and not counted. Their indices are still used up, so `index` can have gaps.
- Errors raised by **your callback** are not caught; they propagate to the caller.
- If `callback` isn't a function, `ForEach` raises an error naming the problem, even on clients with no aura API, so the mistake shows up on every client.
- Don't remove auras from inside the callback: later indices shift, so the scan can skip one.
- Returns `0` on clients with no aura API.

```lua
local hasArcaneIntellect = false
BC.Aura.ForEach("player", "HELPFUL", function(aura)
    if BC.Secret.Number(aura.spellId) == 1459 then
        hasArcaneIntellect = true
        return true -- stop
    end
end)
```

## Chat

See [Addon chat lockdown](chat-lockdown.md).

### Chat.InLockdown()

**Returns:** `true` while the client blocks addon messages, otherwise `false`.

- Calls `C_ChatInfo.InChatMessagingLockdown` inside `pcall`. Only an exact `true` counts; errors and other values give `false`.
- Always `false` on clients without that API.

## UI

### UI.GetMouseFocus()

**Returns:** the top frame under the mouse, or `nil`.

Uses `GetMouseFoci()[1]` where `GetMouseFoci` exists, otherwise `GetMouseFocus()`. Returns `nil` on a client with neither, or when `GetMouseFoci` returns no list.
