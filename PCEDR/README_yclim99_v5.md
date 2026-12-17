# CrowdStrike 일일보고 v5

이전 버전(`_yclim99`, `_v2`~`_v4`)은 그대로 유지

## 실행

1. `CrowdStrike_DateAUTO_yclim99_v5.ps1`만 `C:\CSReport_yclim99`에 추가 (화면 복사·붙여넣기 금지: 한글 깨짐)
2. 설정 파일은 쓰던 `falcon_config_yclim99.json` 그대로 사용
3. 실행 (Teams로 실제 전송됨)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\CSReport_yclim99\CrowdStrike_DateAUTO_yclim99_v5.ps1
```

## 바뀐 점

| 항목 | 내용 |
|---|---|
| 비율 | 정수만 표시 (소수점 버림), 1% 미만은 표시하지 않음 |
| 증감 | 탐지, 차단, 센서의 모든 줄에 표시. ▲ 증가 / ▼ 감소 / - 변동 없음 |

## 증감 기준

| 항목 | 비교 대상 | 빈칸인 경우 |
|---|---|---|
| 탐지, 차단 | CrowdStrike에서 전일 건수를 다시 조회 | 전일 조회 실패 |
| 센서 | `Report_CSV`의 전일 CSV | 전일 CSV 없음 |

- `Report_CSV`의 CSV를 지우거나 이름을 바꾸면 센서 증감이 표시되지 않음
- `-TargetDate`로 지난 날짜를 실행하면 그 날짜 CSV에 **현재** 센서 수량이 저장되어 다음 비교가 달라질 수 있음
