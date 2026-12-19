#!/bin/sh
# Downloads the Stockfish network the app bundles and checks it: a Stockfish
# net's name is the start of its own SHA-256.
set -e
NET=nn-1a298aa575a0.nnue
DEST="$(cd "$(dirname "$0")" && pwd)/CheckEngine/Stockfish/$NET"
[ -f "$DEST" ] || curl -fL -o "$DEST" "https://tests.stockfishchess.org/api/nn/$NET" \
  || curl -fL -o "$DEST" "https://github.com/official-stockfish/networks/raw/master/$NET"
SUM=$(shasum -a 256 "$DEST" | cut -c1-12)
[ "nn-$SUM.nnue" = "$NET" ] || { echo "Checksum mismatch, deleting $DEST"; rm -f "$DEST"; exit 1; }
echo "OK: $NET"
