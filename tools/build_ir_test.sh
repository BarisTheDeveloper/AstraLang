#!/usr/bin/env bash
# Build build/ir/ir_test.exe: the typed IR modules plus their test driver.
# The IR is not part of astra.exe.
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$(pwd -W 2>/dev/null || pwd)"
NASM="$ROOT/tools/nasm/nasm.exe"
[ -x "$NASM" ] || NASM="$(command -v nasm || true)"
[ -n "$NASM" ] || { echo "nasm not found"; exit 1; }

LINK=$(grep '^link=' toolchain.conf | cut -d= -f2- | tr -d '\015')
OBJ="$ROOT/build/ir"
mkdir -p "$OBJ"
# never test a stale executable
rm -f "${OBJ:?}/ir_test.exe"

for src in compiler/ir compiler/irverify compiler/type tests/ir/ir_test; do
  "$NASM" -f win64 -I compiler/ -g -w-label-redef-late -o "$OBJ/$(basename "$src").obj" "$src.asm"
done

RSP="$OBJ/link.rsp"
{
  echo "/NOLOGO"
  echo "/SUBSYSTEM:CONSOLE"
  echo "/ENTRY:ir_test_entry"
  echo "/NODEFAULTLIB"
  echo "kernel32.lib"
  for m in ir irverify type ir_test; do echo "\"$OBJ/$m.obj\""; done
  echo "/OUT:\"$OBJ/ir_test.exe\""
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
[ -f "$OBJ/ir_test.exe" ] || { echo "link produced no ir_test.exe"; exit 1; }
