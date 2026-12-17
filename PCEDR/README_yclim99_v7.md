# CrowdStrike 일일보고 v7

이전 버전(`_yclim99`, `_v2`~`_v6`)은 그대로 유지

## 실행

1. `CrowdStrike_DateAUTO_yclim99_v7.ps1`만 `C:\CSReport_yclim99`에 추가 (화면 복사·붙여넣기 금지: 한글 깨짐)
2. 설정 파일은 쓰던 `falcon_config_yclim99.json` 그대로 사용
3. 실행 (Teams로 실제 전송됨)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\CSReport_yclim99\CrowdStrike_DateAUTO_yclim99_v7.ps1
```

## 바뀐 점

| 항목 | 내용 |
|---|---|
| Teams 카드 | 맨 위에 구분 줄 추가: 구분 / 항목 / 수량 / 전일 대비 |
| CSV | v6와 같음. 실행할 때마다 `Report_CSV`에 새 파일 저장 |
| 센서 증감 | v6와 같음. 전일 CSV 중 가장 최근 파일과 비교 |
