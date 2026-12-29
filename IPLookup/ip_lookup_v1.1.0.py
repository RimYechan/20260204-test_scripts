# -*- coding: utf-8 -*-
"""IP 국가조회 도구 (Python 3.5 이상, 추가 설치 없음)

  python ip_lookup_v1.1.0.py 8.8.8.8 168.126.63.1
  python ip_lookup_v1.1.0.py -f 목록.txt -o 결과.csv

같은 폴더(또는 바로 아래 폴더)의 DB를 읽는다. IP를 외부로 보내지 않는다.
  dbip-country-lite-연-월.mmdb.gz  필수 (압축을 풀지 않아도 됨)
  dbip-asn-lite-연-월.mmdb.gz      선택 (소유기관, ASN)
GeoLite2-Country.mmdb, GeoLite2-ASN.mmdb도 쓸 수 있다.
DB 출처: IP Geolocation by DB-IP (https://db-ip.com), CC BY 4.0
"""
import argparse
import csv
import glob
import gzip
import io
import ipaddress
import os
import struct
import sys
import time
import unicodedata
import zlib

VERSION = '1.1.0'
HERE = os.path.dirname(os.path.abspath(__file__))
COLUMNS = ['IP', '구분', '국가코드', '국가명', '소유기관', 'ASN', '상태']
OLD_DB_DAYS = 35  # DB-IP Lite는 매월 1일쯤 새로 나온다
COUNTRY_DB = ('dbip-country-lite*.mmdb', 'GeoLite2-Country*.mmdb')
ASN_DB = ('dbip-asn-lite*.mmdb', 'GeoLite2-ASN*.mmdb')

# 파이썬 버전마다 is_private 판정이 달라 직접 정의한다.
SPECIAL_NETS = [ipaddress.ip_network(n) for n in (
    '0.0.0.0/8', '10.0.0.0/8', '100.64.0.0/10', '127.0.0.0/8', '169.254.0.0/16',
    '172.16.0.0/12', '192.0.0.0/24', '192.0.2.0/24', '192.168.0.0/16',
    '198.18.0.0/15', '198.51.100.0/24', '203.0.113.0/24', '224.0.0.0/4', '240.0.0.0/4',
    '::/128', '::1/128', '100::/64', '2001:db8::/32', 'fc00::/7', 'fe80::/10', 'ff00::/8',
)]

# 짧은 한국어 국가명. 여기 없는 나라는 DB의 한국어, 영어 이름 순으로 표시한다.
KO_NAMES = dict(item.split(':') for item in (
    'KR:대한민국 KP:북한 US:미국 CN:중국 JP:일본 TW:대만 HK:홍콩 MO:마카오 SG:싱가포르 '
    'VN:베트남 TH:태국 ID:인도네시아 MY:말레이시아 PH:필리핀 IN:인도 PK:파키스탄 '
    'BD:방글라데시 LK:스리랑카 NP:네팔 MM:미얀마 KH:캄보디아 LA:라오스 MN:몽골 '
    'KZ:카자흐스탄 UZ:우즈베키스탄 RU:러시아 UA:우크라이나 BY:벨라루스 MD:몰도바 '
    'GE:조지아 AM:아르메니아 AZ:아제르바이잔 GB:영국 IE:아일랜드 FR:프랑스 DE:독일 '
    'NL:네덜란드 BE:벨기에 LU:룩셈부르크 CH:스위스 AT:오스트리아 IT:이탈리아 ES:스페인 '
    'PT:포르투갈 SE:스웨덴 NO:노르웨이 DK:덴마크 FI:핀란드 IS:아이슬란드 PL:폴란드 '
    'CZ:체코 SK:슬로바키아 HU:헝가리 RO:루마니아 BG:불가리아 GR:그리스 HR:크로아티아 '
    'RS:세르비아 SI:슬로베니아 EE:에스토니아 LV:라트비아 LT:리투아니아 CY:키프로스 '
    'MT:몰타 AL:알바니아 TR:튀르키예 IL:이스라엘 IR:이란 IQ:이라크 SA:사우디아라비아 '
    'AE:아랍에미리트 QA:카타르 KW:쿠웨이트 JO:요르단 LB:레바논 SY:시리아 YE:예멘 '
    'AF:아프가니스탄 EG:이집트 ZA:남아프리카공화국 NG:나이지리아 KE:케냐 MA:모로코 '
    'DZ:알제리 TN:튀니지 LY:리비아 ET:에티오피아 GH:가나 SC:세이셸 CA:캐나다 MX:멕시코 '
    'PA:파나마 CU:쿠바 BZ:벨리즈 BR:브라질 AR:아르헨티나 CL:칠레 CO:콜롬비아 PE:페루 '
    'VE:베네수엘라 EC:에콰도르 AU:호주 NZ:뉴질랜드'
).split())


