#!/usr/bin/env bash
# Negative tests of the IR verifier of the compiler written in Astra.
#   bash tools/test_selfhost_verify.sh [compiler]      (default build/astra.exe)
# The compiler's sources, with its main renamed, plus tests/irself/verify_main.ast.
cd "$(dirname "$0")/.."
mkdir -p build/self
src=build/self/verify_test.ast
{ cat selfhost/*.ast | sed 's/^process main(/process compiler_main(/'; cat tests/irself/verify_main.ast; } | tr -d '\r' > "$src"
rm -f build/verify_test.exe
"${1:-build/astra.exe}" build "$src" > build/self/verify_build.log 2>&1 || { cat build/self/verify_build.log; echo "verifier cases: build failed"; exit 1; }
timeout 60 build/verify_test.exe
