#!/usr/bin/env bash
# Copies the licences of everything that is compiled into the engine to the
# directory $1. What counts is the system that GOOS names.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p "$1"
cp "$(go env GOROOT)/LICENSE" "$1/go-LICENSE.txt"
go -C engine list -deps -f '{{with .Module}}{{if not .Main}}{{.Path}} {{.Dir}}
{{$.ImportPath}} {{$.Dir}}{{end}}{{end}}' ./cmd/midhop | sort -u | while read -r path dir; do
  [ -n "$path" ] || continue
  for f in "$dir"/LICENSE* "$dir"/COPYING* "$dir"/NOTICE* "$dir"/PATENTS*; do
    if [ -f "$f" ]; then
      name=$(basename "$f" .txt)
      install -m 644 "$f" "$1/${path//\//-}-$name.txt"
    fi
  done
done
