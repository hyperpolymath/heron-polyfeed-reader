#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
# proof-lane.sh — the proof lane of a repository that takes its Idris 2 from idris2x (PROOF-POLICY section 6 route).
# Copy it into the consumer repository beside idris2x.toml and idris2x.lock, and run it from that directory.
# usage: proof-lane.sh FILE.idr...          (paths relative to this directory: Idris 2 refuses sources outside it)
#   or:  proof-lane.sh --ipkg PACKAGE.ipkg   (checks the whole package with idris2 --typecheck)
# Env: IDRIS2X names the launcher binary (default: idris2x on PATH).
# It installs the capsule the lock pins (no network if it is cached or a bundle is given), verifies it, prints the
# compiler version as the run's version assertion, then type-checks. Every step fails the run; nothing is skipped.
set -euo pipefail
X=${IDRIS2X:-idris2x}
die() { printf 'proof-lane: %s\n' "$*" >&2; exit 1; }
command -v "$X" >/dev/null 2>&1 || [ -x "$X" ] || die "no idris2x launcher ($X); see README.adoc in this kit"
[ -f idris2x.lock ] || die "no idris2x.lock here; run 'idris2x pin <version>' once and commit the lock"
[ "$#" -gt 0 ] || die "nothing to check: give .idr files or --ipkg PACKAGE.ipkg"

"$X" install --locked
"$X" verify
echo "== toolchain (the PROOF-POLICY section 6 version assertion)"
"$X" exec --locked -- idris2 --version
jq -r '"lock: idris2 \(.toolchain.idris2), chez \(.toolchain.chez)"' idris2x.lock 2>/dev/null || true

if [ "$1" = --ipkg ]; then
  [ "$#" = 2 ] || die "usage: proof-lane.sh --ipkg PACKAGE.ipkg"
  echo "== idris2 --typecheck $2"
  "$X" exec --locked -- idris2 --typecheck "$2"
else
  for f in "$@"; do
    case "$f" in /*|../*|*/../*) die "$f is outside this directory; Idris 2 checks only sources under it";; esac
    echo "== idris2 --check $f"
    "$X" exec --locked -- idris2 --check "$f"
  done
fi
echo "proof-lane: OK"
