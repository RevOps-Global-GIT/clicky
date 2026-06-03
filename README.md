Update: April 27, 2026.

Hi there! I'm Farza, the guy that made Clicky.

The existing codebase remains open source. Tinker with it, make it yours, start a company out of it, do whatever you want I don't mind. But, for all the new stuff I'm hacking on, gonna keep it private. To get the latest Clicky, you can go [here](https://www.heyclicky.com/).

I also tweeted about this [here](https://x.com/FarzaTV/status/2043402737828962489).

Go crazy with this repo!! It's an MIT license.

# Hi, this is Clicky.
It's an AI teacher that lives as a buddy next to your cursor. It can see your screen, talk to you, and even point at stuff. Kinda like having a real teacher next to you.

Download it [here](https://www.clicky.so/) for free.

Here's the [original tweet](https://x.com/FarzaTV/status/2041314633978659092) that kinda blew up for a demo for more context.

![Clicky — an ai buddy that lives on your mac](clicky-demo.gif)

This is the open-source version of Clicky for those that want to hack on it, build their own features, or just see how it works under the hood.

## RevOps Orca desktop surface

This fork is wired for the RevOps Global Orca surface. The desktop app keeps
the native macOS menu bar, push-to-talk, screen capture, and cursor overlay,
but voice turns now route through Orca instead of a Clicky-owned Cloudflare
Worker.

The app sends the transcript plus current screen context to:

- `POST https://orca.revopsglobal.com/api/voice-turn`
- `POST https://orca.revopsglobal.com/api/realtime-session`

`/api/realtime-session` returns an OpenAI Realtime ephemeral token and session
configuration from Orca. The desktop app never ships OpenAI, Anthropic,
AssemblyAI, or ElevenLabs keys.

## Manual setup

If you want to do it yourself, here's the deal.

### Prerequisites

- macOS 14.2+ (for ScreenCaptureKit)
- Xcode 15+
- An Orca shared PIN or session bearer token for an authorized user. Prefer
  setting the shared PIN at runtime with `UserDefaults` key `OrcaSharedPIN`;
  Clicky exchanges it for a session token through `/api/auth/login` and stores
  the returned token as `OrcaSessionBearerToken`. You can still inject
  `OrcaSessionBearerToken` in `Info.plist` for local development only.

### 1. Configure Orca

The default Orca base URL is `https://orca.revopsglobal.com`. Override it with
`OrcaBaseURL` in `Info.plist` only when testing against a local Orca server.

The app authenticates to Orca with `Authorization: Bearer <token>` after the
PIN-to-session exchange. Do not commit real PINs or session tokens.

### 2. Open in Xcode and run

```bash
open leanring-buddy.xcodeproj
```

In Xcode:
1. Select the `leanring-buddy` scheme (yes, the typo is intentional, long story)
2. Set your signing team under Signing & Capabilities
3. Hit **Cmd + R** to build and run

The app will appear in your menu bar (not the dock). Click the icon to open the panel, grant the permissions it asks for, and you're good.

### Permissions the app needs

- **Microphone** — for push-to-talk voice capture
- **Accessibility** — for the global keyboard shortcut (Control + Option)
- **Screen Recording** — for taking screenshots when you use the hotkey
- **Screen Content** — for ScreenCaptureKit access

## Architecture

If you want the full technical breakdown, read `CLAUDE.md`. But here's the short version:

**Menu bar app** (no dock icon) with two `NSPanel` windows — one for the control panel dropdown, one for the full-screen transparent cursor overlay. Push-to-talk transcribes locally through Apple Speech by default, optionally through OpenAI transcription when configured, then sends the transcript + screenshot context to Orca. Orca returns text and OpenAI-generated audio. If Orca embeds `[POINT:x,y:label:screenN]` tags in its response, the desktop cursor flies to the referenced UI element across one or more monitors.

## Project structure

```
leanring-buddy/          # Swift source (yes, the typo stays)
  CompanionManager.swift    # Central state machine
  CompanionPanelView.swift  # Menu bar panel UI
  OrcaDesktopClient.swift   # Orca voice-turn and Realtime-session client
  OverlayWindow.swift       # Blue cursor overlay
  BuddyDictation*.swift     # Push-to-talk pipeline
CLAUDE.md                # Full architecture doc (agents read this)
```

## Contributing

PRs welcome. If you're using Claude Code, it already knows the codebase — just tell it what you want to build and point it at `CLAUDE.md`.

Got feedback? DM me on X [@farzatv](https://x.com/farzatv).
