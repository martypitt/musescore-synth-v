#!/bin/sh
# Installs the MuseScore plugin and the Synthesizer V script (macOS).
set -e
cd "$(dirname "$0")"
MS_PLUGINS="$HOME/Documents/MuseScore4/Plugins/synthv_sync"
SV_SCRIPTS="$HOME/Library/Application Support/Dreamtonics/Synthesizer V Studio 2/scripts"
mkdir -p "$HOME/Documents/MuseScore4/SynthVSync" "$MS_PLUGINS" "$SV_SCRIPTS"
cp musescore/synthv_sync/synthv_sync.qml musescore/synthv_sync/core.js "$MS_PLUGINS/"
cp synthv/MuseScoreSync.lua "$SV_SCRIPTS/"
echo "Installed. Restart MuseScore (it caches plugin code), and use Scripts > Rescan in Synthesizer V."