class DbError(Exception):
    pass


class MmdbReader(object):
    """MaxMind DB(.mmdb) 2.0 형식 읽기. https://maxmind.github.io/MaxMind-DB/"""
    MARKER = b'\xab\xcd\xefMaxMind.com'

    def __init__(self, path):
        try:
            with (gzip.open if path.endswith('.gz') else open)(path, 'rb') as f:
                self.buf = f.read()
        except (EOFError, zlib.error):
            raise DbError('압축 파일이 손상됨: ' + path)
        pos = self.buf.rfind(self.MARKER)
        if pos < 0:
            raise DbError('mmdb 파일이 아니거나 손상됨: ' + path)
        start = pos + len(self.MARKER)
        try:
            self.meta = self._decode(start, start)[0]
            self.node_count = self.meta['node_count']
            self.record_size = self.meta['record_size']
            self.ip_version = self.meta['ip_version']
            major = self.meta['binary_format_major_version']
        except (IndexError, KeyError, TypeError, ValueError, struct.error):
            raise DbError('mmdb 파일이 손상됨: ' + path)
        if major != 2 or self.record_size not in (24, 28, 32):
            raise DbError('지원하지 않는 mmdb 형식: ' + path)
        self.tree_size = self.node_count * self.record_size // 4
        self.data_start = self.tree_size + 16
        self.cache = {}

    def _child(self, node, right):
        size = self.record_size // 4
        b = self.buf[node * size:(node + 1) * size]
        if self.record_size == 28:
            if right:
                return ((b[3] & 0x0f) << 24) | int.from_bytes(b[4:7], 'big')
            return ((b[3] & 0xf0) << 20) | int.from_bytes(b[0:3], 'big')
        half = size // 2
        return int.from_bytes(b[half:] if right else b[:half], 'big')

    def get(self, ip):
        """ip: ipaddress 객체. 없으면 None."""
        if ip.version == 6 and self.ip_version == 4:
            return None
        # IPv4는 IPv6 트리의 ::/96 아래에 있다.
        bits = 128 if self.ip_version == 6 else 32
        value, node = int(ip), 0
        for shift in range(bits - 1, -1, -1):
            node = self._child(node, (value >> shift) & 1)
            if node >= self.node_count:
                break
        if node <= self.node_count:
            return None
        if node not in self.cache:
            offset = node - self.node_count + self.tree_size
            self.cache[node] = self._decode(offset, self.data_start)[0]
        return self.cache[node]

    def _decode(self, pos, base):
        """(값, 다음 위치). base: 포인터 기준 위치."""
        buf = self.buf
        ctrl = buf[pos]
        pos += 1
        kind = ctrl >> 5
        if kind == 1:
            n = (ctrl >> 3) & 3
            raw = int.from_bytes(buf[pos:pos + n + 1], 'big')
            if n < 3:
                raw += (ctrl & 7) << (8 * (n + 1))
            target = base + raw + (0, 2048, 526336, 0)[n]
            return self._decode(target, base)[0], pos + n + 1
        if kind == 0:
            kind = buf[pos] + 7
            pos += 1
        size = ctrl & 0x1f
        if size >= 29:
            n = size - 28
            size = (29, 285, 65821)[n - 1] + int.from_bytes(buf[pos:pos + n], 'big')
            pos += n
        if kind == 7:
            result = {}
            for _ in range(size):
                key, pos = self._decode(pos, base)
                result[key], pos = self._decode(pos, base)
            return result, pos
        if kind == 11:
            items = []
            for _ in range(size):
                item, pos = self._decode(pos, base)
                items.append(item)
            return items, pos
        if kind == 14:
            return bool(size), pos
        raw, pos = buf[pos:pos + size], pos + size
        if kind == 2:
            return raw.decode('utf-8'), pos
        if kind == 3:
            return struct.unpack('>d', raw)[0], pos
        if kind == 15:
            return struct.unpack('>f', raw)[0], pos
        if kind == 4:
            return raw, pos
        if kind == 8:
            return int.from_bytes(raw, 'big', signed=(size == 4)), pos
        if kind in (5, 6, 9, 10):
            return int.from_bytes(raw, 'big'), pos
        raise ValueError('알 수 없는 자료형 %d' % kind)


