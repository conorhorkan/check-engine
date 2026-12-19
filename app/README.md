# iOS app

SwiftUI, iOS 26+ (A13 chip or newer). Open `CheckEngine.xcodeproj` in Xcode.

Before the first build, fetch the Stockfish network (98.5 MB, checked by SHA-256):

```bash
app/fetch-net.sh
```

- `CheckEngine/Stockfish/`: Stockfish sf_19 source, unmodified (GPL-3.0). See its README.
- `CheckEngine/Engine/`: bridge that runs Stockfish's UCI loop in the app, and a Swift wrapper.
- Today: rolling 7-day split-flap scoreboard from the player's Chess.com games.
- Puzzles, Openings, Stats: placeholders for now.
