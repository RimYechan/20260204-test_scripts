# WhaTap → Teams 서버 리소스 현황 보고 (v1.3.0, PowerShell)

사내 와탭 콘솔에서 리눅스 서버 6대의 CPU / 메모리 / 디스크 사용률을 가져와, 정해진 시간마다 Teams 채널에 카드로 올린다.
**업무용 클라우드 VDI**에서 실행한다. 설치할 프로그램은 없다 (Windows PowerShell 5.1 기본 내장).

## 구조
```
[리눅스 6대] 와탭 에이전트 ──수치──▶ [와탭 콘솔 :8080]
                                        │      └─ ① 이벤트 알림 ──▶ Teams   (콘솔 화면에서 설정 · 완료)
                                        │ 조회
                                        ▼
                              [업무용 클라우드 VDI]
                               run_report.cmd (작업 스케줄러)
                                        └─ ② 정기 현황 보고 ──▶ Teams
[보안 클라우드 VDI] : 이 작업에는 사용하지 않음
```

---

## 0. 준비물
| # | 준비물 | 어디서 |
|---|---|---|
| 1 | 와탭 콘솔 IP | 업무용 VDI 브라우저에서 콘솔 접속할 때 주소창 (`http://IP:8080/...`) |
| 2 | 와탭 프로젝트 API 토큰 | 2단계 참고 |
| 3 | Teams 워크플로 웹훅 URL | ① 이벤트 알림 등록 때 쓴 URL 그대로 |

---

## 1. 파일 받아서 넣기 (업무용 VDI)
1. 업무용 VDI에 폴더를 만든다: **`C:\WhaTapReport`**
   - C 드라이브에 만들 권한이 없으면 `C:\Users\<본인계정>\WhaTapReport` 도 된다. 아래 경로를 모두 그 경로로 바꿔 읽는다.
2. 이 GitHub 폴더(`WhaTap/`)에서 아래 **3개 파일**만 그 폴더에 넣는다.
   - GitHub 접속이 안 되면 다른 PC에서 받아 사내 자료전송으로 옮긴다.

| 파일 | 넣는 곳 | 하는 일 |
|---|---|---|
| `WhaTap_TeamsReport_v1.3.0.ps1` | `C:\WhaTapReport\` | 본체 |
| `run_report.cmd` | `C:\WhaTapReport\` | 실행기 (스케줄러용) |
| `whatap_config.example.json` | `C:\WhaTapReport\` | 설정 견본 |

`README.md`, `CHANGELOG.md`, `test\` 폴더는 VDI에 필요 없다.

3. 옮기는 방법 (둘 중 하나)
   - **권장**: GitHub에서 파일을 열고 오른쪽 위 **다운로드 버튼(Download raw file)** 으로 파일째 받는다.
   - 복사·붙여넣기로 메모장에 옮겨도 된다. 저장할 때 인코딩은 아무거나 괜찮다 (실행기가 알아서 읽음).
     - 단, 파일 이름과 확장자(`.ps1`, `.cmd`, `.json`)는 정확히. 메모장이 `.txt` 를 붙이지 않게 "파일 형식: 모든 파일" 선택.
4. 파일을 인터넷에서 받았다면 **차단 해제**: 파일 우클릭 → 속성 → 아래쪽 `차단 해제` 체크 → 확인 (3개 모두)
5. **`.ps1` 파일을 직접 실행하지 않는다.** 항상 `run_report.cmd` 로 실행한다.

넣은 뒤 모습:
```
C:\WhaTapReport\
 ├─ WhaTap_TeamsReport_v1.3.0.ps1
 ├─ run_report.cmd
 ├─ whatap_config.example.json
 └─ whatap_config.json        ← 3단계에서 만든다
