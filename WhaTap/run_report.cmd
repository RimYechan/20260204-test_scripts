@echo off
rem 작업 스케줄러가 호출하는 실행기. 버전이 바뀌면 SCRIPT 한 줄만 고친다.
set SCRIPT=WhaTap_TeamsReport_v1.1.0.js
cd /d "%~dp0"
node "%SCRIPT%" %*
