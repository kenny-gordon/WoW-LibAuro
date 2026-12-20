# Testing

The tests run outside the game, against mock WoW clients. CI runs them on
Lua 5.1 (the version WoW uses) and Lua 5.4 for every push and pull request.

## Running the tests

From the `LibAuro` folder:

```sh
lua tests/run_all.lua                # every library, then the docs check
lua tests/AuroComm-1.0/run.lua       # one library
```

Each suite prints a line per failing test and a summary such as
`AuroComm-1.0: 42 passed, 0 failed`, and exits non-zero on failure. A suite
loads the libraries it needs, so AuroComm's suite also loads AuroThrottle.

`run_all.lua` also runs `tests/docs.lua`, which checks that every link in the
docs works, every docs page is linked from somewhere, and the client list in
the README matches `LibAuro.toc`.

## How the mock works

`tests/harness.lua` is shared by the AuroThrottle, AuroComm, AuroCodec and
AuroEvents suites. `H.world()` builds a world with a clock, timers and any
number of clients:

- `world:client(name, files)` adds a client and loads LibStub and the given
  library files into its own environment.
- `world:step()` and `world:run(seconds)` move the clock forward, run frame
  scripts and timers, and deliver addon messages sent on the previous step:
  whispers to the target, group channels to everyone else.
- `world:fire(client, event, ...)` fires a client event, such as a lockdown
  change. `world:inject(...)` delivers a hand-made packet, for malformed-input
  tests.
- Each client has switches for lockdown, instance state, trial accounts,
  realm and build number. `H.titan()` and `H.secrets()` set up Wrath: Titan
  Reforged's API shapes and Retail's secret values.

AuroClient's suite has its own small loader in `tests/AuroClient-1.0/run.lua`,
with one profile per client family (Retail, WoW: Forever, the older Classic
clients and Titan Reforged). In its tests, `R`, `F`, `E` and `P` are the
library loaded for Retail, Forever, Classic Era and Classic Progression, and
`client(interface, globals)` loads a fresh copy with custom mocks.

## Writing a test

```lua
test("callbacks are asynchronous and report success", function()
    local world, client, T = setup()
    local ok
    T:Send("Pfx", "hello", "GUILD", nil, {onResult = function(result) ok = result end})
    eq(ok, nil, "no callback inside Send")
    world:step(); world:step()
    eq(ok, true, "callback after the send")
end)
```

`test(name, fn)` and `eq(actual, expected, message)` come from the harness.
Give every new behavior a test, and cover each client shape a change affects,
including one where the API is missing, so the fallback is tested too.

## What the tests can't show

- **Real client behavior.** The mocks follow how the clients are reported to
  behave. Transfers, receipts, rate limits and lockdown still need checking in
  game; see the [real-client validation checklist](real-client-validation.md).
- **Secret values** are mocked as objects that raise when used. The mock can't
  reproduce what the client does with a secret used as a table key or passed
  to `tonumber`, so those guards aren't exercised.
- **Coroutines.** Lua 5.4 can yield across `pcall` and metamethods; WoW's Lua
  5.1 can't. CI runs Lua 5.1, but the async code in AuroThrottle and AuroCodec
  is still worth a run in game after changing it.
