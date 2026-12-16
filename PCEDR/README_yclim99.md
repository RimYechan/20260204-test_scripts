# CrowdStrike 일일보고 (테스트용 수정본)

원본: https://github.com/LieRunner/Automatic_Work/tree/master/PCEDR

## 사용 순서

1. 저장소 첫 화면에서 **Code > Download ZIP**으로 받기 (화면 복사·붙여넣기 금지: 한글 깨짐)
2. `PCEDR` 폴더의 파일을 새 폴더 `C:\CSReport_yclim99`에 넣기
3. `falcon_config_yclim99.json` 수정
   - `TeamsWebhookUrl`: ★★★ 표시 자리에 새 웹훅 링크
   - `ClientId`, `ClientSecret`: 기존에 쓰던 값
4. 실행 (Teams로 실제 전송됨)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\CSReport_yclim99\CrowdStrike_DateAUTO_yclim99.ps1
```

## 주의

공개 저장소이므로 값을 입력한 설정 파일은 다시 올리지 않기

## 선택 설정

| 항목 | 기본값 | 변경 시 |
|---|---|---|
| `SendWhenZero` | `false` | `true`: 0건인 날도 전송 |
| `ActiveSensorDays` | `0` (등록된 전체) | `7`: 최근 7일 내 접속한 센서만 |
