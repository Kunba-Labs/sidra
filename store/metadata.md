# App Store metadata

The text of the listing. `ruby tools/asc.rb notes <version> [ios|vision]` sends it to App Store Connect. The name, the subtitle and the
privacy policy URL belong to the app, so both platforms share them. Apple Vision Pro has its own promotional text and
description; the keywords and URLs are the same.

## Name

Sidra: herdr & SSH

## Subtitle

Always Be Coding

## Category

DEVELOPER_TOOLS

## Promotional text

Run Claude Code and Codex in herdr on your own machine. Answer them from your iPad or iPhone, with a tap or with your voice.

## Description

Work with your coding agents from your iPad and iPhone. Claude Code, Codex and other agents run in herdr on your Mac or Linux machine. Sidra opens herdr over SSH and shows its spaces and tabs as chips. A dot on each space shows the state of its agent: working, waiting for you or done.

HERDR
• Open herdr in a terminal tab and switch spaces and tabs with chips.
• Read an agent's question on a card and tap an answer to send it.
• See the number of working and waiting agents on all your machines in the title bar.
• Send one prompt to several agents at once.
• Your agents keep running on the machine when your iPad sleeps.

VOICE
• Hold the mic key and dictate a prompt. The speech stays on your device.
• Start the voice assistant and ask for the status of each agent.
• Hear an agent's question and say "one" or "two" to pick the answer.
• The voice assistant is optional. You enter your own OpenAI key and accept a consent screen before the first session.

SSH HOSTS
• Open a terminal on any machine you reach over SSH. Sidra uses mosh on hosts that have it.
• The terminal uses libghostty-vt from Ghostty.
• Store your SSH keys in the Keychain, or create a key in the Secure Enclave.

SUBSTRATE
• Sign in to Substrate and read a summary of every Claude Code and Codex turn.
• Approve the requests that your testers send to your agents.
• Answer waiting agents from the title bar.

PIPELINES
• See the GitLab and GitHub pipelines of your projects, newest first.
• Open a failed job to read its log.

NEWS AND CHESS
• Read Hacker News in HackerTab, with the comments first.
• Play chess against the engine in Sidra, on your device.

Every tab is a card in one workspace. Split a card, make it full screen, or open a second window on iPad.

Sidra is free and open source under the Apache 2.0 license. You need no account, and Sidra has no tracking. Use Tailscale to reach your machine at home and away.

Source: github.com/Kunba-Labs/sidra

## Promotional text (Vision Pro)

Run Claude Code and Codex in herdr on your own machine. Open each agent in its own window on Apple Vision Pro, and answer with a tap or with your voice.

## Description (Vision Pro)

Work with your coding agents in windows on Apple Vision Pro. Claude Code, Codex and other agents run in herdr on your Mac or Linux machine. Sidra connects over SSH and shows the herdr spaces in a list. A label on each space shows the state of its agent: working, waiting for you or done.

SESSIONS
• See the herdr spaces on all your machines in one list.
• Open a space in its own window, and place the windows around you.
• Switch a window between the terminal and a chat view with larger text.
• Read an agent's question on a card and tap an answer to send it.
• Pinch and drag to scroll the terminal.
• Your agents keep running on the machine when you take the headset off.

VOICE
• Start the voice assistant and ask for the status of each agent.
• Hear an agent's question and say "one" or "two" to pick the answer.
• Ask for a space by name to open its window.
• The voice assistant is optional. You enter your own OpenAI key and accept a consent screen before the first session.

APPS
• See the GitLab and GitHub pipelines of your projects, and read the log of each failed job.
• Read Hacker News in HackerTab, with the comments first.
• Play chess against the engine in Sidra, on your device.

Your SSH keys stay in the Keychain. Sidra is free and open source under the Apache 2.0 license. You need no account, and Sidra has no tracking. Use Tailscale to reach your machine at home and away.

Source: github.com/Kunba-Labs/sidra

## What's New (1.0.1)

- Open Rex in a tab.
- Search the project grid.
- Open files up to 25 MB in chat.
- See pictures in the text view.
- Answer plan questions one step at a time.
- The voice line shows its project.
- The swipe keyboard shows the word you typed.
- Settings shows the build number.

## Keywords

herdr,ssh,mosh,terminal,claude,codex,agent,gitlab,github,pipelines,tmux,shell,voice,tailscale,coding

## Support URL

https://github.com/Kunba-Labs/sidra/issues

## Marketing URL

https://kunba.nl/sidra/

## Privacy policy URL

https://kunba.nl/sidra/privacy

## Review notes

Screen recording: attached (sidra-ipad-demo.mp4). It was made in the iPad simulator with a demo build. That build is the same app, with made-up data in place of a real machine, so that no private code or hosts show.

Purpose and audience: Sidra is for software developers who run coding agents (Claude Code, Codex) on their own Mac or Linux machine in herdr, an open-source terminal workspace. Agents often stop and wait for an answer. Sidra lets the developer see which agents work, wait or are done, and answer them from an iPad, an iPhone or Apple Vision Pro, away from the desk. It also opens SSH terminals and shows GitLab and GitHub pipelines.

Setup: Sidra has no account, no login and no paid content. To use the main features, add an SSH host (Settings > SSH hosts, or + > SSH host) with a user name and a password or the key that Sidra makes. Then tap + > herdr to open herdr on that machine. Any SSH server you can reach works. Without a machine: + > HackerTab and + > Chess work with no setup.

Apple Vision Pro: the same app. The first window lists the herdr spaces of each machine and the apps. Tap the plus button to add a machine, then tap a space to open it in its own window. Without a machine: HackerTab and Chess in the Apps list work with no setup.

Substrate: the Substrate tab is optional and Sidra works without it. Substrate is a separate service with its own sign-in by email code, where a developer approves the requests that testers send to the agents. Sidra has no account of its own.

External services: SSH to the user's own machine (Citadel/SwiftNIO SSH). herdr, which the user runs on their own machine. Substrate (substrate.gliph.sh), an optional service with its own sign-in. The GitLab and GitHub APIs, with a token the user enters. The Hacker News API (hacker-news.firebaseio.com, hn.algolia.com). Apple's on-device speech recognition for dictation, and an optional Whisper speech model that the user can download from Hugging Face (it then runs on the device). There is no server run by us and no analytics; the agents run on the user's machine.

Voice assistant and OpenAI (guideline 5.1.2): the voice assistant is optional and off until the user enters their own OpenAI API key (Settings > Voice). Before the first session a consent screen names OpenAI and the data sent: microphone audio, typed text and the terminal text of the user's agents. No session starts before the user taps "Agree and start". The data goes to OpenAI under the user's own account; we receive none of it. To test it, enter an OpenAI API key, tap the round gradient button in the title bar and agree.

Background audio (guideline 2.5.4): the app declares the audio background mode for one purpose, a live two-way voice conversation that the user started. The session continues when the user leaves the app or locks the device, so that they can talk to the assistant hands-free while their agents work. During that time iOS shows its microphone indicator, and a Live Activity shows the microphone's state and a Stop button on the Lock Screen and in the Dynamic Island. The app never starts the microphone in the background. A session in the background ends by itself 30 minutes after the user last spoke, or after 10 minutes in which nothing happens, and the user can turn background listening off in Settings > Voice.

Regions: the app works the same in all regions.

Regulated industry or third-party material: not applicable.

Source: https://github.com/Kunba-Labs/sidra
