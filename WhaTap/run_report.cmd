@echo off
@echo off
rem WhaTap Teams report launcher (work VDI)
rem The newest WhaTap_TeamsReport_v*.ps1 in this folder is used (.ps1.txt is fine too).
rem Example: run_report.cmd -Check
rem Step 1 reads the .ps1 as UTF-8 (BOM or not) or ANSI and writes a clean UTF-8 BOM copy to %TEMP%.
rem Step 2 runs that copy. So copy-paste / missing BOM / ANSI save cannot break the script.
chcp 65001 >nul
set "SCRIPT="
set "HERE=%~dp0"
set "HERE_NS=%HERE:~0,-1%"
set "RUNCOPY=%TEMP%\WhaTap_TeamsReport_run.ps1"
cd /d "%HERE%"
for /f "delims=" %%F in ('dir /b /a-d /o:n "WhaTap_TeamsReport_v*.ps1*" 2^>nul') do set "SCRIPT=%%F"
if not defined SCRIPT (
  echo [ERROR] WhaTap_TeamsReport_v*.ps1 not found in "%HERE_NS%". Files here:
  dir /b
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$b = [IO.File]::ReadAllBytes('%HERE%%SCRIPT%'); try { $t = (New-Object Text.UTF8Encoding($false, $true)).GetString($b) } catch { $t = [Text.Encoding]::Default.GetString($b) }; [IO.File]::WriteAllText('%RUNCOPY%', $t.TrimStart([char]0xFEFF), (New-Object Text.UTF8Encoding($true)))"
if errorlevel 1 (
  echo [ERROR] failed to prepare %SCRIPT%
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%RUNCOPY%" -ScriptDir "%HERE_NS%" %*
exit /b %ERRORLEVEL%
