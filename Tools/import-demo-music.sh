#!/usr/bin/env bash
# Reproducible original CC0 production music import. No credentials required.
set -euo pipefail
cd "$(dirname "$0")/.."
command -v ffprobe >/dev/null
command -v ffmpeg >/dev/null
root=App/public/assets/music
source=https://raw.githubusercontent.com/farmmer938-lgtm/aeris-cc0-music/51ab767ca32558ae5686344fc3b29c7a4498b145/tracks
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
while IFS=$'\t' read -r mood name sha title; do
  file="$temp/$name.mp3"
  curl --fail --location --retry 3 --silent --show-error "$source/$name.mp3" -o "$file"
  test "$(git hash-object "$file")" = "$sha"
  ffprobe -v error -select_streams a:0 -show_entries stream=codec_name -of default=nw=1:nk=1 "$file" | grep -qx mp3
  ffmpeg -v error -xerror -i "$file" -map 0:a:0 -f null -
  mkdir -p "$root/$mood"
  cp "$file" "$root/$mood/$name.mp3"
  printf 'Verified %s: %s seconds\n' "$title" "$(ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$file")"
done <<'TRACKS'
upbeat	horizon-monolith	937a7db531e120cef4bea5c71da59338816edd24	Horizon Monolith
upbeat	evergreen-open-road	3f1141eaea234e7d945774ab2fbf8a623c28d12e	Evergreen (Open Road)
futuristic	overdrive-signal-lost	887ff2fb5c3c305c9f6ccfbbf74e67b4c02f041f	Overdrive Signal Lost
calm	afterglow-vast	a6ac7ed08f8f06b8b5e6c281af2a00ccc51ee675	Afterglow Vast
tension	signal-lost	9ce7948dae74fa596e3cc1cf4d9fbaf9cd3bedb7	Signal Lost
calm	quiet-room	2cc529c0fecdee1a079a5618489cfb9722ee3071	Quiet Room
TRACKS
