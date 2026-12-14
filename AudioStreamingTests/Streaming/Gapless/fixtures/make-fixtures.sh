#!/usr/bin/env bash
# Regenerates the gapless fixtures. Needs macOS (afconvert), ffmpeg, flac, lame and python3.
#
# Every file encodes the same 1 s stereo chirp (left 200 Hz rising by 900 Hz/s,
# right 300 Hz rising by 700 Hz/s, amplitude 0.5), which the tests rebuild in
# code (`GaplessFixture.reference`) to check length and alignment.
# The `join-a`/`join-b` pairs split that chirp at 0.6 s so that playing them
# back to back must give the uninterrupted chirp.
set -euo pipefail
cd "$(dirname "$0")"

chirp() { # rate, start, duration
    ffmpeg -v error -y -f lavfi \
        -i "aevalsrc=0.5*sin(2*PI*(200+900*(t+$2))*(t+$2))|0.5*sin(2*PI*(300+700*(t+$2))*(t+$2)):s=$1:d=$3" \
        -c:a pcm_s16le "$4"
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

chirp 44100 0 1 "$work/ref.wav"
chirp 48000 0 1 "$work/ref48.wav"
chirp 44100 0 0.6 "$work/a.wav"
chirp 44100 0.6 0.4 "$work/b.wav"

# AAC-LC in MP4 by Apple's encoder: packet table 2112 / valid / remainder
afconvert -f m4af -d aac -b 128000 "$work/ref.wav" aac.m4a
# AAC-LC in MP4 by ffmpeg: packet table from the edit list, 1024 priming
ffmpeg -v error -y -i "$work/ref.wav" -c:a aac -b:a 128k -movflags +faststart aac-ffmpeg.m4a
# HE-AAC: packet table counted at the core (half) rate
afconvert -f m4af -d aach -b 64000 "$work/ref.wav" he-aac.m4a
# 48 kHz AAC, resampled to the 44.1 kHz output
afconvert -f m4af -d aac -b 128000 "$work/ref48.wav" aac-48k.m4a
# ALAC: packet table with a remainder the decoder drops itself
afconvert -f m4af -d alac "$work/ref.wav" alac.m4a
# MP3 with and without the LAME Info tag (gapless info)
lame --silent -b 128 "$work/ref.wav" mp3-tagged.mp3
lame --silent -t -b 128 "$work/ref.wav" mp3-untagged.mp3
# AAC-LC in ADTS by ffmpeg: no gapless info at all
ffmpeg -v error -y -i "$work/ref.wav" -c:a aac -b:a 128k -f adts aac-adts.aac
# FLAC: no encoder delay
ffmpeg -v error -y -i "$work/ref.wav" -c:a flac flac.flac

# split chirp for the join test
afconvert -f m4af -d aac -b 128000 "$work/a.wav" join-a.m4a
afconvert -f m4af -d aac -b 128000 "$work/b.wav" join-b.m4a
lame --silent -b 128 "$work/a.wav" join-a.mp3
lame --silent -b 128 "$work/b.wav" join-b.mp3

# 12 s of noise, mono: quiet and dull for 10 s (a line between random values 16 samples
# apart), then loud, so that bytes and time run apart. `ExactSeekTests.noise` rebuilds it in code.
python3 - "$work/noise.wav" <<'PY'
import struct, sys, wave
state, frames = 1, bytearray()
def noise(level):
    global state
    state = (state * 1103515245 + 12345) & 0x7FFFFFFF
    return (state >> 12) % (2 * level + 1) - level
before, after = 0, noise(300)
for i in range(12 * 44100):
    if i < 10 * 44100:
        value = (before * (16 - i % 16) + after * (i % 16)) >> 4
        if i % 16 == 15: before, after = after, noise(300)
    else:
        value = noise(12000)
    frames += struct.pack("<h", value)
with wave.open(sys.argv[1], "wb") as out:
    out.setnchannels(1); out.setsampwidth(2); out.setframerate(44100); out.writeframes(bytes(frames))
PY
flac --silent -f --no-seektable -o noise.flac "$work/noise.wav"
flac --silent -f -S 2s -o noise-seektable.flac "$work/noise.wav"
lame --silent -V 5 "$work/noise.wav" noise-vbr.mp3
lame --silent -V 5 -t "$work/noise.wav" noise-vbr-untagged.mp3
