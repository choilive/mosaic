#!/bin/bash
set -e
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -f "$tmp/main.swift" "$tmp/check"; rmdir "$tmp"' EXIT
cp Tests.swift "$tmp/main.swift"
swiftc -target arm64-apple-macosx26.0 -module-cache-path "${MOSAIC_CACHE:-$PWD/.build-cache}" Cast.swift AAC.swift Transport.swift Audio.swift Encoder.swift Renderer.swift Engine.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
if [ -s out.aac ] && command -v ffprobe; then ffprobe -v error -show_entries stream=codec_name,duration,channels out.aac; fi
