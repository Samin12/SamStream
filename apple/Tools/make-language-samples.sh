#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-only
# Regenerate the test-only clips with FFmpeg (libx264, native AAC and mov_text).
# French is first and marked default. The English tone is an octave higher.
set -euo pipefail
cd "$(dirname "$0")/../IntegrationTests"
mkdir -p Fixtures

cue() {
    printf '1\n00:00:00,500 --> 00:00:03,000\n%s\n\n' "$1"
    printf '2\n00:00:03,200 --> 00:00:08,900\n%s\n\n' "$1"
}

# The first English caption stream in Matroska is intentionally signs-only.
ffmpeg -hide_banner -loglevel error -y \
    -f lavfi -i 'smptebars=s=160x90:r=12:d=9,scroll=h=0.025' \
    -f lavfi -i 'sine=f=330:r=24000:d=9' -f lavfi -i 'sine=f=660:r=24000:d=9' \
    -f srt -i <(cue 'Barres de couleur') -f srt -i <(cue 'Signs only') -f srt -i <(cue 'Moving color bars') \
    -map 0:v -map 1:a -map 2:a -map 3:s -map 4:s -map 5:s -map_metadata -1 \
    -c:v libx264 -pix_fmt yuv420p -crf 30 -threads:v 1 -g 24 -c:a aac -b:a 20k -c:s subrip \
    -metadata:s:a:0 language=fra -metadata:s:a:1 language=eng -disposition:a:0 default -disposition:a:1 0 \
    -metadata:s:s:0 language=fra -metadata:s:s:0 title=French -disposition:s:0 default \
    -metadata:s:s:1 language=eng -metadata:s:s:1 title='English forced' -disposition:s:1 forced \
    -metadata:s:s:2 language=eng -metadata:s:s:2 title='English full' -disposition:s:2 0 \
    -fflags +bitexact -flags:v +bitexact -flags:a +bitexact Fixtures/demo-languages.mkv

ffmpeg -hide_banner -loglevel error -y -i Fixtures/demo-languages.mkv \
    -map 0:v -map 0:a -map 0:s:0 -map 0:s:2 -c copy -c:s mov_text \
    -movflags +faststart -fflags +bitexact Fixtures/demo-languages.mp4
