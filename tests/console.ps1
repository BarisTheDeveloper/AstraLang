# Runs programs in a console of their own that nobody sees, with an old code page, types
# into it and prints what is on its screen, in UTF-8.
#   console.ps1 SCREEN_FILE INPUT PROGRAM [ARGUMENT]     `|` in INPUT is Enter, `^` Ctrl+Z
param([string]$Out, [string]$Keys, [string]$Program, [string]$Argument, [switch]$Inside)
$ErrorActionPreference = 'Stop'
if (-not $Inside) {
    $p = New-Object System.Diagnostics.ProcessStartInfo 'powershell.exe'
    $p.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Inside -Out `"$Out`" -Keys `"$Keys`" -Program `"$Program`" -Argument `"$Argument`""
    $p.UseShellExecute = $false
    $p.CreateNoWindow = $true
    $c = [System.Diagnostics.Process]::Start($p)
    if (-not $c.WaitForExit(60000)) { $c.Kill(); exit 3 }
    exit $c.ExitCode
}
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class Con {
    [StructLayout(LayoutKind.Explicit, CharSet = CharSet.Unicode)] public struct Rec {
        [FieldOffset(0)] public ushort type; [FieldOffset(4)] public int down; [FieldOffset(8)] public ushort repeat;
        [FieldOffset(10)] public ushort key; [FieldOffset(12)] public ushort scan; [FieldOffset(14)] public char ch; [FieldOffset(16)] public uint state; }
    [DllImport("kernel32")] static extern IntPtr GetStdHandle(int n);
    [DllImport("kernel32")] static extern bool SetConsoleCP(uint cp);
    [DllImport("kernel32")] static extern bool SetConsoleOutputCP(uint cp);
    [DllImport("kernel32", CharSet = CharSet.Unicode)] static extern bool WriteConsoleInputW(IntPtr h, Rec[] r, int n, out int done);
    [DllImport("kernel32", CharSet = CharSet.Unicode)] static extern bool ReadConsoleOutputCharacterW(IntPtr h, char[] b, int n, int at, out int done);
    public static void Old() { SetConsoleCP(437); SetConsoleOutputCP(437); }
    public static void Type(string s) {
        foreach (char c in s) for (int d = 1; d >= 0; d--) {
            var r = new Rec[1]; int n; char k = c == '|' ? '\r' : c == '^' ? (char)26 : c;
            r[0].type = 1; r[0].down = d; r[0].repeat = 1; r[0].ch = k;
            if (k == '\r') { r[0].key = 13; r[0].scan = 28; }
            if (k == (char)26) { r[0].key = 90; r[0].state = 8; }
            WriteConsoleInputW(GetStdHandle(-10), r, 1, out n); } }
    public static string Row(int y, int width) { var b = new char[width]; int n; ReadConsoleOutputCharacterW(GetStdHandle(-11), b, width, y << 16, out n); return new string(b, 0, n).TrimEnd(); }
}
'@
[Con]::Old()
[Con]::Type($Keys)
$i = New-Object System.Diagnostics.ProcessStartInfo $Program
$i.Arguments = $Argument
$i.UseShellExecute = $false
$r = [System.Diagnostics.Process]::Start($i)
if (-not $r.WaitForExit(30000)) { $r.Kill(); exit 3 }
$rows = for ($y = 0; $y -lt [Console]::CursorTop; $y++) { [Con]::Row($y, [Console]::BufferWidth) }
[IO.File]::WriteAllText($Out, ($rows -join "`n") + "`n")
exit 0