def find_db(patterns):
    """스크립트 폴더와 바로 아래 폴더에서 찾는다. 여러 개면 가장 최근에 만들어진 DB."""
    here = glob.escape(HERE)
    paths = [p for pattern in patterns for ext in ('', '.gz') for sub in ('', '*')
             for p in glob.glob(os.path.join(here, sub, pattern + ext))]
    readers = [MmdbReader(p) for p in paths]
    if not readers:
        return None
    return max(readers, key=lambda r: r.meta.get('build_epoch', 0))


def clean(text):
    """공백, 숨은 문자, 보안 공지식 표기(1[.]2[.]3[.]4)를 정리한다."""
    text = text.replace('\ufeff', '').replace('\u200b', '').strip().strip('"\',;').strip()
    return text.replace('[.]', '.').replace('(.)', '.').replace('[:]', ':')


def lookup(text, country_db, asn_db):
    """결과 한 줄(COLUMNS 순서)."""
    text = clean(text)
    try:
        ip = ipaddress.ip_address(text)
    except ValueError:
        return [text, '', '', '', '', '', '형식 오류']
    real = getattr(ip, 'ipv4_mapped', None) or ip
    if any(real.version == n.version and real in n for n in SPECIAL_NETS):
        return [text, '내부·특수', '', '', '', '', '사설·특수 IP']

    asn = (asn_db.get(real) if asn_db else None) or {}
    org = asn.get('autonomous_system_organization', '')
    number = asn.get('autonomous_system_number')
    as_text = 'AS%d' % number if number else ''

    record = country_db.get(real)
    if record is None:
        return [text, '', '', '', org, as_text, 'DB에 없음']
    status, country = '정상', record.get('country')
    if not country:
        status, country = '등록국가 기준', record.get('registered_country')
    code = (country or {}).get('iso_code', '')
    if not code:
        return [text, '', '', '', org, as_text, '국가 정보 없음']
    names = country.get('names', {})
    name = KO_NAMES.get(code) or names.get('ko') or names.get('en', '')
    return [text, '국내' if code == 'KR' else '해외', code, name, org, as_text, status]


def read_list(path):
    with open(path, 'rb') as f:
        raw = f.read()
    if raw[:2] in (b'\xff\xfe', b'\xfe\xff'):
        text = raw.decode('utf-16')
    else:
        try:
            text = raw.decode('utf-8-sig')
        except UnicodeDecodeError:
            text = raw.decode('cp949', 'replace')
    lines = [line.split('#')[0].strip() for line in text.splitlines()]
    return [line for line in lines if line]


def write_csv(path, rows):
    def safe(value):
        # 엑셀이 수식으로 실행하지 않게 한다.
        return "'" + value if value[:1] in ('=', '+', '-', '@') else value
    with open(path, 'w', encoding='utf-8-sig', newline='') as f:
        writer = csv.writer(f)
        writer.writerow(COLUMNS)
        writer.writerows([safe(v) for v in row] for row in rows)


