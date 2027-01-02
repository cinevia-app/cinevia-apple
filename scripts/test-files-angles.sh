#!/bin/sh
# DVD and Blu-ray with two angles for the engine's angle tests, into TestData/angle/{dvd-pal-angles,bdmv-angles}:
# written by the server's generator in the submodule, folder names as the server's tests use them.
# Needs ffmpeg, ffprobe and the submodule Dependencies/cinevia; runs in a few seconds.
set -e
cd "$(dirname "$0")/.."
mkdir -p TestData/angle
python3 Dependencies/cinevia/check/tools/test_media.py generate --target TestData/angle --only dvd-pal-angles bdmv-angles
ls -d TestData/angle/dvd-pal-angles/VIDEO_TS TestData/angle/bdmv-angles/BDMV
