# 변경 이력

버전 규칙: `주.부.수정` — 파일 이름(`WhaTap_TeamsReport_v<버전>.ps1`)과 스크립트 안 `VERSION`, git 태그를 같이 올린다.
새 버전을 만들면 `run_report.cmd` 는 고칠 필요 없다 (폴더에서 가장 최신 .ps1 을 찾아 실행).

## v1.3.1 — 2026-12-22
- **카드 중복 제거**: CPU·MEM·DISK 이름을 제목 줄에 한 번만 표시, 서버 한 대를 한 줄로 표시
- 상태 글자는 주의·위험·중지일 때만 이름 아래에 표시
- 목록과 겹치던 문제 서버 요약 줄 삭제 (배경색으로 구분)
- 시험: 3묶음 동시 실행
- 삭제: `WhaTap_TeamsReport_v1.3.0.ps1`

## v1.3.0 — 2026-12-22
- **카드 디자인 변경**: 상태별 대수, 문제 서버 요약, 서버별 CPU·MEM·DISK 막대, 문제 서버 배경색
- 서버 순서: 설정 `servers` 에 적은 순서대로 표시 (비워 두면 이름순). 문제 서버는 위쪽 요약에 심각한 순으로 표시
- 서버 이름 전체 표시: 좁은 창에서는 자르지 않고 줄바꿈
- 수정: 정상·주의 아이콘이 빈 네모로 나오던 문제 → 이모지 제거, 글자와 색으로 표시
- 설정 `bar` 추가: `image`(기본) / `text` / `none`
- `-TestTeams` 카드에 정상·주의·위험·중지 견본 표시
- 삭제: `WhaTap_TeamsReport_v1.2.2.ps1`

## v1.2.2 — 2026-12-18
- **보안 수정: 설정 파일 오류 때 설정 원문(토큰·웹훅 URL)이 화면과 로그에 찍히던 문제** → v1.2.1 이하에서 오류가 났다면 `logs\*.log` 삭제
- 설정 파일의 흔한 실수를 고쳐 읽음: 둥근 따옴표, 특수 공백, 빠진/남는 쉼표, 따옴표 없는 서버 이름, `...`, 깨진 `"_설명"` 줄
- 못 고치는 오류는 줄 번호 · 항목 이름 · 이유로 표시
- 수정: `-Dump` 사용 시 로그 문구가 조회 결과에 섞여 실패하던 문제
- 실행기: 최신 .ps1 자동 찾기(`.ps1.txt` 포함), 못 찾으면 폴더 목록 표시
- 설정 견본을 필수 항목만 남겨 축소
- 삭제: `WhaTap_TeamsReport_v1.2.1.ps1`

## v1.2.1 — 2026-12-18
- **수정: VDI에서 구문 오류(Unexpected token / Missing closing …)로 실행 안 되던 문제**
  - 원인: 복사·붙여넣기로 옮기며 BOM이 빠진 UTF-8 → PowerShell 5.1이 ANSI로 읽어 한글 뒤 따옴표가 깨짐
  - `run_report.cmd` 가 .ps1 인코딩을 자동 판별(UTF-8 BOM 유무 / ANSI)해 깨끗한 UTF-8 BOM 사본을 %TEMP% 에 만들어 실행
  - 설정 파일(whatap_config.json)도 UTF-8 / ANSI 자동 판별
  - `-ScriptDir` 매개변수 추가 (실행기가 넘김: 로그·설정 위치 기준)
- README: 파일 옮기는 법, ".ps1 직접 실행 금지", 구문 오류 문제 해결 추가
- 삭제: `WhaTap_TeamsReport_v1.2.0.ps1`

## v1.2.0 — 2026-12-18
- **PowerShell 버전으로 전환** (업무용 VDI: Node 미설치, Windows PowerShell 5.1 기본 내장)
- `run_report.cmd`: 실행 정책 우회(-ExecutionPolicy Bypass) + UTF-8 콘솔로 ps1 실행
- 옵션 이름: `-Check`, `-TestTeams`, `-DryRun`, `-Dump`, `-Config`
- 한글 보존: 스크립트 UTF-8 BOM, 응답은 바이트를 UTF-8로 직접 해석, Teams 전송도 UTF-8 바이트
- README를 VDI 기준 단계별 가이드로 재작성 (파일 위치, 직접입력, 실행 순서, 작업 스케줄러, 문제 해결)
- 삭제: `WhaTap_TeamsReport_v1.1.0.js`, `run_report.sh` (Node·Linux용, 더 이상 사용 안 함)
- 설정 파일 형식은 v1.1.0과 같음

## v1.1.0 — 2026-12-18
- 사내 설치형 와탭 콘솔 기준으로 변경: `apiBase` 기본값 제거(필수), 예시 `http://<콘솔 IP>:8080`, pcode 4
- 설정의 `<<직접입력: ...>>` 표시: 남아 있으면 항목 이름을 모두 출력하고 중단
- `--check` 옵션: 설정 검사 + 콘솔 접속 확인 (Teams 전송 안 함)
- `apiPaths` 설정: 콘솔 버전마다 다른 Open API 경로 대응
- v1.0.0 스크립트 파일 삭제 (git 이력에는 남음, 태그 v1.0.0)

## v1.0.0 — 2026-12-18
- 최초 작성
- 와탭 Open API `/open/json/sm` 로 서버별 CPU·메모리·디스크(마운트 최댓값)·활성 상태 조회
- CPU 값이 없으면 `/open/json/infra_cpu` 로 보충
- Teams 워크플로 웹훅으로 Adaptive Card 표 전송 (정상/주의/위험/중지 집계, 심각한 순 정렬)
- 옵션: `--dry-run`, `--dump`, `--test-teams`, `--config`
- 설정: 임계치, 대상 서버 목록, `sendMode` (always / issues), 여러 프로젝트
- 미검증: 실제 와탭 응답 필드 이름 (문서 기준으로 작성, 가짜 서버로만 시험)
