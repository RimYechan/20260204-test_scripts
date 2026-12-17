# CrowdStrike 일일보고 v4

이전 버전(`_yclim99`, `_v2`, `_v3`)은 그대로 유지

## 1. 파일 추가

`CrowdStrike_DateAUTO_yclim99_v4.ps1`만 `C:\CSReport_yclim99`에 추가 (화면 복사·붙여넣기 금지: 한글 깨짐)

설정 파일은 쓰던 `falcon_config_yclim99.json` 그대로 사용

## 2. Teams 워크플로우 정리

v3 안내에 따라 추가한 메시지 게시 단계(`copyHtml`)가 있으면 삭제. 추가한 적 없으면 할 일 없음

## 3. 실행 (Teams로 실제 전송됨)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\CSReport_yclim99\CrowdStrike_DateAUTO_yclim99_v4.ps1
```

## 바뀐 점

| 항목 | 내용 |
|---|---|
| Teams | 확인용 카드 하나만 전송, 복사용 표 제거 |
| 센서 | 총 센서 수량 대비 비율 표시, 예: `1,234(96%)` |
| 비율 | 정수로 반올림, 1% 미만과 99% 초과는 소수점 한 자리 |
| CSV | `Report_CSV` 폴더에 계속 저장 (비율 없이 수량만) |
