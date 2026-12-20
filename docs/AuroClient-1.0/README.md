# AuroClient-1.0 documentation

AuroClient-1.0 is part of [LibAuro](../README.md). It is a small LibStub library for World of Warcraft addons that run on more than one client: Retail (Midnight), WoW: Forever, Classic Era and the Classic Progression clients. It covers the few things that still differ between those clients, and the things Midnight made unsafe.

## Guides

| Page | What it covers |
| --- | --- |
| [Getting started](getting-started.md) | Embedding the library, loading it, and a first working example |
| [API reference](api.md) | Every public field and function: signature, parameters, return values and error behaviour |
| [Client detection](client-detection.md) | Flavors, interface ranges, feature checks and player names |
| [Secret values](secret-values.md) | Handling combat values that Retail and Forever can hide from addons |
| [Auras](auras.md) | Reading auras the same way on every client, safely |
| [Addon chat lockdown](chat-lockdown.md) | Detecting when the client blocks addon messages, and what to do about it |
| [Design and scope](design.md) | The rules the library follows, what it leaves out, and versioning |
| [Testing](testing.md) | Running the offline test suite and writing new tests |

## At a glance

```lua
local BC = LibStub("AuroClient-1.0")

if BC.Client.isRetail then
    -- Retail-only code
end

local stacks = BC.Secret.Number(aura.applications, 0) -- 0 if the value is secret

BC.Aura.ForEach("player", "HELPFUL", function(aura)
    print(aura.name)
end)

if BC.Chat.InLockdown() then
    -- queue addon messages instead of sending them
end
```

## Modules

| Module | Purpose |
| --- | --- |
| `Client` | Which client is running, whether an API exists, and player-name normalization |
| `Secret` | Checks and fallbacks for secret values |
| `Aura` | One aura API with the modern `AuraData` shape on every client |
| `Chat` | Addon chat lockdown state |
| `UI` | The frame under the mouse |

`BC.Supports("Module.Func")` reports whether a helper has a native implementation on the running client. See [Design and scope](design.md#capabilities).

## Supported clients

LibAuro covers every currently playable official client: interfaces 11509, 16001, 20506, 38002, 50504, 120107 and 120200 (see the [framework README](../../README.md#supported-clients) for the client names, and [Client detection](client-detection.md#flavors) for how AuroClient classifies each one). None has been tested in game yet; the test suites use mock clients.

**Wrath: Titan Reforged (38002) is unconfirmed and mock-tested only.** Its API set isn't known, so every AuroClient helper decides from the APIs actually present, not from the flavor. The tests use a mixed mock set: the modern aura API, the older mouse-focus function, no lockdown API and no secret values. On Titan, check `BC.Supports(...)` and `BC.Client.Has(...)` before relying on a helper or on namespaces such as `C_Container`.
