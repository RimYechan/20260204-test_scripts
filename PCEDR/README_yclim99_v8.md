# CrowdStrike 일일보고 v8

이전 버전(`_yclim99`, `_v2`~`_v7`)은 그대로 유지

## 실행

1. `CrowdStrike_DateAUTO_yclim99_v8.ps1`만 `C:\CSReport_yclim99`에 추가 (화면 복사·붙여넣기 금지: 한글 깨짐)
2. 설정 파일은 쓰던 `falcon_config_yclim99.json` 그대로 사용
3. 매일 아침 아래 명령 실행 (Teams로 실제 전송됨)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\CSReport_yclim99\CrowdStrike_DateAUTO_yclim99_v8.ps1
```

## 보고 날짜

| 실행 | 보고 날짜 |
|---|---|
| 화~금 아침 | 어제 하루 |
| 월요일 아침 | 금·토·일 3일, 카드 1장 |
| 휴무 다음 날 | 기간 직접 지정 (아래) |
| 특정 하루 다시 보내기 | `-TargetDate "2026-12-17"` |

휴무 다음 날 예 (12/24~12/27을 한 번에):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\CSReport_yclim99\CrowdStrike_DateAUTO_yclim99_v8.ps1 -StartDate "2026-12-24" -EndDate "2026-12-27"
```

- `-EndDate`를 빼면 어제까지
- 4일 이상이면 3일씩 나눠 카드 여러 장 전송, 센서는 마지막 장에만
- 한 번에 최대 14일, 오늘 날짜는 조회하지 않음

## 바뀐 점

| 항목 | 내용 |
|---|---|
| 구분 줄 | 진한 검정 굵은 글씨 |
| 날짜 제목 | 구분 줄 위(하루) 또는 날짜 묶음마다(여러 날)에 `12/17 (목)` |
| 구분선 | 탐지 / 차단 / 센서 사이에 선 |
| 탐지·차단 증감 | 각 날짜의 바로 전날과 비교 |
| 센서 | 실행 시각의 현재 수량을 한 번만 표시. 보고 날짜보다 앞선 CSV 중 가장 최근 것과 비교 (월요일은 목요일 자 CSV) |
| CSV | 날짜마다 1개씩 저장. 센서 수량은 마지막 날짜 파일에만 |
