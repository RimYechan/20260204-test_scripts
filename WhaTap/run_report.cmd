@echo off
rem 와탭 서버 리소스 Teams 보고 실행기 (업무용 VDI)
rem 버전이 바뀌면 SCRIPT 한 줄만 고친다. 사용 예: run_report.cmd -Check
chcp 65001 >nul
set SCRIPT=WhaTap_TeamsReport_v1.2.0.ps1
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0%SCRIPT%" %*
exit /b %ERRORLEVEL%
