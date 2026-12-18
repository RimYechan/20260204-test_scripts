# WhaTap → Teams 서버 리소스 현황 보고

사내 와탭 콘솔에서 리눅스 서버 6대의 CPU / 메모리 / 디스크 사용률을 가져와, 정해진 시간마다 Teams 채널에 표로 올린다.

## 구조
```
[리눅스 6대] 와탭 에이전트 ──수치──▶ [사내 와탭 콘솔 :8080]
                                        │
                                        ├─ ① 이벤트 알림 (콘솔 → Teams, 콘솔 화면에서 설정 · 완료)
                                        │
                                        └─ ② 정기 보고 (이 스크립트가 콘솔에 요청 → Teams)
```
- 6대 서버에는 아무것도 설치하지 않는다. 스크립트는 콘솔에만 접속한다.
- 스크립트를 돌릴 장비 조건: **콘솔(:8080) 접속 가능 + 인터넷(Teams) 접속 가능 + Node.js 18 이상**

| 파일 | 용도 |
|---|---|
| `WhaTap_TeamsReport_v1.1.0.js` | 본체 (외부 패키지 없음) |
| `whatap_config.example.json` | 설정 예시 → `whatap_config.json` 으로 복사 |
| `run_report.sh` / `run_report.cmd` | 스케줄러 실행기 (Linux / Windows) |
| `test/mock_test.js` | 가짜 콘솔·Teams 로 전체 흐름 시험 |
| `CHANGELOG.md` | 버전별 변경 내용 |

## 직접 입력할 값 ⚠️
`whatap_config.json` 안의 **`<<직접입력: ...>>`** 를 모두 바꾼다. 하나라도 남아 있으면 스크립트가 항목 이름을 출력하고 멈춘다.

| 항목 | 표시 | 어디서 찾나 |
|---|---|---|
| `apiBase` | `http://<<직접입력: 와탭 콘솔 IP>>:8080` | 와탭 콘솔 접속 주소창의 IP (포트 8080 그대로) |
| `projects[0].token` | `<<직접입력: 와탭 프로젝트 API 토큰>>` | 콘솔 → 해당 프로젝트 → 프로젝트 관리 → API 토큰 |
| `teamsWebhookUrl` | `<<직접입력: Teams 워크플로 웹훅 URL>>` | ① 이벤트 알림 테스트 때 쓴 Teams 워크플로 URL 그대로 |

확인만 하면 되는 값:

| 항목 | 기본값 | 확인 |
|---|---|---|
| `projects[0].pcode` | `4` | 콘솔 주소 `/project/sms/4/…` 의 숫자. 다르면 바꾼다 |
| `servers` | `[]` (전부) | 6대만 보려면 콘솔에 보이는 서버 이름을 적는다 |
| `thresholds` | CPU 70/90 · MEM 80/90 · DISK 80/90 | 주의/위험 기준 % |
| `sendMode` | `always` | `issues` 로 바꾸면 이상 있을 때만 보냄 |
| `apiPaths` | `/open/json/sm`, `/open/json/infra_cpu` | 콘솔 버전에 따라 다르면 여기만 바꾼다 |

`whatap_config.json` 은 `.gitignore` 에 있어 커밋되지 않는다. 토큰·URL을 채팅이나 메일에 붙여 넣지 않는다.

## 처음 실행 (순서대로)
```
node WhaTap_TeamsReport_v1.1.0.js --check            # 설정 검사 + 콘솔 접속 확인
node WhaTap_TeamsReport_v1.1.0.js --test-teams       # Teams 테스트 카드
node WhaTap_TeamsReport_v1.1.0.js --dry-run --dump   # 수치 확인, 원본은 dump/ 에 저장
node WhaTap_TeamsReport_v1.1.0.js                    # 실제 전송
```
- `--check` 에서 `HTTP 404` → 콘솔의 Open API 경로가 다르다. `apiPaths` 를 확인.
- `HTTP 401/403` → 토큰 또는 pcode 가 틀렸다.
- `--dry-run` 결과의 CPU/MEM/DISK 가 `-` → 응답 필드 이름이 다르다. `dump/` 원본(토큰·IP 가린 것)을 보고 스크립트의 `cpuPercent` / `memPercent` / `diskMax` 를 맞춘다.

## 자동 실행
**Linux cron** (매일 09:00) — 경로는 실제 위치로:
```
0 9 * * * /<<직접입력: 설치 경로>>/run_report.sh >> /<<직접입력: 설치 경로>>/logs/cron.log 2>&1
```
4시간마다: `0 */4 * * *`

**Windows 작업 스케줄러** (매일 09:00):
```
schtasks /Create /TN "WhaTap Teams Report" /TR "<<직접입력: 설치 경로>>\run_report.cmd" /SC DAILY /ST 09:00
```

## 결과
- Teams 카드: 맨 위 색 = 가장 나쁜 상태, 정상·주의·위험·중지 개수, 서버별 CPU·MEM·DISK
- 로그: `logs/YYYY-MM-DD.log` (토큰은 앞 4자리만)
- 종료 코드: 0 성공 / 1 설정·전송·점검 오류 / 2 모든 프로젝트 조회 실패

## 시험
```
node test/mock_test.js
```
