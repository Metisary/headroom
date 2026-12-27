---
title: Muse usage comes from the official Muse Code CLI's no-turn usage --json read
date: 2026-12-12
category: provider-integration
module: HeadroomCore/MuseUsageSource
problem_type: integration_feasibility
component: provider_probe
tags: [muse, meta, muse-code, cli, usage, json, no-turn, sign-in]
---

# Muse Code CLI usage feasibility

## Decision

Meta Muse (the Muse Code CLI) is feasible as a Headroom subscription provider, off by default
and single-account. Headroom runs the official CLI's read-only allowance command and parses the
one JSON object it prints:

```
muse usage --json
```

`muse usage` is documented by its own help as "Show your subscription allowance (no model
turn)". Headroom never runs `muse exec`, a prompt, `serve` or the MSP host, never calls
`api.meta.ai` itself, and never reads Muse's credential file. Sign-in is `muse login` in
Terminal; Headroom only watches the wrapper's exit marker.

Each claim below is marked: (live) was observed with the real CLI on the contributor's Mac,
(source) comes from the CLI's help, its exported wire schema or its launcher script, and
(synthetic) is a fixture that the CLI did not print as-is.

## Verified build

- Muse Code **1.4.28** (`muse --version` prints `Muse Code 1.4.28 (1.4.28-R10562.1)`) (live).
  **1.5.0** (`1.5.0-R11039.1`) gave the first populated reply on 2026-12-16 (live).
  `muse` in `~/.local/bin` is a bash launcher that `exec`s `muse-bin-<version>` (source).
- `usage` arrived in 1.4.13 (source). Headroom's floor is **1.4.28**, the oldest version whose
  JSON behaviour was observed (`MuseCLIUsageSource.minimumVersion`). Below it the read is refused
  before `usage` runs and the card reads "Muse usage needs Muse Code 1.4.28 or newer" with
  **Update Muse Code**, as OpenCode does.
- Every read runs `--version` first; nothing is memoized. The launcher picks its binary from its
  own version file, so the launcher's path and modification date say nothing about the version
  that will answer.

## How a read runs (as built)

- `MuseCommand` is a closed set: `--version` and `usage --json`. Keep it closed.
- Every spawn starts from the inherited environment with `META_API_KEY` and every `MUSE_*`
  removed (including `MUSE_AUTH_PATH`), then sets `MUSE_NO_AUTO_UPDATE=1`, `MUSE_LOGIN=0` and the
  login-shell PATH (`MuseCLI.environment`). `META_API_KEY` would answer for a pay-as-you-go key
  instead of the account (reason `api_key`); the launcher self-updates up to hourly without
  `MUSE_NO_AUTO_UPDATE`; and on an auth denial it may start a browser device-code login when
  stderr is a TTY unless `MUSE_LOGIN=0` (source). `XDG_CONFIG_HOME` is removed too, in the reads
  and in the sign-in and reset scripts: it moves the credential, and Headroom's value and the
  Terminal shell's can differ, so a reset could sign out one login while the check reads
  another. Everything uses the `HOME` default. A user who sets `XDG_CONFIG_HOME` for their own
  Muse use signs in once more through Headroom.
- Working folder `~/Library/Application Support/Headroom/MuseProbe`, stdin `/dev/null`, a 50 s
  deadline (generous so a token refresh inside the launcher is never killed mid-write), a 64 KB
  stdout cap, and the process group killed at the deadline. The lane is `serial("muse-cli")`.
- `CLIVersionReader` (feedback diagnostics) runs `--version` with the same environment and folder.

## What the CLI prints

Classified from the exit status, stdout and one pinned stderr line (`MuseUsageClassifier`):

| Reply | Exit | Headroom |
|---|---|---|
| `{"allowance":null,"reason":"server_sent_no_usage","hint":…,"schemaVersion":1}` (live) | 0 | A `.live` snapshot with both rows unavailable, "No data from Muse" |
| stderr `muse usage: not logged in: run \`muse login\` first`, empty stdout (live) | 1 | Signed out (`museSignedOut`), shared Sign In |
| `reason: no_allowance` (source) | 0/1 | Transient, "will retry"; not read as "no subscription" until seen live |
| `reason: api_key` (source) | 0/1 | Transient; cannot happen on Headroom's own spawn, which clears `META_API_KEY` |
| an unknown reason with no allowance | 0/1 | Transient |
| populated `allowance` (live, 1.5.0) | 0 | `.live` with Session and Weekly rows |
| unknown `schemaVersion`, undecodable JSON, over the cap | any | `.decode`, ordinary backoff (no sticky stop: the read spends nothing) |
| timeout, spawn failure, any other exit | — | Transient |

The signed-out reply was checked with an empty `XDG_CONFIG_HOME`, no TTY and `open` shimmed:
exit 1, empty stdout, that one stderr line, no files written and no browser, with `MUSE_LOGIN`
set or unset (live). An empty config home did not fall back to the default login (live).

### The populated shape

Captured from 1.5.0 on 2026-12-16 (live, fixture `muse-usage-populated-live`, tier id replaced):

```
{ asOfMs, source: "mint", tier, window { usedPercent, resetsAtMs },
  weekly { usedPercent, resetsAtMs } }
```