def width(text):
    return sum(2 if unicodedata.east_asian_width(c) in 'WF' else 1 for c in text)


def print_table(rows):
    table = [COLUMNS] + rows
    widths = [max(width(row[i]) for row in table) for i in range(len(COLUMNS))]
    for index, row in enumerate(table):
        print('  '.join(v + ' ' * (w - width(v)) for v, w in zip(row, widths)).rstrip())
        if index == 0:
            print('  '.join('-' * w for w in widths))


def summary(rows):
    counts = {}
    for row in rows:
        key = row[1] or row[6]
        counts[key] = counts.get(key, 0) + 1
    return '총 %d건: ' % len(rows) + ', '.join(
        '%s %d' % (k, counts[k]) for k in sorted(counts))


def warn(message):
    print(message, file=sys.stderr)


def fix_console():
    """한글 윈도우(cp949)에 없는 글자가 나와도 멈추지 않게 한다."""
    for name in ('stdout', 'stderr'):
        stream = getattr(sys, name)
        if hasattr(stream, 'buffer'):
            encoding = stream.encoding
            setattr(sys, name, io.TextIOWrapper(
                stream.detach(), encoding=encoding, errors='replace', line_buffering=True))


def main():
    parser = argparse.ArgumentParser(description='IP 국가조회 (외부 전송 없음)')
    parser.add_argument('ips', nargs='*', metavar='IP', help='조회할 IP (여러 개 가능)')
    parser.add_argument('-f', '--file', help='IP 목록 파일 (한 줄에 하나)')
    parser.add_argument('-o', '--output', help='결과를 저장할 CSV 파일')
    parser.add_argument('--version', action='version', version=VERSION)
    args = parser.parse_args()
    if not args.ips and not args.file:
        parser.print_help()
        return 2
    if args.file and args.output and (
            os.path.normcase(os.path.abspath(args.file)) ==
            os.path.normcase(os.path.abspath(args.output))):
        warn('[오류] 목록 파일과 결과 파일의 이름이 같음')
        return 2

    targets = list(args.ips)
    if args.file:
        try:
            targets += read_list(args.file)
        except OSError as e:
            warn('[오류] 목록 파일을 열 수 없음: %s (%s)' % (args.file, e.strerror))
            return 2
    if not targets:
        warn('[오류] 조회할 IP 없음')
        return 2

    try:
        country_db = find_db(COUNTRY_DB)
        asn_db = find_db(ASN_DB)
    except (DbError, OSError) as e:
        warn('[오류] %s' % e)
        return 2
    if country_db is None:
        warn('[오류] 국가 DB(dbip-country-lite-연-월.mmdb.gz) 없음. 넣을 위치: ' + HERE)
        return 2
    if asn_db is None:
        warn('[참고] ASN DB(dbip-asn-lite-연-월.mmdb.gz) 없음: 소유기관·ASN은 빈칸')
    for db in (country_db, asn_db):
        if db:
            age = int((time.time() - db.meta.get('build_epoch', 0)) // 86400)
            if age > OLD_DB_DAYS:
                warn('[참고] %s DB가 %d일 지남: 새 파일로 교체 필요'
                     % (db.meta.get('database_type', ''), age))

    rows = [lookup(t, country_db, asn_db) for t in targets]
    if args.output:
        try:
            write_csv(args.output, rows)
        except OSError as e:
            warn('[오류] 저장 실패: %s (%s). 엑셀에서 열려 있으면 닫고 다시 실행'
                 % (args.output, e.strerror))
            return 2
        print('저장: ' + os.path.abspath(args.output))
    else:
        print_table(rows)
    print(summary(rows))
    if any(db and db.meta.get('database_type', '').startswith('DBIP')
           for db in (country_db, asn_db)):
        print('출처: IP Geolocation by DB-IP (https://db-ip.com)')
    return 0


if __name__ == '__main__':
    fix_console()
    sys.exit(main())