```

---

## 2. 와탭 API 토큰 받기
1. 와탭 콘솔 접속 → 웹키퍼 서버 프로젝트 선택
2. **프로젝트 관리** → **API 토큰** → 복사
   - 메뉴가 안 보이면 프로젝트 권한 문제다. 콘솔 관리자에게 API 토큰 조회 권한을 요청한다.
3. 주소창 `/project/sms/4/...` 의 숫자 = **프로젝트 코드(pcode)** → 보통 `4`

---

## 3. 설정 파일 만들기 ⚠️ 직접 입력
1. `whatap_config.example.json` 을 복사 → 이름을 **`whatap_config.json`** 으로 바꾼다.
2. 메모장으로 연다 (우클릭 → 연결 프로그램 → 메모장).
3. **`<<직접입력: ...>>` 3곳**을 바꾼다. `<<` `>>` 까지 지우고 값만 남긴다. 큰따옴표 `"` 는 그대로 둔다.

| 항목 | 바꾸기 전 | 바꾼 후 (예) |
|---|---|---|
| `apiBase` | `"http://<<직접입력: 와탭 콘솔 IP>>:8080"` | `"http://10.1.2.3:8080"` |
| `token` | `"<<직접입력: 와탭 프로젝트 API 토큰>>"` | `"ABCD1234..."` |
| `teamsWebhookUrl` | `"<<직접입력: Teams 워크플로 웹훅 URL>>"` | `"https://....logic.azure.com/..."` |

확인할 값 (`thresholds`, `sendMode`, `bar` 는 견본에 없음. 바꿀 때만 줄을 추가):

| 항목 | 기본값 | 바꿀 때 |
|---|---|---|
| `pcode` | `4` | 2단계에서 본 숫자가 다르면 |
| `servers` | `[]` = 전부 (이름순) | 서버 고정 + **표시 순서**: `["서버이름1", "서버이름2"]` (콘솔에 보이는 이름 그대로, 적은 순서대로 표시) |
| `thresholds` | CPU 70/90 · MEM 80/90 · DISK 80/90 | 주의/위험 기준 % |
| `sendMode` | `"always"` | `"issues"` = 이상 있을 때만 보냄 |
| `bar` | `"image"` | 막대가 안 보이거나 깨지면 `"text"` (글자 막대), 빼려면 `"none"` |

4. 저장: **파일 → 저장** (인코딩은 UTF-8 권장, ANSI도 읽힘)
5. 이 파일에는 토큰과 URL이 들어 있다. 메일·메신저·GitHub에 올리지 않는다.

`<<직접입력` 이 하나라도 남아 있으면 실행할 때 이렇게 알려 주고 멈춘다:
```
[ERROR] 직접 입력하지 않은 값이 1개 있습니다 (C:\WhaTapReport\whatap_config.json):
  - projects[0].token
```

---

## 4. 순서대로 실행해 보기
1. 시작 → `cmd` 입력 → **명령 프롬프트** 열기
2. 폴더로 이동:
   ```
   cd /d C:\WhaTapReport
   ```
3. 아래 4개를 **순서대로** 실행한다. 앞 단계가 통과해야 다음으로 간다.

