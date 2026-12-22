# peak_mem.ps1 <exe> <args...>: run a program, print its highest working set in MB
# (polled every 10 ms, so a very short spike can be missed; a lower bound).
param([string]$Exe, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest)
$p = Start-Process -FilePath $Exe -ArgumentList $Rest -PassThru -NoNewWindow -RedirectStandardOutput "NUL"
$m = 0
while (-not $p.HasExited) {
  try { $p.Refresh(); if ($p.PeakWorkingSet64 -gt $m) { $m = $p.PeakWorkingSet64 } } catch {}
  Start-Sleep -Milliseconds 10
}
[math]::Round($m / 1MB, 1)
