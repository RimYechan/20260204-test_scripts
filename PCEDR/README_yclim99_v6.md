# CrowdStrike 일일보고 v6

이전 버전(`_yclim99`, `_v2`~`_v5`)은 그대로 유지

## 실행

1. `CrowdStrike_DateAUTO_yclim99_v6.ps1`만 `C:\CSReport_yclim99`에 추가 (화면 복사·붙여넣기 금지: 한글 깨짐)
2. 설정 파일은 쓰던 `falcon_config_yclim99.json` 그대로 사용
3. 실행 (Teams로 실제 전송됨)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\CSReport_yclim99\CrowdStrike_DateAUTO_yclim99_v6.ps1
```

## 바뀐 점 (Teams 카드는 v5와 같음)

| 항목 | v2~v5 | v6 |
|---|---|---|
| CSV 저장 | 같은 날짜면 기존 파일에 덮어씀 | 실행할 때마다 새 파일 |
| CSV 이름 | `falcon_daily_report_보고날짜_yclim99.csv` | `falcon_daily_report_보고날짜_yclim99_실행시각.csv` |
| 센서 증감 비교 | 전일 CSV | 전일 CSV 중 가장 최근 파일 (v2~v5가 만든 파일도 인식) |

예: `falcon_daily_report_2026-12-16_yclim99_20261217-143205.csv`

`Report_CSV`의 전일 파일을 지우면 센서 증감이 표시되지 않음
