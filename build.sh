#!/bin/bash
set -eu
cd "$(dirname "$0")"
app=Mosaic.app/Contents
mkdir -p "$app/MacOS" "$app/Resources"
cp Info.plist "$app/"
cp Mosaic.icns "$app/Resources/"
python3 prepare.py
cache="${MOSAIC_CACHE:-$PWD/.build-cache}"
swiftc -target arm64-apple-macosx26.0 -module-cache-path "$cache" -O "$@" Cast.swift AAC.swift Transport.swift Encoder.swift Audio.swift Renderer.swift Engine.swift main.swift -o "$app/MacOS/Mosaic"
codesign --force --sign - --timestamp=none Mosaic.app
codesign --verify --strict --deep Mosaic.app
