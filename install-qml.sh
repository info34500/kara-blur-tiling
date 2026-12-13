#!/bin/bash
# Installs this project's QML preview where KWin looks for it.
# Replaces the current preview (backed up as outline.qml.bak).
set -e
cd "$(dirname "$0")"
dest=~/.local/share/kwin/outline/plasma
mkdir -p "$dest"
[ -f "$dest/outline.qml" ] && cp "$dest/outline.qml" "$dest/outline.qml.bak"
cp qml/outline.qml "$dest/outline.qml"
echo "Preview installed from $(pwd). Log out and back in to activate it."
