#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
#
# trial-lane.sh — PRE-RELEASE (trial channel) driver for heron's Idris 2 proof lane.
#
# idris2x has no release and so no signed release channel yet. This script plays the part of the
# channel: it packs a capsule from Chez and Idris 2 prefixes built from pinned sources, signs a channel
# with a THROWAWAY signify key made now, serves it on 127.0.0.1, pins against it, and then runs the
# lane (proof-lane.sh) on heron's real seam. It is the same flow as idris2x's examples/consumer-proof-lane/
# rehearse.sh, aimed at heron's seam instead of the kit's stand-in. The throwaway key proves the plumbing
# and the compiler's verdict; it does NOT make the capsule trustworthy (see README.adoc, "Trial channel").
#
# usage: trial-lane.sh CHEZ_PREFIX IDRIS2_PREFIX IDRIS2X_CHECKOUT WORK_DIR [PORT]
#   IDRIS2X_CHECKOUT is a checkout of metadatastician/idris2x at the pinned commit, with
#   `cargo build --locked --release --bin idris2x --example fixture_server` already run in it.
# IDRIS2X may name a launcher built elsewhere (CI uses `cargo install --git ... --rev`); default is the checkout's own.
# Needs: signify-openbsd, jq, curl, tar (zig is not needed: the drift check is check-sqlite-seam.sh regen).
# Run from the heron repository root. Every step fails the run; nothing is skipped.
set -euo pipefail
die() { printf 'trial-lane: FAIL: %s\n' "$*" >&2; exit 1; }
[ "$#" -ge 4 ] || die "usage: trial-lane.sh CHEZ_PREFIX IDRIS2_PREFIX IDRIS2X_CHECKOUT WORK_DIR [PORT]"
chez=$1 idris2=$2 ix=$3 work=$4 port=${5:-8599}
repo=$(pwd); lane=$repo/verification/idris2x
[ -f "$lane/proof-lane.sh" ] && [ -f src/interface/abi.ipkg ] || die "run from the heron repository root"
X=${IDRIS2X:-$ix/target/release/idris2x}; fixture=$ix/target/release/examples/fixture_server
command -v "$X" >/dev/null 2>&1 || [ -x "$X" ] || die "no idris2x launcher ($X)"
for f in "$fixture" "$ix/scripts/proto/make-capsule.sh"; do [ -e "$f" ] || die "missing $f"; done
[ -d "$chez" ] && [ -d "$idris2" ] || die "CHEZ_PREFIX and IDRIS2_PREFIX must be directories"
# A clean environment: nothing from a host Idris 2 or Chez may leak into the lane.
while read -r v; do unset "$v"; done < <(compgen -e | grep -E '^(IDRIS2_|DYLD_)|^(LD_LIBRARY_PATH|CHEZ|SCHEMEHEAPDIRS)$' || true)
rm -rf "$work"; mkdir -p "$work/serve"; work=$(cd "$work" && pwd)
export no_proxy="127.0.0.1,localhost" NO_PROXY="127.0.0.1,localhost" IDRIS2X_CACHE="$work/cache"

echo "== throwaway-signed trial channel"
signify-openbsd -G -n -p "$work/throwaway.pub" -s "$work/throwaway.sec" -c "heron trial channel throwaway key" >/dev/null
"$ix/scripts/proto/make-capsule.sh" --chez "$chez" --idris2 "$idris2" --chez-version 10.4.1 --idris2-version 0.8.0 \
  --target x86_64-unknown-linux-gnu --machine ta6le --out "$work/serve" --key "$work/throwaway.sec" \
  --pub "$work/throwaway.pub" --base-url "http://127.0.0.1:$port" | grep -E '^(capsule|channel):'
"$fixture" "$work/serve" "$port" > "$work/http.log" 2>&1 & srv=$!
trap 'kill "$srv" 2>/dev/null || true' EXIT
for _ in $(seq 20); do curl -sf -o /dev/null "http://127.0.0.1:$port/v1.json" && break; sleep 1; done
curl -sf -o /dev/null "http://127.0.0.1:$port/v1.json" || die "the trial channel did not answer (see $work/http.log)"

