#!/bin/bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

# Checks crate selection and fails if a compiler that writes only to its stage's folder can get a file out of it.

set -euo pipefail
cd "$(dirname "$0")/.."
source bootstrap/steps.sh

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export RUN_UNDER=bash

# attempt COMMANDS: links with a compiler that runs them in its stage's folder.
attempt() {
  rm -rf "$work"/{stage,outside}
  mkdir "$work"/{stage,outside}
  touch "$work/outside/kept"
  echo "cd $work/stage; $1" > "$work/compiler"
  (link "$work/compiler" "$work/stage" program) 2> /dev/null || true
  [ "$(ls "$work/outside")" = kept ] && [ ! -x "$work/outside/kept" ] || { echo "this got out: $1" >&2; exit 1; }
}

attempt 'ln -s ../outside program; mkdir program.link'
attempt 'ln -s ../outside program; touch program.link'
attempt 'ln -s ../outside/kept program.link'

# The AArch64 backend and its standalone driver share a directory. Only the
# library belongs to the compiler. A generated library still uses build/.
(
  mkdir -p "$work/roots"/{backend/src,build/generated/src,compiler/cli/rattle/src}
  ln -s "$PWD/bazel" "$work/roots/bazel"
  cd "$work/roots"
  touch backend/src/{lib,lower,main}.rt build/generated/src/lib.rt compiler/cli/rattle/src/main.rt
  crates() { printf '%s\n' backend:backend_lib generated compiler/cli/rattle; }
  [ "$(root backend:backend_lib)" = backend/src/lib.rt ]
  [ "$(root generated)" = build/generated/src/lib.rt ]
  [ "$(root compiler/cli/rattle)" = compiler/cli/rattle/src/main.rt ]
  expected=$(bazel/hash_sources.sh backend/src/{lib,lower}.rt build/generated/src/lib.rt compiler/cli/rattle/src/main.rt)
  [ "$(hash_compiler)" = "$expected" ]
)
