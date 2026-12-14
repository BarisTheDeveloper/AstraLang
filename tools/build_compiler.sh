#!/usr/bin/env bash
# Build astra.exe (the compiler itself) from the NASM sources in compiler/.
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$(pwd -W 2>/dev/null || pwd)"
NASM="$ROOT/tools/nasm/nasm.exe"
[ -x "$NASM" ] || NASM="$(command -v nasm || true)"
[ -n "$NASM" ] || { echo "nasm not found"; exit 1; }
[ -f toolchain.conf ] || python tools/setup_toolchain.py

LINK=$(grep '^link=' toolchain.conf | cut -d= -f2-)
OBJ="$ROOT/build/compiler"
mkdir -p "$OBJ" "$ROOT/build"
rm -f "$OBJ"/*.obj

MODULES="mem lexer diagnostics type parser sema codegen main"

for m in $MODULES; do
  "$NASM" -f win64 -I compiler/ -g -w-label-redef-late -o "$OBJ/$m.obj" "compiler/$m.asm"
done

# Runtime object is required by every program the compiler produces.
"$NASM" -f win64 -g -w-label-redef-late -o "$ROOT/runtime/runtime.obj" "$ROOT/runtime/runtime.asm"

RSP="$OBJ/link.rsp"
{
  echo "/NOLOGO"
  echo "/SUBSYSTEM:CONSOLE"
  echo "/ENTRY:astra_compiler_entry"
  echo "/NODEFAULTLIB"
  echo "kernel32.lib"
  for m in $MODULES; do echo "$OBJ/$m.obj"; done
  echo "/OUT:$ROOT/build/astra.exe"
  echo "/PDBALTPATH:%_PDB%"
  grep '^libs=' toolchain.conf | cut -d= -f2- | tr ';' '\n' | while read -r lib; do
    [ -n "$lib" ] && echo "/LIBPATH:\"$lib\""
  done
} > "$RSP"

cmd.exe //c "echo off" >/dev/null 2>&1 || true

# Link through a .bat so paths containing spaces survive cmd.exe parsing.
BAT="$OBJ/link.bat"
{
  printf '@echo off\r\n'
  printf '"%s" @"%s"\r\n' "$LINK" "$(cygpath -w "$RSP" 2>/dev/null || echo "$RSP")"
} > "$BAT"

cmd.exe /c "$(cygpath -w "$BAT" 2>/dev/null || echo "$BAT")" || {
  echo "link failed"; exit 1; }

echo "built $ROOT/build/astra.exe"
