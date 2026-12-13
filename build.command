#!/bin/bash
# Compile et installe Fichero Studio dans « Claude Apps ».
cd "$(dirname "$0")" || exit 1
exec > >(tee build.log) 2>&1

APP_NAME="Fichero Studio"
# Installation : dans « Claude Apps » si les sources sont dans Claude Apps/Sources/,
# sinon dans ~/Applications. Surcharge possible : DEST_DIR=/chemin ./build.command
if [ -n "$DEST_DIR" ]; then
  DEST="$DEST_DIR/$APP_NAME.app"
elif [ "$(basename "$(cd .. && pwd)")" = "Sources" ]; then
  DEST="$(cd ../.. && pwd)/$APP_NAME.app"
else
  mkdir -p "$HOME/Applications"
  DEST="$HOME/Applications/$APP_NAME.app"
fi
BUILD="$(mktemp -d)"

echo "== Compilation de $APP_NAME ($(date '+%d/%m/%Y %H:%M:%S'))"
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "ERREUR : outils de développement Apple absents. Lancez : xcode-select --install"
  exit 1
fi
xcrun swiftc --version | head -1

xcrun swiftc -O -parse-as-library \
  -target "$(uname -m)-apple-macos14.0" \
  -o "$BUILD/FicheroStudio" Sources/*.swift
STATUS=$?
if [ $STATUS -ne 0 ]; then
  echo "== ÉCHEC de la compilation (code $STATUS)"
  exit $STATUS
fi

STAGE="$BUILD/$APP_NAME.app"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp "$BUILD/FicheroStudio" "$STAGE/Contents/MacOS/"
cp Info.plist "$STAGE/Contents/"
cp AppIcon.icns "$STAGE/Contents/Resources/"
codesign --force --deep --sign - "$STAGE" || { echo "== ÉCHEC de la signature"; exit 1; }

if [ -d "$DEST" ]; then
  osascript -e "tell application \"$APP_NAME\" to quit" >/dev/null 2>&1
  sleep 1
  mv "$DEST" "$HOME/.Trash/$APP_NAME $(date +%Y%m%d-%H%M%S).app"
fi
mv "$STAGE" "$DEST"
touch "$DEST"
echo "== OK : $DEST"
open "$DEST"
