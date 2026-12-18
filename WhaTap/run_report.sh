#!/usr/bin/env bash
# Linux cron 실행기. 버전이 바뀌면 SCRIPT 한 줄만 고친다.
SCRIPT=WhaTap_TeamsReport_v1.1.0.js
cd "$(dirname "$0")" && exec node "$SCRIPT" "$@"