It is the envelope's `allowance` member, with `hint` and `reason` null. It differs from the CLI's
exported wire schema (`muse schema generate-ts`, type `SubscriptionUsage`), which has
`observedAtMs` instead of `asOfMs` and `source`, and requires `window.windowDurationMins`
(source). The parser reads both; `muse-usage-populated-synthetic` pins the schema's form. Two
reads 48 s apart with no turn between moved `asOfMs` by 48 s and left both resets alone (live),
so a reply is a fresh server reading, not a cached one, and needs no age guard.

Both windows read 0% used in that capture. A non-zero reading has not been seen live (BUGS.md).
Mapping (`MuseProvider`):

- `window` is the 5-hour window when `windowDurationMins` is missing or 300, otherwise
  `.other("Session")`. The schema calls it "the provider's 5-hour-class block" (source), and the
  live reset was 2 h 36 min away.
- `weekly` is the weekly window. `resetsAtMs` is a genuine scheduled reset.
- `usedPercent` above 100 is kept as over quota. A window whose reset has passed is unavailable.
  Its reset reason is `.elapsed`, so the meter and `--probe-muse` show "No current reading".
- Live windows carry no per-window `observedAt` (the Copilot precedent): the footer would
  otherwise age from the reply's own time. `asOfMs` (or `observedAtMs`) is decoded for
  `--probe-muse` only.
- `tier` is an id, not a display name, so there is no plan label. A display name exists only in
  the experimental `usage/refresh`, which Headroom does not call.

## "No data" is not "unused"

On 2026-12-12 the contributor's subscription was exhausted until 2026-12-14 00:00 UTC, yet
`muse usage --json` still returned `server_sent_no_usage` (live). So an empty reply can coexist
with 100% used, and Headroom must never show it as 0% used. It shows the unavailable rows
("No data from Muse"), never a number.

### Continuity for empty replies

`UsageContinuityPolicy.mergedSnapshot` has one Muse-only branch, its first statement:

- **Empty reply with a keepable prior.** The prior goes through
  `snapshotByRetainingValidWindows(reason: .transient("No usage reported"))`. A window counts as
  kept only if the output has an explicit `observedAt` or a `.stale(observedAt:)` stamp. If none
  is kept, the fresh snapshot wins. Otherwise the retained snapshot (`.stale`, the prior
  `capturedAt`, so "Last read" never advances) is returned, plus the fresh unavailable row for
  every role (session or weekly) the retained windows lack. After the session reset the session
  shows "No data from Muse" beside the stale weekly reading. When both have reset the fresh
  snapshot wins.
- **No carry from a permanent state.** When the fresh reason `isPermanent` (signed out, update
  required, CLI missing, any future permanent state), the merge keeps no windows, so a later
  timeout or empty reply cannot bring old numbers back.
- **Setup.** While the account's setup handoff awaits its final refresh
  (`finalVerificationCompletion(for:) != nil`, passed in by `UsageStore.merge`), the branch
  returns the fresh snapshot, for empty replies and transient failures alike: the sign-in may be
  a different account.

The scheduler judges the raw provider result, so an empty reply is a lane success with no
backoff. Fresh unavailable rows reuse the prior same-role row's `since` and kind, so repeated
empty replies keep one phone-key fingerprint and the saved menu-bar window choice. A retained
reading is not live in the menu bar and never fires a reminder.

## Sign-in

- **Sign In** runs `muse login` in Terminal through `SetupSessionCoordinator`, exit-signalled
  with the 5-minute timeout (the OpenCode pattern). The script clears `META_API_KEY` and every
  `MUSE_*` like a read, but never sets `MUSE_LOGIN=0`, which would stop the login it asks for.
- **Sign Out & Set Up Again** runs `muse logout` then `muse login`, behind
  `BuiltInSignInConfirmation`: it changes the machine's default Muse Code login, which Terminal
  uses too. A plain Sign In asks nothing, because it only signs in a signed-out CLI.
- A signed-out final check closes the handoff as `closedBeforeSignIn`.

## Accounts

Single account. An empty `XDG_CONFIG_HOME` reads signed out without falling back (live), which
makes it the candidate for extra accounts, but nobody has proven that `muse login` under a
scratch config home writes its credential there and that two homes read their own accounts.
`MUSE_AUTH_PATH` appears in the launcher only, not in `muse-bin` strings (live), so it is not a
candidate unless the binary is shown to honour it. Extra accounts are a separate change.

## Parity exceptions

- Single account (above).
- No API spend row: `META_API_KEY` billing is a different allowance.
- No plan label: `tier` is an id.
- No default-login identity: the read carries no account, so a `muse logout && muse login` to
  another account between two polls is not seen (BUGS.md).

## Prior art

T3 Code's Muse driver never polls: it reads usage only from the `usage/changed` notification of
a Muse session running inside T3, and parses a 429 refusal's "resets at" text, which needs a model
call. Headroom's `muse usage --json` read works with no session running and spends nothing.

## Re-diagnose

`swift run Headroom --probe-muse` prints the parsed windows or the outcome name only, never the
raw reply. Demos, harnesses and the XCTest host never start `muse`
(`AppComposition.usesInertMuse`); `--demo muse-no-reading` poses the empty reply.

## Still open

See BUGS.md "Muse: live checks still open".
