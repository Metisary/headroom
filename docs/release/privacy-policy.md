# Headroom Privacy Policy

Source for `headroom.zantos.co/privacy` (`app/headroom/privacy/page.tsx` in `headroom-site`).
The 1.5 sync disclosure was published through headroom-site PR #10; the Copilot and feedback disclosures through headroom-site PR #19.
The Direct sync disclosure is not published yet; publish it to headroom-site before the release that ships Direct sync.

**Effective December 1, 2026**

Headroom shows how much of your AI-subscription usage remains. The Mac and iPhone apps have **no analytics or telemetry**. This policy explains
how they read and sync usage data, and what this website measures.

## What Headroom does with data

- **No collection.** Headroom has no analytics, no telemetry, no crash reporting,
  no advertising, and no third-party SDKs. We never see your usage, your identity,
  or your device.
- **Usage data is read locally, on your Mac.** For each supported tool (Claude, Codex,
  Cursor, Grok, GitHub Copilot, OpenCode, Antigravity, and Muse), the Mac app reads usage locally, either by driving the tool's
  official command-line tool or by reading its local sign-in file, then queries that
  tool's provider with your own credentials. Requests go directly from your Mac to the
  provider. They never pass through us.
- GitHub Copilot usage comes from files on your Mac. If you turn Copilot on, Headroom
  scans the session logs the official Copilot command-line tool writes on your Mac, and
  asks that tool, on your Mac, for your monthly allowance. Those logs also hold your
  prompts and the output of the tools Copilot ran. Headroom decodes only the usage records
  in them and keeps no prompt or tool content. Nothing from the logs leaves your Mac except
  the resulting usage figure, which reaches your iPhone only if iPhone sync is on.
- OpenCode usage comes from the OpenCode command-line tool's own usage read. If you turn
  OpenCode on, Headroom runs that official tool on your Mac and reads the usage it prints; the
  tool makes the request to OpenCode with your own sign-in. Headroom reads no OpenCode
  credential and keeps nothing from that output except the usage meters (and whether the
  workspace has a Go plan), which reach your iPhone only if iPhone sync is on. The output also names
  your OpenCode workspace (its ID, name and web address); Headroom neither stores nor shows any
  of them. Like any run of the tool, each check of your default OpenCode setup adds an entry to
  the log OpenCode keeps on your Mac.
- Antigravity usage comes from the Antigravity command-line tool's own answers. If you turn
  Antigravity on, Headroom runs that official tool (`agy`) on your Mac and asks it only for its
  `/usage` answer, which uses no model and spends no quota; the tool makes the
  request to Google with your own sign-in. Headroom reads no cookie or Keychain item and not the
  sign-in of your main Antigravity account, and keeps nothing from that answer except the quota
  meters and their reset times, which reach your iPhone only if iPhone sync is on. When you add another Google account in Headroom, the tool saves that account's
  sign-in in Headroom's own folder on your Mac; Headroom reads only the account's email from that
  file, to name the account, and nothing else in it. Headroom does
  not keep what the tool prints to its error output; it only watches it for the sign-in prompt.
  Each check starts any MCP servers configured in Antigravity and adds local log files that can
  include your account email. These are the CLI’s processes and files; Headroom does not read
  those logs. If signed out, Headroom keeps the CLI from opening a Google sign-in page, stops
  the check, and checks again only when you ask (Refresh, Try Again or a sign-in through Headroom).
- Muse usage comes from Meta's Muse Code command-line tool's own allowance read. If you turn
  Muse on, Headroom runs that official tool (`muse usage --json`) on your Mac, which uses no
  model and spends no allowance; the tool makes the request to Meta with your own sign-in.
  Headroom reads no Muse credential and keeps nothing from that output except the allowance
  meters and their reset times, which reach your iPhone only if iPhone sync is on.
- Colab GPU balance is optional and off by default. If you turn on "Show Colab GPU balance",
  Headroom runs Google's official Colab command-line tool (`colab usage`) on your Mac after each
  Antigravity check; the tool makes the request to Google with your own Colab sign-in. Headroom
  reads no Colab credential or Keychain item, does not keep what the tool prints to its error
  output, and keeps only the compute-unit balance and Colab's report of running runtimes and
  their hourly rate. If you type a billing day for an account, Headroom stores it on your Mac to
  count the days to your next monthly grant. With iPhone sync on, the balance in whole units and
  the next refill date reach your iPhone; the running report stays on your Mac. Like any run of
  the tool, it may check the Python package index (PyPI) for a newer version of itself.
- **API spend is optional and off by default.** If you enable it, the reporting
  keys you enter are stored in the macOS Keychain on your Mac and used only to call
  the providers' official cost endpoints directly.
- **iPhone and iPad sync uses your iCloud, not our servers.** When "Sync usage to
  iPhone" is on, Headroom for Mac writes a summary to iCloud key-value storage in your
  own Apple account, and the iPhone and iPad app, its widgets and Siri read it. The
  summary holds account names you chose, plan names, usage, reset times, API spend,
  any Colab GPU balance and next refill date you show on your Mac, display choices,
  check-now requests, a random ID for your Mac and for each iPhone or iPad, and one more random ID that lets the app check its saved data belongs to the iCloud
  account signed in now. Provider sign-in credentials and API keys are never part of this
  summary. iCloud key-value data is not end-to-end encrypted.
- **Direct sync is optional, off by default, and never uses our servers.** If you turn on
  "Share over Tailscale" in Headroom for Mac's Settings and pair an iPhone or iPad with its one-time code, Headroom for
  Mac serves the same summary straight to that device, for every account, with your Mac's
  name and Headroom version. Your Mac keeps each paired device's name, model, pairing time,
  last contact and a hash of its access token; the device keeps the token in its Keychain and
  the last summary for its widgets. Over Tailscale the connection is encrypted by Tailscale.
  If you also turn on "Allow local network (Wi-Fi)", the summary and the token travel
  unencrypted over that Wi-Fi network, so leave it off on public or shared networks. Provider
  sign-in credentials and API keys are never served. Removing a paired device on your Mac, or
  choosing "Forget this Mac" on the device, ends its access.
- **Update checks.** The Mac app checks `headroom.zantos.co` for new versions using
  the standard Sparkle framework. This is an ordinary HTTPS request for a version
  file; no personal information or system profile is sent.

- **Feedback you email us.** "Send Feedback" in the Mac and iPhone apps opens an email in
  your own mail app, addressed to support@zantos.co. Headroom sends nothing itself. You see
  the whole email first and can change or delete any of it, including the optional
  diagnostics: app, operating system and command-line tool versions, and each account's
  status, never your email, account names or sign-in details. When you send it, we receive
  what you wrote and your email address. Reports are kept in Linear, our issue tracker, and
  AI tools may help us sort them. To have a report deleted, email the same address.

## Your choices

- **Everything is a switch.** Widget sharing and iPhone sync are opt-in switches in
  Headroom's settings. Turning them off stops the corresponding data flow immediately.
  Turning off "Sync usage to iPhone" also removes the synced account data from iCloud;
  only a note that sync is off, with your Mac's random ID, and the random iCloud ID stay. Data left in an iCloud
  account you signed out of stays there until you sign back in to it and turn sync off.

## This website

- **The website counts visits; the app does not.** headroom.zantos.co uses PostHog and
  Vercel Analytics to see which pages are visited, what gets clicked, and how many people
  download Headroom, including the rough country a download comes from. This covers the
  website only. The app never reports to either service.

## Contact

Questions about this policy: **kyle@zantos.co**

We will update this page if the app's behavior ever changes, and the effective date
above will change with it.
