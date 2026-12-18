# 변경 이력

버전 규칙: `주.부.수정` — 파일 이름(`WhaTap_TeamsReport_v<버전>.js`)과 스크립트 안 `VERSION`, git 태그를 같이 올린다.
새 버전을 만들면 `run_report.cmd` / `run_report.sh` 의 `SCRIPT=` 한 줄만 바꾼다.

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
