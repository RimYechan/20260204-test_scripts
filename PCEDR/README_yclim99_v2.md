# CrowdStrike 일일보고 v2

기존 버전: `CrowdStrike_DateAUTO_yclim99.ps1` (그대로 유지)

## 적용

1. `CrowdStrike_DateAUTO_yclim99_v2.ps1`만 `C:\CSReport_yclim99`에 추가 (화면 복사·붙여넣기 금지: 한글 깨짐)
2. 설정 파일은 쓰던 `falcon_config_yclim99.json` 그대로 사용
3. 실행 (Teams로 실제 전송됨)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\CSReport_yclim99\CrowdStrike_DateAUTO_yclim99_v2.ps1
```

## 바뀐 점

| 항목 | 내용 |
|---|---|
| CSV | `Report_CSV` 폴더에 저장 (자동 생성) |
| 보고서 표 | `Report_HTML` 폴더에 저장, **전체 복사** 버튼으로 Confluence에 붙여넣기 |
| Other Sensor | Windows, Mac, Linux가 아닌 센서만 직접 조회, 상세는 실행 화면에만 표시 |
| 총 센서 수량 | Other Sensor 아래에 추가 |
| Teams 카드 | 탐지 / 차단 / 센서로 구분 |
