# Auras

## One API on every client

Modern clients read auras with `C_UnitAuras.GetAuraDataByIndex`, which returns an `AuraData` table. Clients without it only have `UnitAura`, which returns a long list of values. `BC.Aura` gives you the modern form everywhere:

| Function | Use it for |
| --- | --- |
| `Aura.GetByIndex(unit, index, filter)` | One aura, any filter |
| `Aura.GetBuff(unit, index, filter)` | One helpful aura |
| `Aura.GetDebuff(unit, index, filter)` | One harmful aura |
| `Aura.ForEach(unit, filter, callback)` | Every matching aura, safely |

Full signatures are in the [API reference](api.md#aura).

## Native or adapted

When the client has `C_UnitAuras.GetAuraDataByIndex`, `Aura.GetByIndex` **is** that function: no wrapper and no overhead. Everything the client returns, secret values included, reaches you unchanged.

When it doesn't, AuroClient builds an `AuraData` table from `UnitAura`. `BC.Supports("Aura.GetByIndex")` is `true` in both cases, and `false` only on a client with neither API.

## The legacy adapter

The adapter fills these `AuraData` fields from `UnitAura`:

| Field | From `UnitAura` value |
| --- | --- |
| `name` | name |
| `icon` | icon |
| `applications` | count (`0` when the client returns `nil`) |
| `dispelName` | dispel type |
| `duration` | duration |
| `expirationTime` | expiration time |
| `sourceUnit` | source |
| `isStealable` | is stealable |
| `nameplateShowPersonal` | show personal |
| `spellId` | spell ID |
| `canApplyAura` | can apply |
| `isBossAura` | is boss debuff |
| `isFromPlayerOrPlayerPet` | cast by player |
| `nameplateShowAll` | show all |
| `timeMod` | time modifier |
| `isHelpful` | `true` if `filter` contains `HELPFUL` |
| `isHarmful` | `true` if `filter` contains `HARMFUL` |

Fields **not** available through the adapter include `auraInstanceID`, `charges`, `maxCharges` and `points`. Check for `nil` before you use them in code that must run on every client.

`isHelpful` and `isHarmful` come from the filter you pass, not from the aura. With a `nil` filter both are `false`. Use `GetBuff` and `GetDebuff`, or include `HELPFUL` or `HARMFUL` in the filter, when you need them.

## Iterating safely with ForEach

`Aura.ForEach` is the recommended way to scan auras:

```lua
local function CountMyDebuffs(unit)
    return BC.Aura.ForEach(unit, "HARMFUL|PLAYER", function() end)
end
```

What it does for you:

- **Stops at the end.** It queries index 1, 2, 3 and so on, and stops at the first index with no aura (or at 255).
- **Survives query errors.** Each query runs in `pcall`. If the client raises an error, for example on a unit token that just became invalid, the scan ends and you get the count so far.
- **Skips hidden auras.** Aura tables the client marks inaccessible are skipped and not counted. Their indices are still used, so `index` in your callback can have gaps.
- **Stops early on request.** Return `true` from the callback.

What it doesn't do:

- **Catch your errors.** An error in your callback propagates. If your callback can fail, wrap its body in `pcall` yourself.
- **Unwrap fields.** An accessible aura table can still contain secret fields. Use the [Secret helpers](secret-values.md) on any field you inspect.

```lua
BC.Aura.ForEach("target", "HARMFUL", function(aura, index)
    local remaining = BC.Secret.Number(aura.expirationTime)
    if remaining then
        remaining = remaining - GetTime()
    end
end)
```

## Performance

`ForEach` queries one aura per index and wraps each query in `pcall`. That's cheap at aura-list sizes, but if you scan many units on every `UNIT_AURA` event, consider the incremental update info that Retail passes with `UNIT_AURA` instead of full rescans.
