# Testing

## Running the tests

The tests run outside the game, with a standalone Lua interpreter. From the `LibAuro` folder:

```sh
lua tests/AuroClient-1.0/run.lua
```

The output ends with a summary such as `AuroClient-1.0: 24 passed, 0 failed`. The exit code is non-zero when any test fails, so the suite can run in CI. To run every LibAuro library's tests at once, use `lua tests/run_all.lua`.

The suite is written to run on Lua 5.1 and later, but so far it has only run on Lua 5.4. WoW uses Lua 5.1, so run it on 5.1 at least once before a release.

## How it works

`tests/AuroClient-1.0/run.lua` doesn't need the game. For each client it:

1. builds a fresh global environment (a copy of the interpreter's globals);
2. adds mock client APIs for that client profile, such as `GetBuildInfo`, `C_UnitAuras` or `issecretvalue`;
3. loads `LibStub/LibStub.lua` and `AuroClient-1.0/AuroClient-1.0.lua` into that environment, using `setfenv` on Lua 5.1 or the `env` argument of `loadfile` on later versions.

Each environment is independent, so one test file can check several clients side by side.

### Client profiles

| Profile | Interface | Contents |
| --- | --- | --- |
| `RETAIL` | 120107 | `C_UnitAuras`, `C_Spell`, `C_ChatInfo` with lockdown, `GetMouseFoci`, `issecretvalue` |
| `FOREVER` | 16001 | Retail auras, mouse focus and secret values; no realm names |
| `LEGACY` | 11509, 20506 and 50504 | `UnitAura` and `GetMouseFocus` only |
| Titan (inline) | 38002 | A mixed set: the modern aura API, legacy mouse focus, no lockdown API, no secret values |

In the mocks, the string `"SECRET"` stands in for a secret value, and the global `LOCKED` controls what the lockdown API returns.

## Writing a test

```lua
test("Secret.String falls back on secret values", function()
    eq(R.Secret.String("SECRET", "?"), "?")
    eq(R.Secret.String("ok", "?"), "ok")
end)
```

- `R`, `F`, `E` and `P` are the library loaded for Retail, Forever, Classic Era and Classic Progression.
- `client(interface, globals)` loads a fresh copy for a custom profile and returns the library and its environment. Use it when a test needs special mocks or changes globals after load.
- `eq(actual, expected, message)` fails the test when the values differ.

Add tests for every client profile a change affects, including one with the API missing, so the safe fallback is covered.

## What the tests can't cover

Mocks only check that the library calls the client the way it expects. They can't confirm how real clients behave, such as which values become secret or when lockdown starts. Test those in game, on each flavor you support.
