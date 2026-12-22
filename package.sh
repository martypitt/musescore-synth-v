#!/bin/sh
# Builds the release zip: dist/musescore-synth-v-<version>.zip
set -e
cd "$(dirname "$0")"
VERSION=$(sed -n 's/^ *version: "\(.*\)"$/\1/p' musescore/synthv_sync/synthv_sync.qml | head -1)
NAME="musescore-synth-v-$VERSION"
rm -rf dist
mkdir -p "dist/$NAME/musescore" "dist/$NAME/synthv"
cp -R musescore/synthv_sync "dist/$NAME/musescore/"
cp synthv/MuseScoreSync.lua "dist/$NAME/synthv/"
cp README.md LICENSE install.sh "dist/$NAME/"
(cd dist && zip -qr "$NAME.zip" "$NAME" -x '*.DS_Store')
echo "dist/$NAME.zip"
