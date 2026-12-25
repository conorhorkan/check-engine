---
title: Privacy policy
---

# Check Engine privacy policy

*Last updated 23 December 2026*

Check Engine is a chess trainer for iPhone. It reads your public Chess.com games, analyzes them on your phone, and builds practice from your mistakes. It has no accounts, no ads and no tracking.

## What stays on your phone

- **Analysis.** Stockfish, the chess engine, runs on your iPhone. Your games are analyzed there, not on a server.
- **Your progress.** Puzzles you've solved, your streak, goals and settings are stored on the phone.
- **Your Claude API key, if you add one.** It is kept in the iOS Keychain. It is sent only to Anthropic, when you use "Ask Claude", along with the position or game you asked about. Anthropic's handling of that request is covered by [Anthropic's privacy policy](https://www.anthropic.com/legal/privacy).

## What our server stores

To send you a notification when you finish a game, a small server checks Chess.com for new games every few minutes. For that it stores:

| What | Why |
|---|---|
| Your Chess.com username | To look up your new games |
| A push notification token from Apple | To deliver notifications to your phone |
| Your notification settings | So you only get the notifications you turned on |
| Your highest rating per speed, and the time of your last game | To tell a new game or a new best from an old one |
| A random device key (stored only as a hash) | So only your phone can change or delete these settings |
| A log of notifications sent | To fix delivery problems. Deleted after 30 days |

It does **not** store your name, email, location, contacts, or your games. Your games are already public on Chess.com, and the server reads them only to write the notification ("Lost to a 1328 · −8").

The server also keeps a shared cache of opening positions from the Lichess masters database. That cache is not linked to you.

## Who else is involved

- **Chess.com.** Your games and ratings come from Chess.com's public API. Check Engine never asks for your Chess.com password.
- **Lichess.** Opening positions are looked up in the public Lichess masters database and cloud evaluations. Only board positions are sent, never your username.
- **Apple.** Notifications are delivered through Apple Push Notification service.
- **Supabase.** Hosts the server and its database.

Nothing is sold or shared for advertising. There are no analytics or tracking SDKs in the app.

## Deleting your data

In the app, go to **Settings → Delete my data**. This removes everything the server stores about you straight away. If the server can't be reached at that moment, the app deletes it the next time you open it online. If you delete the app instead, the server removes your entry the next time it tries to notify you and Apple reports the app is gone.

## Children

Check Engine is not directed at children under 13 and doesn't knowingly collect their information.

## Changes and contact

If this policy changes, the new version will be posted here with a new date. Questions or requests: [open an issue on GitHub](https://github.com/conorhorkan/check-engine/issues).
