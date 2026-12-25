#!/bin/sh
# Checks what the Continue Reading widget is given: its file, limits and links.
# Runs on the Mac: the project itself builds for devices only.
set -eu
cd "$(dirname "$0")/widget"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
xcrun swiftc -parse-as-library -o "$WORK/check" WidgetShelf.swift check.swift
"$WORK/check"
