# IP 국가조회 도구 (v1.0.0)

IP 목록을 넣으면 국내/해외, 국가, 소유기관을 표나 엑셀용 CSV로 보여 준다.

- Python **3.5 이상**에서 실행한다. `pip install`은 필요 없다.
- 조회는 PC 안의 DB 파일로만 한다. **IP를 외부로 보내지 않는다.**

## 1. Python 확인
1. 시작 메뉴 → **Anaconda Prompt** 실행 (아나콘다를 설치하면 생기는 명령창)
2. 아래를 입력해 `Python 3.5` 이상이 나오는지 본다.
   ```
   python --version
   ```

## 2. 폴더에 파일 넣기
1. 폴더를 만든다: `C:\IPLookup` (권한이 없으면 `C:\Users\<본인계정>\IPLookup`. 아래 경로도 바꿔 읽는다)
2. 이 GitHub 폴더에서 `ip_lookup_v1.0.0.py`를 연다 → 오른쪽 위 **Download raw file** 버튼 → 위 폴더에 넣는다.
   - 복사·붙여넣기로 옮길 때는 메모장에서 인코딩 **UTF-8**, 파일 형식 **모든 파일**로 저장한다.

`test` 폴더와 문서 파일은 회사 PC에 필요 없다.

## 3. DB 파일 받기 (MaxMind 무료 계정)
MaxMind는 IP별 국가 정보를 만드는 회사이고, GeoLite2는 그 회사의 무료 DB다.

1. 가입: https://www.maxmind.com/en/create-account
2. 로그인 후 **Download Files** 메뉴: https://www.maxmind.com/en/accounts/current/geoip/downloads
3. **MMDB** 형식으로 받는다. (CSV 형식은 쓸 수 없음)

| DB | 필요 여부 | 내용 |
|---|---|---|
| GeoLite2 Country | 필수 | 국가 |
| GeoLite2 ASN | 선택 | 소유기관, ASN(통신망 번호) |

4. 압축을 풀어 `.mmdb` 파일을 `C:\IPLookup`에 넣는다. 압축에서 나온 폴더째 넣어도 찾는다.
   - `.tar.gz`인데 풀 프로그램이 없으면, 받은 폴더에서 `tar -xf 파일이름.tar.gz`

넣은 뒤 모습:
```
C:\IPLookup\
 ├─ ip_lookup_v1.0.0.py
 ├─ GeoLite2-Country.mmdb
 └─ GeoLite2-ASN.mmdb
```

## 4. 첫 실행
Anaconda Prompt에서:
```
cd /d C:\IPLookup
python ip_lookup_v1.0.0.py 8.8.8.8 168.126.63.1 192.168.0.1 999.1.1.1
```

이렇게 나오면 정상이다.

| IP | 기대 결과 |
|---|---|
| 8.8.8.8 | 해외 / US |
| 168.126.63.1 | 국내 / KR |
| 192.168.0.1 | 사설·특수 IP |
| 999.1.1.1 | 형식 오류 |

## 5. 목록 파일로 조회해 엑셀로 저장
1. 메모장에 IP를 한 줄에 하나씩 적어 `C:\IPLookup\목록.txt`로 저장한다.
   ```
   8.8.8.8
   1[.]1[.]1[.]1
   168.126.63.1   # 메모 가능
   ```
   - 보안 공지에 쓰는 `1[.]1[.]1[.]1` 표기도 그대로 읽는다.
   - `1.2.3.0/24` 같은 대역과 `1.2.3.4:80` 같은 포트 표기는 형식 오류로 나온다.
2. 실행한다.
   ```
   python ip_lookup_v1.0.0.py -f 목록.txt -o 결과.csv
   ```
3. `결과.csv`를 엑셀로 연다. 같은 이름으로 다시 실행하면 **덮어쓴다**.

## 상태 열의 뜻
| 상태 | 뜻 |
|---|---|
| 정상 | 사용 국가 확인 |
| 등록국가 기준 | 사용 국가 정보가 없어 IP를 등록한 국가로 표시 |
| 국가 정보 없음 | DB에 IP는 있으나 국가가 없음 |
| DB에 없음 | DB에 없는 IP |
| 사설·특수 IP | 사내망 등 국가가 없는 IP |
| 형식 오류 | IP 형식이 아님 |

국가는 추정값이다. VPN·클라우드 IP는 실제 사용자 위치와 다를 수 있으므로, 국가만 보고 차단하지 않는다.

## 오류가 날 때
| 화면 | 조치 |
|---|---|
| `python`을 찾을 수 없음 | 일반 명령창 대신 Anaconda Prompt에서 실행 |
| `can't open file` | `cd /d C:\IPLookup`을 먼저 실행, 파일 이름 확인 |
| `SyntaxError` | Python 3인지 확인. 붙여넣어 만든 파일이면 UTF-8로 다시 저장 |
| `GeoLite2-Country.mmdb 없음` | 화면에 나온 폴더에 DB 파일 넣기 |
| `mmdb 파일이 아니거나 손상됨` | MMDB 형식으로 다시 받아 압축 풀기 |
| `저장 실패` | 엑셀에서 열어 둔 결과 파일을 닫고 다시 실행 |

## DB 교체
- DB가 30일을 넘으면 실행할 때 알려 준다. 3단계처럼 새로 받아 바꿔 넣는다.
- MaxMind 이용 조건상 새 DB가 나오면 30일 안에 이전 DB를 삭제해야 한다.
- DB와 IP 목록(`.mmdb`, `.txt`, `.csv`)은 이 공개 저장소에 올리지 않는다. (`.gitignore`로 제외)
