#!/bin/bash
# Player skin assets (disc / yubai / linn_lp12 artwork from the Android
# MeiloX player) ship as coda-skin-assets.zip next to the player sources because
# the asset set is 121 binary files. Unpack before building so SwiftPM
# copies SkinAssets/ into the resource bundle.
set -euo pipefail
cd "$(dirname "$0")/.."
PLAYER_DIR="Sources/Coda/Features/Player"
if [ -d "$PLAYER_DIR/SkinAssets/disc" ]; then
  echo "SkinAssets already unpacked"
  exit 0
fi
unzip -q -o "$PLAYER_DIR/coda-skin-assets.zip" -d "$PLAYER_DIR"
echo "Unpacked $(find "$PLAYER_DIR/SkinAssets" -type f | wc -l | tr -d ' ') skin asset files"
