#!/usr/bin/env bash
# The tool's name before it became backbones, kept for installed links and CI jobs.
# A script and not a link: git on Windows checks links out as text files.
s="$0"
while [ -h "$s" ]; do
  d="$(cd "$(dirname "$s")" && pwd)"; s="$(readlink "$s")"
  case "$s" in /*) ;; *) s="$d/$s" ;; esac
done
exec bash "$(cd "$(dirname "$s")" && pwd)/backbones.sh" "$@"