| 순서 | 명령 | 통과 기준 | 안 되면 |
|---|---|---|---|
| ① | `run_report.cmd -Check` | `점검 통과: 콘솔 접속 OK, 서버 6대 확인` | 6. 문제 해결 |
| ② | `run_report.cmd -TestTeams` | Teams 채널에 **테스트 카드** 도착 (정상·주의·위험·중지 견본 4대, 막대 표시 확인) | URL 확인 / VDI에서 웹훅 주소 차단 여부 |
| ③ | `run_report.cmd -DryRun -Dump` | 서버별 수치가 `-` 가 아님 | `dump\` 원본 확인 (아래) |
| ④ | `run_report.cmd` | Teams에 **실제 현황 카드** 도착 | — |

③에서 수치가 `-` 로 나오면: `C:\WhaTapReport\dump\` 의 `.json` 파일을 열어 **토큰·IP를 가린 뒤** 공유 → 필드 이름을 맞춘 새 버전을 만든다.

---

## 5. 자동 실행 등록 (작업 스케줄러)
명령 프롬프트에서 한 줄 실행 (매일 09:00):
```
schtasks /Create /TN "WhaTap Teams Report" /TR "C:\WhaTapReport\run_report.cmd" /SC DAILY /ST 09:00
```

| 주기 | 바꿀 부분 |
|---|---|
| 매일 09:00 | `/SC DAILY /ST 09:00` |
| 평일 09:00 | `/SC WEEKLY /D MON,TUE,WED,THU,FRI /ST 09:00` |
| 4시간마다 | `/SC HOURLY /MO 4 /ST 09:00` |

등록 확인 / 바로 실행 / 삭제:
```
schtasks /Query /TN "WhaTap Teams Report"
schtasks /Run /TN "WhaTap Teams Report"
schtasks /Delete /TN "WhaTap Teams Report" /F
```
- VDI에 **로그인되어 있는 동안** 실행된다 (창만 닫아 연결이 끊긴 상태는 괜찮음, 로그아웃·종료 상태는 실행 안 됨).
- 실행할 때 검은 창이 잠깐 떴다가 닫힌다. 정상이다.
- 실행 결과는 `C:\WhaTapReport\logs\날짜.log` 에 남는다.

---

## 6. 문제 해결
| 증상 (로그 / 화면) | 원인 | 조치 |
|---|---|---|
| `직접 입력하지 않은 값이 N개` | 설정에 `<<직접입력` 남음 | 표시된 항목 채우기 |
| `설정 파일 오류: N번째 줄 · 항목 근처 · 이유` | 따옴표·괄호 깨짐 | 표시된 줄만 고치기. 둥근 따옴표, 빠지거나 남는 쉼표, 따옴표 없는 서버 이름은 자동으로 고쳐 읽음 |
| `원격 서버에 연결할 수 없습니다` | 콘솔 IP·포트 틀림 / VDI→콘솔 막힘 | 브라우저 주소창 IP와 비교 |
| `HTTP 401` / `HTTP 403` | 토큰 또는 pcode 틀림 | 2단계 다시 |
| `HTTP 404` | 콘솔의 Open API 경로가 다름 | 설정 `apiPaths` 확인, 원본 공유 |
| `응답에서 서버를 찾지 못함` | 응답 구조가 문서와 다름 | `-DryRun -Dump` 원본 공유 |
| `Teams 전송 실패` | 웹훅 URL 틀림 / VDI에서 차단 | URL 재확인, 사내 보안 담당에 허용 요청 |
| `스크립트를 실행할 수 없으므로` | 그룹 정책이 실행 정책 강제 | `run_report.cmd` 로 실행했는지 확인 → 그래도 안 되면 IT 담당 문의 |
| `Unexpected token` / `Missing closing` 등 빨간 구문 오류 다수 | `.ps1` 을 직접 실행했거나 v1.2.0 실행기 사용 | 최신 `run_report.cmd` 로 실행 |
| 카드에 막대 그림이 안 보임 | Teams가 카드 안 그림을 막음 | 설정에 `"bar": "text"` 추가 |
| 카드 한글 깨짐 | 설정 파일 인코딩 문제 | 메모장에서 UTF-8로 다시 저장 |

종료 코드: `0` 성공 / `1` 설정·전송·점검 오류 / `2` 모든 프로젝트 조회 실패

---

## 7. 새 버전으로 바꿀 때
1. 새 `WhaTap_TeamsReport_vX.Y.Z.ps1` 과 `run_report.cmd` 를 `C:\WhaTapReport\` 에 덮어 넣는다.
2. 옛 버전 `.ps1` 은 지운다.
3. `whatap_config.json` 은 그대로 쓴다. 작업 스케줄러도 다시 등록할 필요 없다.

## 개발용 시험 (VDI 아님)
Node.js가 있는 PC에서 가짜 콘솔·Teams로 전체 흐름 시험: `node test/mock_test.js`
