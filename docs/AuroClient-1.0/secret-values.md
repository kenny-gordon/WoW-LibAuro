# Secret values

## What they are

Since Midnight, Retail can return some combat data to addons as **secret values**. WoW: Forever, built on the same engine, does too. An addon can pass a secret value along, for example to a Blizzard UI function that displays it, but can't inspect it. Comparing it, doing arithmetic on it, using it as a table key or concatenating it raises an error.

Whole tables can be inaccessible in the same way, for example an aura table the client doesn't want an addon to read during an encounter.

Blizzard decides which values are secret and when; it can change between patches. AuroClient doesn't try to predict or get around it. It gives you safe ways to check a value before you use it.

## The helpers

| Helper | Returns |
| --- | --- |
| `Secret.IsSecret(v)` | `true` if `v` is secret |
| `Secret.CanAccessTable(t)` | `true` if `t` is a table you can read |
| `Secret.Number(v, fallback)` | `v` if it's a readable number, else `fallback` |
| `Secret.String(v, fallback)` | `v` if it's a readable string, else `fallback` |
| `Secret.Boolean(v, fallback)` | `v` if it's a readable boolean, else `fallback` |

On Classic Era and the Classic Progression clients, which have no secret values, `IsSecret` is always `false` and the other helpers act as plain type checks. Code written with them runs everywhere.

## Patterns

### Read a value with a fallback

```lua
-- Raises an error if applications is secret:
if aura.applications > 3 then ... end

-- Safe:
if BC.Secret.Number(aura.applications, 0) > 3 then ... end
```

Pick a fallback that leads to sensible behaviour when the value is hidden. Often that's "do nothing": a fallback of `nil` and a check for it.

```lua
local spellId = BC.Secret.Number(aura.spellId)
if spellId and trackedSpells[spellId] then ... end
```

### Pass a value through without reading it

You don't need to unwrap a value just to hand it to Blizzard UI. Status bars, font strings and similar widgets accept secret values directly. Only check values you're going to inspect yourself.

### Check a table before reading fields

```lua
if BC.Secret.CanAccessTable(data) then
    print(data.name)
end
```

`Aura.ForEach` already does this for every aura it visits.

### Detect the system itself

```lua
if BC.Client.Has("SecretValues") then
    -- this client can return secret values
end
```

## Common mistakes

- **Checking after use.** `BC.Secret.Number(a + b, 0)` fails: the addition errors first. Check `a` and `b` separately.
- **String formatting.** `("%d"):format(v)` and `..` count as reading the value. Use `Secret.Number` or `Secret.String` first.
- **Table keys.** `cache[aura.spellId]` reads the value. Unwrap it first.
- **Assuming a value is always readable.** A value readable in the open world can be secret during an encounter. Test your code during a boss fight before release.
