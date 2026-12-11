@echo off
setlocal
rem Compile all 105 RDNA3 HLSL replacement shaders (shaders\rdna3_turbo -> shaders\rdna3_turbo_dxil)
set "REPO=%~dp0.."
for %%I in ("%REPO%") do set "REPO=%%~fI"
set "SRC=%REPO%\shaders\rdna3_turbo"
set "OUT=%REPO%\shaders\rdna3_turbo_dxil"

echo ============================================================
echo   MiniXS RDNA3 Turbo - HLSL SM 6.6 Compiler (DXC -O3)
echo   Source : %SRC%
echo   Output : %OUT%
echo ============================================================

powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$src = '%SRC%'; $out = '%OUT%';" ^
  "$dxc = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin\*\x64\dxc.exe' -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName;" ^
  "if (-not $dxc) { Write-Host 'ERROR: dxc.exe not found in Windows Kits 10' -ForegroundColor Red; exit 1 }" ^
  "Write-Host ('DXC : ' + $dxc);" ^
  "New-Item -ItemType Directory -Force -Path $out | Out-Null;" ^
  "$files = Get-ChildItem $src -Filter '*.hlsl' | Sort-Object Name;" ^
  "Write-Host ('Compiling ' + $files.Count + ' shaders in parallel...');" ^
  "$sw = [System.Diagnostics.Stopwatch]::StartNew();" ^
  "$pool = [runspacefactory]::CreateRunspacePool(1, [Environment]::ProcessorCount);" ^
  "$pool.Open();" ^
  "$jobs = @();" ^
  "foreach ($f in $files) {" ^
  "  $ps = [powershell]::Create(); $ps.RunspacePool = $pool;" ^
  "  [void]$ps.AddScript({" ^
  "    param($dxc, $inFile, $outDir, $incDir)" ^
  "    $name = [IO.Path]::GetFileNameWithoutExtension($inFile);" ^
  "    $parts = $name.Split('.');" ^
  "    $stage = $parts[$parts.Length - 1];" ^
  "    $prof = switch ($stage) { 'compute' { 'cs_6_6' } 'pixel' { 'ps_6_6' } 'vertex' { 'vs_6_6' } 'mesh' { 'ms_6_6' } default { '' } };" ^
  "    if (-not $prof) { return [PSCustomObject]@{ Name=$name; Ok=$false; Msg='unknown stage' } }" ^
  "    $txt = Get-Content $inFile -Raw;" ^
  "    $extra = @();" ^
  "    if ($txt -match '\b(float16_t|uint16_t|int16_t)\b') { $extra += '-enable-16bit-types' }" ^
  "    $tmpOut = Join-Path $outDir ($name + '.dxil.tmp');" ^
  "    $finOut = Join-Path $outDir ($name + '.dxil');" ^
  "    $args = @('-nologo','-T',$prof,'-E','main','-HV','2021','-O3','-Qstrip_reflect','-I',$incDir) + $extra + @('-Fo',$tmpOut,$inFile);" ^
  "    $err = & $dxc @args 2>&1;" ^
  "    if ($LASTEXITCODE -eq 0 -and (Test-Path $tmpOut)) { Move-Item -Force $tmpOut $finOut; return [PSCustomObject]@{ Name=$name; Ok=$true; Msg='' } }" ^
  "    else { Remove-Item -Force $tmpOut -ErrorAction SilentlyContinue; return [PSCustomObject]@{ Name=$name; Ok=$false; Msg=($err -join ' ') } }" ^
  "  }).AddArgument($dxc).AddArgument($f.FullName).AddArgument($out).AddArgument($src);" ^
  "  $jobs += [PSCustomObject]@{ PS=$ps; Handle=$ps.BeginInvoke() };" ^
  "}" ^
  "$ok = 0; $fail = 0;" ^
  "foreach ($j in $jobs) {" ^
  "  $r = $j.PS.EndInvoke($j.Handle); $j.PS.Dispose();" ^
  "  if ($r.Ok) { $ok++ } else { $fail++; Write-Host ('  FAIL ' + $r.Name + ': ' + $r.Msg) -ForegroundColor Red }" ^
  "}" ^
  "$pool.Close(); $pool.Dispose();" ^
  "Copy-Item -Force (Join-Path $src '*.views') $out -ErrorAction SilentlyContinue;" ^
  "Copy-Item -Force (Join-Path $src '*.interface') $out -ErrorAction SilentlyContinue;" ^
  "$sw.Stop();" ^
  "Write-Host ('DONE in {0:N1}s : {1} OK / {2} FAIL' -f $sw.Elapsed.TotalSeconds, $ok, $fail) -ForegroundColor Green;" ^
  "if ($fail -gt 0) { exit 1 }"

echo.
pause
endlocal