echo "== consumer tree: heron's lane files and a copy of heron (the seam is never built in the working tree)"
c=$work/consumer; mkdir -p "$c"
(cd "$repo" && git ls-files -z | tar --null -T - -cf -) | tar -x -C "$c"
# The lane's idris2x.toml with the trial channel in place of the (not yet existing) release channel.
sed -e "s|^# url = .*|url = \"http://127.0.0.1:$port/v1.json\"|" -e "s|^# key = .*|key = \"$(sed -n 2p "$work/throwaway.pub")\"|" \
  -e 's|^# \[channel\]|[channel]|' "$lane/idris2x.toml" > "$c/idris2x.toml"
cp "$lane/proof-lane.sh" "$c/proof-lane.sh"
cd "$c"
"$X" pin 0.8.0; [ -f idris2x.lock ] || die "pin wrote no lock"

echo "== the proof lane on heron's seam (idris2 --typecheck src/interface/abi.ipkg)"
IDRIS2X=$X ./proof-lane.sh --ipkg src/interface/abi.ipkg

# idris2x exec runs only the capsule's own programs (idris2, chez), so the regen script runs with the capsule's environment loaded.
# Load the capsule environment (no shell re-parsing): idris2x env --json is one flat object of NAME: value.
capsule_env() { local k v; while IFS=$'\t' read -r k v; do export "$k=$v"; done < <("$X" env --json | jq -r 'to_entries[] | [.key, .value] | @tsv'); }
regen_check() { ( capsule_env; command -v idris2 >&2; bash scripts/check-sqlite-seam.sh regen ); }
echo "== regeneration: does the seam render exactly the committed sqlite_c.zig?"
# check-sqlite-seam.sh regen builds abi.ipkg, runs seamgen, and diffs against the committed file.
regen_check
# And a plain byte comparison against the committed file in the real working tree.
( capsule_env; cmp "$repo/src/interface/generated/sqlite_c.zig" <(src/interface/build/exec/seamgen) ) \
  || die "sqlite_c.zig differs from a fresh render"
echo "regen: sqlite_c.zig is byte-identical to a fresh render"

refused() { # refused <name> <command...>: the command must fail
  local name=$1; shift
  if "$@" > "$work/refusal.log" 2>&1; then die "negative control '$name' passed, and it must not"; fi
  printf '[ok] refused: %s (%s)\n' "$name" "$(grep -oE 'E-[A-Z-]+|Error: [^.]*|FAIL: [^;]*' "$work/refusal.log" | head -n 1)"
}
restore() { cp "$work/$1.good" "$2"; }

echo "== negative controls (each must fail)"
L=src/interface/Abi/Layout.idr S=src/interface/Abi/Sqlite.idr G=src/interface/generated/sqlite_c.zig
cp $L "$work/Layout.good"; cp $S "$work/Sqlite.good"; cp $G "$work/gen.good"
sed -i '0,/^div8_24 = MkDivides 3 Refl/s//div8_24 = MkDivides 2 Refl/' $L
cmp -s $L "$work/Layout.good" && die "control 1 did not edit Layout.idr"
refused "a broken layout proof (24 is not 2*8)" env IDRIS2X=$X ./proof-lane.sh --ipkg src/interface/abi.ipkg
restore Layout $L
# A false equation with a `Refl` proof: Idris 2 must refuse it.
sed -i '0,/^seamAgreesWithHeader = Refl/s//seamAgreesWithHeader = Refl\n\nbroken : 1 = 2\nbroken = Refl/' $S
refused "a false equation (1 = 2) in the seam package" env IDRIS2X=$X ./proof-lane.sh --ipkg src/interface/abi.ipkg
restore Sqlite $S
echo "// drift" >> $G
refused "a drifted sqlite_c.zig (regen must notice)" regen_check
restore gen $G
cp idris2x.lock "$work/lock.good"
jq '.capsules[].sha256 = ("0" * 64)' "$work/lock.good" > idris2x.lock
refused "a lock whose digest names other bytes" env IDRIS2X=$X IDRIS2X_CACHE="$work/cache2" ./proof-lane.sh --ipkg src/interface/abi.ipkg
jq '.capsules = {}' "$work/lock.good" > idris2x.lock
refused "a lock with no capsule for this machine" env IDRIS2X=$X ./proof-lane.sh --ipkg src/interface/abi.ipkg
cp "$work/lock.good" idris2x.lock
echo "== and the repaired tree passes again"
IDRIS2X=$X ./proof-lane.sh --ipkg src/interface/abi.ipkg
echo "trial-lane: OK: typecheck passed, sqlite_c.zig regenerates byte-identically, 5 negative controls held"
