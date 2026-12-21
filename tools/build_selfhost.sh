#!/usr/bin/env bash
# Build the compiler written in Astra (selfhost/).
#   bash tools/build_selfhost.sh [compiler]
# The sources are concatenated in name order into one program,
# build/self/astrac.ast, and compiled with `compiler build` (default:
# build/astra.exe, the NASM seed).
cd "$(dirname "$0")/.."
set -e
mkdir -p build/self
cat selfhost/*.ast | tr -d '\r' > build/self/astrac.ast
"${1:-build/astra.exe}" build build/self/astrac.ast
