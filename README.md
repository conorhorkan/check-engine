# Check Engine

A chess trainer for iPhone that learns from your own Chess.com games.

- **Post-game reports.** Finish a game and get a notification; open it for accuracy, move categories (brilliant to blunder), and the moment the game turned. From that moment you can play the rest out against Stockfish set to your opponent's rating.
- **Practice from your mistakes.** Missed tactics become puzzles, up to five moves deep, with every step checked by Stockfish.
- **An openings book built for you.** It keeps the openings you already play when they're sound and swaps in master moves where they aren't. Main lines run to move 15.
- **Coached games.** Play Stockfish at any strength. Each move is rated as you play it, with better ones shown and the option to take mistakes back. Leave a game and pick it up later; mistakes you make here become puzzles too.
- **Goals that move with you.** Targets for rating, blunders per game and clock use, per speed.

Status: designed and prototyped; the SwiftUI app is being built. Testing with friends via TestFlight next.

## How it fits together

```
iPhone app (SwiftUI)                     Server (Supabase)
  Stockfish analysis, on device   <--->   check-engine        register, settings, opening data
  progress, puzzles, goals                check-engine-poll   every 5 min: new Chess.com games -> APNs
  Claude key in Keychain (optional)       Postgres: ce_devices, ce_events, ce_book_cache
```

The server never analyses games and stores no game data; see the [privacy policy](docs/privacy.md).

| Folder | What's there |
|---|---|
| `app/` | The iOS app (coming) |
| `backend/supabase/` | Edge functions (Deno/TypeScript) and SQL migrations |
| `tools/openings/` | `build_book.py`: builds an openings book for any Chess.com username |
| `docs/` | GitHub Pages site: privacy policy |

### Running the backend

1. Apply `backend/supabase/migrations/*` in order. In `0002`, replace `<project-ref>` with your project ref.
2. Deploy both functions with JWT verification off (each checks its own secret):
   `supabase functions deploy check-engine --no-verify-jwt` and the same for `check-engine-poll`.
3. For notifications, set function secrets `APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID` and `APNS_TOPIC` (the app's bundle id). Without them the poller logs what it would send instead.

### Building an openings book

```bash
python3 tools/openings/build_book.py <chess.com username>
```

Standard library only. Options: `--speeds rapid,blitz`, `--months 12`, `--depth 8`.

## Credits and licence

- [Stockfish](https://stockfishchess.org), GPL-3.0. Check Engine includes it, so this whole project is GPL-3.0 too: see [LICENSE](LICENSE).
- Opening data from the [Lichess](https://lichess.org) masters database; opening names from [lichess-org/chess-openings](https://github.com/lichess-org/chess-openings) (CC0).
- Games and ratings from the [Chess.com public API](https://www.chess.com/news/view/published-data-api). Not affiliated with Chess.com or Lichess.
