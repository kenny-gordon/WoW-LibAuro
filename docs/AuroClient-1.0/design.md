# Design and scope

## Rules

AuroClient follows these rules, and changes to it should too:

1. **One dependency: LibStub.** No other libraries.
2. **No side effects.** No frames, events, SavedVariables or hooks. Loading the library changes nothing about the game or other addons.
3. **Never touches Blizzard globals.** Everything lives on the library table. The library never adds, replaces or hooks a global function, so it can't taint Blizzard code or break another addon's assumptions.
4. **Native first.** Where the client has the modern API, the library hands you that API itself, or calls it directly, with no extra layer.
5. **Resolved at load.** Which implementation each helper uses is decided once, when the library loads. `Client.Has` is the exception: it checks again until it gets a positive answer.
6. **Never raises for missing APIs or odd input.** A helper the client can't support returns `nil`, `false` or `0`, and so does a helper given input it can't use, such as a secret name or a non-string path. The one exception is a programming mistake no fallback can hide: `Aura.ForEach` without a callback raises an error naming the problem.
7. **Safe to upgrade.** When a newer copy loads, it reuses the existing module tables and fills them in again, so references addons already hold see the new code.

## Capabilities

`BC.Supports("Module.Func")` tells you whether a helper is backed by a real client API. Use it when the safe fallback isn't good enough, for example to hide a feature rather than show empty data:

```lua
if not BC.Supports("Aura.ForEach") then
    MyAddon.auraPanel:Hide()
end
```

The full list of names is in the [API reference](api.md#bcsupportsname).

## What's left out, and why

Some namespaces used to differ between clients, so compatibility libraries wrapped them:

- `C_AddOns`
- `C_Container`
- `C_Spell`
- `C_Item`
- `C_CurrencyInfo`
- `BackdropTemplate`

They exist on Retail, Forever, Classic Era, Burning Crusade Anniversary and Mists Classic, so call them directly there. A wrapper would only add a layer and something to keep up to date.

**Wrath: Titan Reforged** hasn't been confirmed. It's built on Wrath Classic, and its client has already removed some older globals, so don't assume either the old or the new API. Guard calls with `BC.Client.Has("C_Container.GetContainerItemInfo")` and similar. If a gap turns up, a wrapper for that namespace would be in scope (see [Adding a helper](#adding-a-helper)).

AuroClient also deliberately does **not**:

- add config UI, minimap buttons or saved settings;
- recreate game mechanics a client lacks;
- get around taint, secret values or lockdown;
- send addon messages. Use [AuroThrottle-1.0](../AuroThrottle-1.0/README.md) or [AuroComm-1.0](../AuroComm-1.0/README.md) for that.

## Versioning

The LibStub name is `AuroClient-1.0`.

- **MINOR** (the number in the source, currently `1`) goes up with every release. LibStub loads the copy with the highest MINOR, whichever addon shipped it, so a newer copy must stay compatible with code written against any older `1.x` copy.
- **MAJOR** (`-1.0` in the name) changes only for a breaking change, and a new MAJOR is a separate library that can load alongside the old one.

In practice:

- Adding a function or module, or a new name to `Supports`: allowed in a MINOR release.
- Changing a function's parameters, return values or error behaviour: needs a new MAJOR.
- Removing a function: needs a new MAJOR.

Bump MINOR for every change that ships. If two different builds carry the same MINOR, LibStub can't tell them apart and keeps whichever loaded first.

## Adding a helper

Before adding something, check that it:

1. still differs between current clients, or is made unsafe by Midnight;
2. can't be written as a one-line fallback in the calling addon;
3. follows the rules above.

Then resolve the implementation at load, register it in `supported` if it depends on a client API, give it a safe fallback, add tests for every client profile, and document it in [api.md](api.md).
