# CrowdStrike 일일보고 v3

이전 버전(`_yclim99`, `_v2`)은 그대로 유지

## 1. 파일 추가

`CrowdStrike_DateAUTO_yclim99_v3.ps1`만 `C:\CSReport_yclim99`에 추가 (화면 복사·붙여넣기 금지: 한글 깨짐)

설정 파일은 쓰던 `falcon_config_yclim99.json` 그대로 사용

## 2. Teams 워크플로우에 단계 추가 (한 번만)

메시지 1(확인용 카드)은 기존 워크플로우로 전송, 메시지 2(복사용 표)는 아래 단계가 필요

1. 기존 워크플로우 편집 화면 열기
2. 카드를 게시하는 단계 **뒤(반복 단계 바깥)** 에 새 작업 추가
3. Microsoft Teams의 **Post message in a chat or channel** 선택 (한글 화면에서는 이름이 다를 수 있음)
4. 게시 위치는 카드 게시 단계와 같은 채팅방
5. 메시지 칸에 아래 **식(Expression)** 입력 후 저장

```
triggerBody()?['copyHtml']
```

## 3. 실행 (Teams로 실제 전송됨)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\CSReport_yclim99\CrowdStrike_DateAUTO_yclim99_v3.ps1
```

어제 탐지가 0건이면 전송 없이 종료, 이때는 날짜 지정

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\CSReport_yclim99\CrowdStrike_DateAUTO_yclim99_v3.ps1 -TargetDate "2026-12-15"
```

## 바뀐 점

| 항목 | 내용 |
|---|---|
| 메시지 1 | 확인용 카드 (탐지 / 차단 / 센서 묶음, 색, 로고) |
| 메시지 2 | 복사용 표 (탐지→차단 숫자 6개, 센서 현황) |
| 숫자 | Teams에서 천 단위 쉼표, CSV는 쉼표 없음 |
| 보고서 표 파일 | 만들지 않음 (`Report_CSV`는 유지) |
