# -*- coding: utf-8 -*-
"""가짜 DB로 하는 시험. 실행: python test/test_ip_lookup.py"""
import csv
import glob
import gzip
import importlib.util
import ipaddress
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = sorted(glob.glob(os.path.join(glob.escape(ROOT), 'ip_lookup_v*.py')))[-1]
spec = importlib.util.spec_from_file_location('ip_lookup', SCRIPT)
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)


def head(kind, size):
    if size < 29:
        low, extra = size, b''
    elif size < 285:
        low, extra = 29, bytes([size - 29])
    else:
        low, extra = 30, struct.pack('>H', size - 285)
    if kind > 7:
        return bytes([low, kind - 7]) + extra
    return bytes([kind << 5 | low]) + extra


def enc(v):
    if isinstance(v, bytes):  # 이미 만든 조각(포인터)
        return v
    if isinstance(v, bool):
        return head(14, int(v))
    if isinstance(v, str):
        raw = v.encode('utf-8')
        return head(2, len(raw)) + raw
    if isinstance(v, int):
        raw = v.to_bytes((v.bit_length() + 7) // 8, 'big')
        return head(9, len(raw)) + raw
    if isinstance(v, list):
        return head(11, len(v)) + b''.join(enc(x) for x in v)
    return head(7, len(v)) + b''.join(enc(k) + enc(x) for k, x in v.items())


def pointer(n):
    if n < 2048:
        return bytes([0x20 | n >> 8, n & 255])
    n -= 2048
    return bytes([0x28 | n >> 16, n >> 8 & 255, n & 255])


def build(path, nets, record_size, version, prefix=b'', epoch=None):
    """nets: [(대역, 값)]. prefix: 자료 영역 맨 앞에 둘 바이트."""
    data, nodes = prefix, [[None, None]]
    for net, value in nets:
        net = ipaddress.ip_network(net)
        length, bits = net.prefixlen, int(net.network_address)
        total = 32
        if version == 6:
            total = 128
            length += 96 if net.version == 4 else 0
        node = 0
        for i in range(length):
            bit = bits >> (total - 1 - i) & 1
            if i == length - 1:
                nodes[node][bit] = ('data', len(data))
            else:
                if nodes[node][bit] is None:
                    nodes.append([None, None])
                    nodes[node][bit] = len(nodes) - 1
                node = nodes[node][bit]
        data += enc(value)
    count, tree = len(nodes), b''
    for pair in nodes:
        l, r = [count if x is None else count + 16 + x[1] if isinstance(x, tuple) else x
                for x in pair]
        if record_size == 28:
            tree += (l & 0xffffff).to_bytes(3, 'big')
            tree += bytes([(l >> 24) << 4 | r >> 24]) + (r & 0xffffff).to_bytes(3, 'big')
        else:
            n = record_size // 8
            tree += l.to_bytes(n, 'big') + r.to_bytes(n, 'big')
    meta = {'node_count': count, 'record_size': record_size, 'ip_version': version,
            'binary_format_major_version': 2, 'binary_format_minor_version': 0,
            'build_epoch': int(epoch or time.time()), 'database_type': 'Test',
            'languages': ['en'], 'description': {'en': 'x' * 400}}
    with open(path, 'wb') as f:
        f.write(tree + b'\0' * 16 + data + tool.MmdbReader.MARKER + enc(meta))


def country(code, name):
    return {'iso_code': code, 'names': {'en': name}}


SHARED = enc(country('US', 'United States'))
PREFIX = SHARED + enc('p' * 3000) + enc(country('KR', 'South Korea'))
KR_AT = len(SHARED) + len(enc('p' * 3000))
NETS = [
    ('8.8.8.0/24', {'country': pointer(0)}),
    ('168.126.0.0/16', {'country': pointer(KR_AT), 'flag': True}),
    ('5.5.5.0/24', {'registered_country': country('FR', 'France')}),
    ('6.6.6.0/24', {'continent': {'code': 'EU'}}),
    ('7.7.7.7/32', {'country': country('ZW', 'Zimbabwe')}),
]


class LookupTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.db = os.path.join(self.dir, 'GeoLite2-Country.mmdb')
        self.script = shutil.copy(SCRIPT, self.dir)

    def tearDown(self):
        shutil.rmtree(self.dir)

    def run_tool(self, *args, **env):
        p = subprocess.Popen([sys.executable, self.script] + list(args), cwd=self.dir,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             env=dict(os.environ, PYTHONIOENCODING=env.get('enc', 'utf-8')))
        out, err = p.communicate()
        code = env.get('enc', 'utf-8')
        return p.returncode, out.decode(code), err.decode(code)

    def test_all_tree_formats(self):
        for size in (24, 28, 32):
            for version in (4, 6):
                nets = NETS + ([('2001:4860::/32', {'country': pointer(0)})]
                               if version == 6 else [])
                build(self.db, nets, size, version, PREFIX)
                db = tool.MmdbReader(self.db)

                def row(ip):
                    return tool.lookup(ip, db, None)
                self.assertEqual(row('8.8.8.8')[1:4], ['해외', 'US', '미국'])
                self.assertEqual(row('168.126.63.1')[1:4], ['국내', 'KR', '대한민국'])
                self.assertEqual(row('5.5.5.5')[2:], ['FR', '프랑스', '', '', '등록국가 기준'])
                self.assertEqual(row('6.6.6.6')[6], '국가 정보 없음')
                self.assertEqual(row('7.7.7.7')[3], 'Zimbabwe')
                self.assertEqual(row('7.7.7.8')[6], 'DB에 없음')
                self.assertEqual(row('::ffff:8.8.8.8')[2], 'US')
                self.assertEqual(row('2001:4860::8888')[2], 'US' if version == 6 else '')

    def test_28bit_high_nibble(self):
        db = tool.MmdbReader.__new__(tool.MmdbReader)
        db.record_size, db.buf = 28, bytes([1, 2, 3, 0xAB, 4, 5, 6])
        self.assertEqual(db._child(0, 0), 0xA010203)
        self.assertEqual(db._child(0, 1), 0xB040506)

    def test_special_and_invalid(self):
        for ip in ('192.168.0.1', '10.1.1.1', '172.31.0.1', '100.64.0.1', '127.0.0.1',
                   'fe80::1', '::1', '::ffff:10.0.0.1'):
            self.assertEqual(tool.lookup(ip, None, None)[6], '사설·특수 IP', ip)
        for ip in ('999.1.1.1', 'abc', '1.2.3', '1.2.3.4/24', '1.2.3.4:80'):
            self.assertEqual(tool.lookup(ip, None, None)[6], '형식 오류', ip)
        self.assertEqual(tool.clean(' "8[.]8[.]8[.]8", '), '8.8.8.8')

    def test_dbip_gz(self):
        gz = os.path.join(self.dir, 'dbip-country-lite-2026-12.mmdb.gz')
        build(self.db, NETS + [('9.9.9.0/24', {'country': {
            'iso_code': 'ZW', 'names': {'en': 'Zimbabwe', 'ko': '짐바브웨'}}})], 24, 6, PREFIX)
        with open(self.db, 'rb') as src:
            raw = src.read()
        os.remove(self.db)
        with gzip.open(gz, 'wb') as f:
            f.write(raw)
        code, out, err = self.run_tool('8.8.8.8', '9.9.9.9')
        self.assertEqual(code, 0, err)
        self.assertIn('US', out)
        self.assertIn('짐바브웨', out)
        with open(gz, 'rb') as f:
            cut = f.read()[:-20]
        with open(gz, 'wb') as f:
            f.write(cut)
        code, _, err = self.run_tool('8.8.8.8')
        self.assertEqual(code, 2)
        self.assertIn('손상됨', err)

    def test_cli(self):
        code, _, err = self.run_tool('8.8.8.8')
        self.assertEqual(code, 2)
        self.assertIn('국가 DB', err)

        build(self.db, NETS, 24, 6, PREFIX, epoch=time.time() - 40 * 86400)
        sub = os.path.join(self.dir, 'GeoLite2-ASN_20261228')
        os.mkdir(sub)
        build(os.path.join(sub, 'GeoLite2-ASN.mmdb'), [('8.8.8.0/24', {
            'autonomous_system_number': 15169,
            'autonomous_system_organization': 'GOOGLE \u0141'})], 24, 6)
        code, out, err = self.run_tool('8.8.8.8', '999.1.1.1', enc='cp949')
        self.assertEqual(code, 0, err)
        self.assertIn('AS15169', out)
        self.assertIn('40일 지남', err)

        for encoding in ('utf-8', 'utf-8-sig', 'utf-16', 'cp949'):
            with open(os.path.join(self.dir, 'list.txt'), 'w', encoding=encoding) as f:
                f.write('# 목록\n8.8.8.8\n\n168.126.63.1  # 메모\n=1+1\n')
            code, out, err = self.run_tool('-f', 'list.txt', '-o', 'out.csv')
            self.assertEqual(code, 0, err)
            with open(os.path.join(self.dir, 'out.csv'), 'rb') as f:
                self.assertTrue(f.read(3) == b'\xef\xbb\xbf')
            with open(os.path.join(self.dir, 'out.csv'), encoding='utf-8-sig', newline='') as f:
                rows = list(csv.reader(f))
            self.assertEqual([r[0] for r in rows],
                             ['IP', '8.8.8.8', '168.126.63.1', "'=1+1"])
        self.assertEqual(self.run_tool('-f', 'list.txt', '-o', 'list.txt')[0], 2)
        self.assertEqual(self.run_tool('-f', 'none.txt')[0], 2)

        with open(self.db, 'wb') as f:
            f.write(b'broken')
        code, _, err = self.run_tool('8.8.8.8')
        self.assertEqual(code, 2)
        self.assertNotIn('Traceback', err)


if __name__ == '__main__':
    unittest.main()
