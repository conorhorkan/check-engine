Stockfish sf_19 (commit edb0d9db6731067ec50ce619ff372b463bc4dd5d), from
https://github.com/official-stockfish/Stockfish, GPL-3.0 (see Stockfish-COPYING.txt).

Changes: `main.cpp`, `Makefile` and `universal/` are left out; the app starts the
engine from `Engine/StockfishBridge.mm` instead. No engine code is modified.

The network `nn-1a298aa575a0.nnue` (98.5 MB) is not in git. Fetch it with
`app/fetch-net.sh`, which checks its SHA-256.
