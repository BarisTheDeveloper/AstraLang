#!/usr/bin/env bash
# Build build/irlower/lower_test.exe: the real front end, the typed IR, the
# AST-to-IR lowering and its test driver. None of the IR is part of astra.exe.
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$(pwd -W 2>/dev/null || pwd)"
NASM="$ROOT/tools/nasm/nasm.exe"
[ -x "$NASM" ] || NASM="$(command -v nasm || true)"
[ -n "$NASM" ] || { echo "nasm not found"; exit 1; }

LINK=$(grep '^link=' toolchain.conf | cut -d= -f2- | tr -d '\015')
OBJ="$ROOT/build/irlower"
mkdir -p "$OBJ"
# never test a stale executable
rm -f "${OBJ:?}/lower_test.exe"

MODULES="mem lexer type module generic parser sema diagnostics ir irverify irlower irlexpr iropt"
for m in $MODULES; do
  "$NASM" -f win64 -I compiler/ -g -w-label-redef-late -o "$OBJ/$m.obj" "compiler/$m.asm"
done
"$NASM" -f win64 -I compiler/ -g -w-label-redef-late -o "$OBJ/lower_test.obj" tests/irlower/lower_test.asm

RSP="$OBJ/link.rsp"
{
  echo "/NOLOGO"
  echo "/SUBSYSTEM:CONSOLE"
  echo "/ENTRY:lower_test_entry"
  echo "/NODEFAULTLIB"
  echo "kernel32.lib"
  for m in $MODULES lower_test; do echo "\"$OBJ/$m.obj\""; done
  echo "/OUT:\"$OBJ/lower_test.exe\""
  grep '^libs=' toolchain.conf | cut -d= -f2- | tr -d '\015' | tr ';' '\n' | while read -r lib; do
    [ -n "$lib" ] && echo "/LIBPATH:\"$lib\""
  done
} > "$RSP"

BAT="$OBJ/link.bat"
{
  printf '@echo off\r\n'
  printf '"%s" @"%s"\r\n' "$LINK" "$(cygpath -w "$RSP" 2>/dev/null || echo "$RSP")"
} > "$BAT"
MSYS2_ARG_CONV_EXCL='*' cmd.exe /c "$(cygpath -w "$BAT" 2>/dev/null || echo "$BAT")" </dev/null || {
  echo "link failed"; exit 1; }
[ -f "$OBJ/lower_test.exe" ] || { echo "link produced no lower_test.exe"; exit 1; }
