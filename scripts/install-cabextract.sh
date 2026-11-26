#!/bin/sh
# Compile cabextract (requis par winetricks) et l'installe dans le dossier Tools de Cave.
# Alternative à `brew install cabextract` quand Homebrew ne peut pas (Command Line Tools trop anciens…).
set -eu

VERSION=1.11
SHA256=b5546db1155e4c718ff3d4b278573604f30dd64c3c5bfd4657cd089b823a3ac6
DEST="${CAVE_HOME:-$HOME/Library/Application Support/Cave}/Tools"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo "→ Téléchargement de cabextract ${VERSION}…"
curl -sfL -o "$WORK/src.tar.gz" "https://www.cabextract.org.uk/cabextract-$VERSION.tar.gz"
echo "$SHA256  $WORK/src.tar.gz" | shasum -a 256 -c - >/dev/null
tar -xzf "$WORK/src.tar.gz" -C "$WORK"

echo "→ Compilation…"
mkdir "$WORK/build"
(cd "$WORK/build" && "$WORK/cabextract-$VERSION/configure" --quiet >/dev/null && make -s -j8 >/dev/null)

mkdir -p "$DEST"
cp "$WORK/build/cabextract" "$DEST/cabextract"
chmod 755 "$DEST/cabextract"
echo "✓ cabextract installé : $DEST/cabextract ($("$DEST/cabextract" --version))"
