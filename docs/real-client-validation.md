# Real-client validation checklist

The offline suites use mocked WoW clients. They do not establish that the
current client APIs, chat routing, lockdown events or delivery behavior work
in game. Complete and record these checks on real clients. None has been done yet.

## Setup and package

- [ ] Install LibAuro standalone and confirm its TOC loads without Lua errors.
- [ ] Embed only the libraries required by a small test addon and confirm the
  documented load order works.
- [ ] Load two addons that embed LibAuro and confirm LibStub selects the newest
  library copies without duplicate callbacks or lost queued work.
- [ ] Package through the documented addon packager; confirm code and LibStub
  are included and docs/tests are excluded as intended.
- [ ] Record client name, interface/build, addon version and test result.

## Messaging

- [ ] Whisper two authorized clients; verify message type, payload, sender and
  channel in the receiving callback.
- [ ] Send a whisper with a receipt; verify completion reports `received`.
- [ ] Test `GUILD`, `OFFICER`, `PARTY`, `RAID` and `INSTANCE_CHAT` with eligible
  characters in each corresponding chat context. `OFFICER` requires an
  officer-rank sender; `INSTANCE_CHAT` requires an instance group.
- [ ] Verify non-whisper routes reject a target and whispers require one.
- [ ] Send with `{channel = "GROUP"}` in a party, a raid and a dungeon-finder
  group; confirm it arrives as `PARTY`, `RAID` and `INSTANCE_CHAT`.
- [ ] Send a multi-packet transfer and a larger transfer; verify ordering,
  reassembly, progress callbacks and completion on both clients.
- [ ] Publish a small AuroEvents value over `OFFICER` and `INSTANCE_CHAT`;
  verify the event value and context arrive once.
- [ ] Exercise the `RegisterComm` / `SendCommMessage` helpers; verify their
  LibAuro message/context callback shape and optional authorization behavior.
- [ ] Confirm a client with no registered endpoint, or an endpoint that denies
  the sender, does not deliver messages to application handlers.

## Lockdown, limits and failure paths

- [ ] Queue traffic before and during a chat-lockdown period; confirm it pauses
  and resumes after the restriction ends.
- [ ] Set a deadline that expires during lockdown; verify the documented
  `E_LOCKDOWN` result.
- [ ] Check restricted-account behavior on a client/account where the
  restriction applies, and confirm the surfaced error.
- [ ] Exercise cancellation, offline whisper targets, oversized input and
  client throttling; verify each reports an explicit failure.
- [ ] Test a mixed-party scenario with clients on different supported
  expansions and confirm compatible routing and payload handling.

## Client matrix

Record a separate result for each tested client/interface. Do not copy a
result from one client to another.

| Client/interface | Build | Result / notes |
|---|---|---|
| Retail (120107) | | Not tested |
| Retail PTR (120200) | | Not tested |
| WoW: Forever (16001) | | Not tested |
| Classic Era (11509) | | Not tested |
| Burning Crusade Anniversary (20506) | | Not tested |
| Mists Classic (50504) | | Not tested |
| Wrath: Titan Reforged (38002) | | Not tested; API set unconfirmed |
