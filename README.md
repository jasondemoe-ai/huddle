# Huddle

A Mac app for texting reminders to a men's group from your own number, through Messages.

![Huddle's History screen with made-up people and numbers](docs/history.jpg)

## Why it's more reliable than the old iMessage Sender

What we learned from the Nov 24 2026 sends:

- **Every "Not Delivered (error 4)" was a green text sent as plain SMS.** iMessage (78/78) and RCS (6/6) never failed.
  15 of the 19 failures were SMS sent into conversations macOS had switched to RCS.
- **The Mac's error 4 was mostly wrong.** The iPhone showed those texts delivered (one person even replied).
  The Mac just never heard back from the iPhone. Resending on error 4 would mean doubles.

So Huddle:

- sends **RCS** to Android friends whose conversation is RCS, and plain SMS only otherwise;
- never auto-resends a green text the Mac marks Not Delivered. It flags it **Check iPhone**, with Retry / It went buttons;
- auto-resends only when the Mac's answer is trustworthy: an iMessage that failed (falls back to a text),
  or a text that never reached Messages at all;
- leaves out anyone who replied after a "failed" text;
- straightens curly quotes automatically (one curly ’ shrinks an SMS from 160 to 70 characters);
- paces texts unevenly, pauses green texts briefly after back-to-back trouble, and keeps to 8am–8pm.

## Build

Needs only the Command Line Tools (no Xcode):

```bash
scripts/build-app.sh
```

This installs `~/Applications/Huddle.app`. It's signed with a local identity kept in `.signing/`,
so macOS permissions survive rebuilds.

## Tests

```bash
scripts/test.sh
```

## Where data lives

- Huddle's data: `~/Library/Application Support/Huddle/huddle.sqlite`
- Messages history is only ever read, never written (`~/Library/Messages/chat.db`).
- The old app's folder (`~/Documents/iMessage Sender`) is only read, during import.

## Code map

- `Sources/HuddleCore`: phone numbers, SMS length, pacing, delivery/retry rules, Messages
  reader and sender, Contacts, storage, import. All of it is tested.
- `Sources/Huddle`: the SwiftUI app and the send engine.
