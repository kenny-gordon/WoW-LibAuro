# Client detection

## Flavors

`BC.Client.flavor` groups clients by how much their APIs have in common. It's chosen from the interface number returned by `GetBuildInfo()`:

| Interface range | Flavor | Current clients (December 2026) |
| --- | --- | --- |
| 100000 and up | `RETAIL` | Retail (Midnight), 120107; Retail PTR, 120200 |
| 16000 to 19999 | `FOREVER` | WoW: Forever, 16001 |
| Below 20000, except the Forever range | `CLASSIC_ERA` | Classic Era, 11509 (also Season of Discovery and Hardcore) |
| 20000 to 99999 | `CLASSIC_PROG` | Burning Crusade Anniversary, 20506; Wrath: Titan Reforged (China), 38002; Mists Classic, 50504 |

Because flavors come from ranges, new patches inside a flavor need no library update.

### Why Forever is its own flavor

WoW: Forever reports an interface number in the 1.x range, but its client is built on the modern engine. It has secret values and other Midnight-era APIs, and it handles character names without realm suffixes. Treating it as Classic Era would be wrong on all three counts.

### Which check to use

Prefer **feature checks** over flavor checks. A flavor tells you roughly what to expect; `Client.Has` tells you what is actually there.

```lua
-- Fragile: assumes every Retail patch has the API, and no other client does
if BC.Client.isRetail then C_Something.DoThing() end

-- Robust
if BC.Client.Has("C_Something.DoThing") then C_Something.DoThing() end
```

Use flavor checks for things no API check can answer, such as game rules that differ between Retail and Classic, or for display text.

## Feature checks

`BC.Client.Has(path)` accepts any dotted path into the global table:

```lua
BC.Client.Has("C_EncodingUtil")                -- the namespace exists
BC.Client.Has("C_Spell.GetSpellName")          -- the function exists
BC.Client.Has("Enum.AddOnRestrictionType")     -- the enum exists
BC.Client.Has("SecretValues")                  -- special name: issecretvalue exists
```

### Caching

A `true` answer is cached and returned immediately on later calls. A `false` answer is not cached: some Blizzard APIs only appear once a load-on-demand Blizzard addon loads, so a later check can succeed.

A negative check costs one table walk, so cache it yourself if you call it in a hot path:

```lua
local hasNative = BC.Client.Has("C_EncodingUtil")
```

## Player names

Addon messages report the sender as `Name-Realm` on Retail and the Classic clients, with the realm in its normalized form (no spaces or hyphens). `BC.Client.NormalizeName` turns a name into that form so you can compare it with a sender:

```lua
BC.Client.NormalizeName("Thrall")                -- "Thrall-YourRealm"
BC.Client.NormalizeName("Thrall-Argent Dawn")    -- "Thrall-ArgentDawn"
```

On **Forever**, names are returned unchanged and no realm is added, matching how that client reports senders.

Things to know:

- The name is split at its **first** hyphen. Character names can't contain hyphens, so everything after it is the realm.
- When the player's realm isn't available yet (very early in loading), a bare name is returned unchanged.
- Empty strings and non-strings return `nil`.

## Version fields

`Client.version`, `Client.build`, `Client.date` and `Client.interface` are the four values of `GetBuildInfo()`. `build` is converted to a number; the others are as the client returns them. Use `interface` for numeric comparisons:

```lua
if BC.Client.interface >= 120100 then
    -- 12.1 or later
end
```
