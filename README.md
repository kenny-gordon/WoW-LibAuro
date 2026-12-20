# LibAuro

[![Latest release](https://img.shields.io/github/v/release/kenny-gordon/WoW-LibAuro)](https://github.com/kenny-gordon/WoW-LibAuro/releases/latest)
[![Tests](https://github.com/kenny-gordon/WoW-LibAuro/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/kenny-gordon/WoW-LibAuro/actions/workflows/tests.yml)

LibAuro is an independent, redistributable set of World of Warcraft addon libraries for every currently playable official client: Retail (Midnight), WoW: Forever, Classic Era, Burning Crusade Anniversary, Mists Classic and Wrath: Titan Reforged. Embed only the libraries you need, or install the package as a standalone addon.

| Library | What it does | Needs |
| --- | --- | --- |
| [AuroThrottle-1.0](docs/AuroThrottle-1.0/README.md) | Queues and rate-limits addon messages; pauses during addon chat lockdown; shares bandwidth fairly with other addons | LibStub |
| [AuroComm-1.0](docs/AuroComm-1.0/README.md) | Sends messages of any size between players, with authorization, delivery reports and version checks | AuroThrottle |
| [AuroCodec-1.0](docs/AuroCodec-1.0/README.md) | Serializes and compresses Lua values, with strict limits for decoding data from other players | LibStub |
| [AuroEvents-1.0](docs/AuroEvents-1.0/README.md) | Small, frequent group events (cooldowns, states, pings) with rate limits and validation | AuroThrottle, AuroComm, AuroCodec |
| [AuroClient-1.0](docs/AuroClient-1.0/README.md) | Client detection, secret-value safety, aura iteration and addon chat lockdown checks | LibStub |

Full documentation is in [docs/](docs/README.md).

## Embedding

Copy the `LibAuro` folder into your addon, for example to `Libs/LibAuro/`. Then load LibStub and the libraries you use from your TOC, in this order:

```text
Libs\LibAuro\LibStub\LibStub.lua
Libs\LibAuro\AuroThrottle-1.0\AuroThrottle-1.0.xml
Libs\LibAuro\AuroComm-1.0\AuroComm-1.0.xml
Libs\LibAuro\AuroCodec-1.0\AuroCodec-1.0.xml
Libs\LibAuro\AuroEvents-1.0\AuroEvents-1.0.xml
Libs\LibAuro\AuroClient-1.0\AuroClient-1.0.xml
```

Leave out the lines you don't need, but always load a library after the ones it needs. If your addon already embeds LibStub, you can skip that line.

With the BigWigs packager, add LibAuro as an external in your `.pkgmeta`:

```yaml
externals:
  Libs/LibAuro:
    url: https://github.com/kenny-gordon/WoW-LibAuro.git
```

LibAuro's own `.pkgmeta` excludes `tests/` and `docs/`, so packaged copies contain only code.

Players can also install LibAuro as a standalone addon; `LibAuro.toc` loads every library.

## Supported clients

| Client | Interface |
| --- | --- |
| Retail (Midnight) | 120107 |
| Retail PTR | 120200 |
| WoW: Forever | 16001 |
| Classic Era, Season of Discovery, Hardcore | 11509 |
| Burning Crusade Anniversary | 20506 |
| Mists Classic | 50504 |
| Wrath: Titan Reforged (China) | 38002 |

Titan Reforged's exact API set isn't confirmed, so every library relies on feature detection there. None of the clients has been tested in game yet; the test suites use mock clients. Cataclysm Classic (40402) and Wrath Classic (30405) are left out: their realms have moved on to later expansions.

## Tests

```sh
lua tests/run_all.lua
```

Runs every library's offline tests against mock clients, then checks the docs. Run it from the `LibAuro` folder. See [docs/testing.md](docs/testing.md) for more.

## Releases

This repository is LibAuro's home. Download a packaged copy from
[Releases](https://github.com/kenny-gordon/WoW-LibAuro/releases): each zip
holds one `LibAuro` folder with only the code. A release is made by pushing a
tag `vX.Y.Z`; the Release workflow runs the tests on Lua 5.1 and 5.4 and
publishes the zip. Changes are listed in [changelog.txt](changelog.txt).

[AuroUI](https://github.com/kenny-gordon/WoW-AuroUI) embeds an unchanged
copy of one commit from this repository's `main` branch. Change LibAuro here
first; AuroUI then copies the new commit in, and its CI checks that the copy
matches.

## Versioning

Each library has its own LibStub version, so LibStub always uses the newest copy of each library that any addon loaded. Within a major version (`-1.0`), newer copies stay compatible with older ones; a breaking change gets a new name such as `AuroComm-2.0`.

## License

MIT. See [LICENSE.txt](LICENSE.txt).
