<#
  WhaTap -> Microsoft Teams 서버 리소스 현황 보고
  ------------------------------------------------------------
  버전   : 1.3.0  (2026-12-22)
  대상   : 사내 설치형 와탭 콘솔 (http://<콘솔 IP>:8080) - 리눅스 서버 에이전트 수치
  실행 PC: 업무용 클라우드 VDI (Windows PowerShell 5.1, 설치할 것 없음)

  실행   : run_report.cmd [옵션]   (꼭 이것으로 실행)
           run_report.cmd 는 이 파일을 UTF-8로 직접 읽어 실행한다.
           그래서 복사·붙여넣기로 옮겨 BOM이 빠지거나 ANSI로 저장돼도 구문 오류가 나지 않는다.
  옵션   :
    -Check       설정 검사 + 콘솔 접속 확인만 (Teams 전송 안 함)
    -TestTeams   와탭 조회 없이 Teams 테스트 카드만 전송 (정상·주의·위험·중지 견본)
    -DryRun      Teams로 보내지 않고 카드 JSON만 출력
    -Dump        와탭 API 원본 응답을 dump\ 폴더에 저장 (필드 확인용)
    -Config 경로 설정 파일 지정 (기본: 같은 폴더 whatap_config.json)

  직접입력: whatap_config.json 의 "<<직접입력: ...>>" 를 모두 바꿔야 실행된다.

  데이터 : GET {apiBase}{apiPaths.sm}  기본 /open/json/sm
           - CPU   : snapshot.cpu.idle -> 100 - idle (없으면 usr+sys)
           - 메모리: snapshot.memory.pused (없으면 used/total)
           - 디스크: snapshot.disk[마운트].usedPercent 중 최댓값
           보조   : GET {apiBase}{apiPaths.cpu} 기본 /open/json/infra_cpu (CPU 값이 없을 때)
           ※ 필드 이름은 와탭 문서 기준. 처음 한 번은 -DryRun -Dump 로 확인.

  종료 코드: 0 성공 / 1 설정·전송·점검 오류 / 2 모든 프로젝트 조회 실패
  변경 이력은 CHANGELOG.md 참고.
#>
[CmdletBinding()]
param(
  [switch]$Check,
  [switch]$TestTeams,
  [switch]$DryRun,
  [switch]$Dump,
  [string]$Config,
  [string]$ScriptDir   # run_report.cmd 가 넘겨줌
)

$ErrorActionPreference = 'Stop'
$VERSION = '1.3.0'
if ($ScriptDir) { $DIR = $ScriptDir.TrimEnd('\') }
elseif ($PSScriptRoot) { $DIR = $PSScriptRoot }
else { $DIR = (Get-Location).Path }
if (-not $Config) {
  $Config = Join-Path $DIR 'whatap_config.json'
  # 메모장이 .txt 를 붙여 저장한 경우도 읽는다
  if (-not (Test-Path $Config) -and (Test-Path "$Config.txt")) { $Config = "$Config.txt" }
}
$Config = [IO.Path]::GetFullPath($Config)
$LOG_DIR = Join-Path $DIR 'logs'
$DUMP_DIR = Join-Path $DIR 'dump'

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.Web.Extensions
$JSON = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$JSON.MaxJsonLength = [int]::MaxValue
$JSON.RecursionLimit = 200
$UTF8 = New-Object System.Text.UTF8Encoding($false)
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

# ---------------------------------------------------------------- 로그
function Get-Stamp {
  try { $t = [TimeZoneInfo]::ConvertTimeBySystemTimeZoneId([DateTime]::UtcNow, 'Korea Standard Time') }
  catch { $t = Get-Date }
  return $t.ToString('yyyy-MM-dd HH:mm:ss')
}
$script:SECRETS = @()   # 로그에서 가릴 값 (토큰, 웹훅 URL)
function Write-Log([string]$Level, [string]$Msg) {
  foreach ($x in $script:SECRETS) { if ($x) { $Msg = $Msg.Replace($x, '****') } }
  $line = "[$(Get-Stamp)] [$Level] $Msg"
  if ($Level -eq 'ERROR') { [Console]::Error.WriteLine($line) } else { [Console]::Out.WriteLine($line) }
  try {
    if (-not (Test-Path $LOG_DIR)) { New-Item -ItemType Directory -Path $LOG_DIR | Out-Null }
    [IO.File]::AppendAllText((Join-Path $LOG_DIR ((Get-Stamp).Substring(0, 10) + '.log')), $line + "`r`n", $UTF8)
  } catch { }
}
function Stop-WithError([string]$Msg, [int]$Code = 1) { Write-Log 'ERROR' $Msg; exit $Code }

# ---------------------------------------------------------------- JSON 헬퍼
function Test-Dict($o) { return ($o -is [System.Collections.IDictionary]) }
function Test-List($o) { return ($o -is [System.Collections.IList]) -and -not ($o -is [string]) }
# JavaScriptSerializer 의 Dictionary 는 .Contains() 를 PowerShell에서 못 부르므로 Keys 로 확인
function Test-Has($o, [string]$k) { return (Test-Dict $o) -and (@($o.Keys) -contains $k) }
function Get-Key($o, [string[]]$Keys) {
  if (-not (Test-Dict $o)) { return $null }
  # 배열 값은 , 로 감싸서 돌려준다 (요소 1개짜리 배열이 풀리지 않게)
  foreach ($k in $Keys) { if ((Test-Has $o $k) -and $null -ne $o[$k]) { $v = $o[$k]; if (Test-List $v) { return , $v } return $v } }
  return $null
}
function ConvertTo-Num($v) {
  if ($null -eq $v) { return $null }
  if ($v -is [bool]) { return $null }
  $d = 0.0
  if ([double]::TryParse([string]$v, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { return $d }
  return $null
}
function Limit-Pct($v) { if ($null -eq $v) { return $null } return [Math]::Max(0.0, [Math]::Min(100.0, [double]$v)) }

# ---------------------------------------------------------------- 설정
function Find-Placeholders($o, [string]$Path, [System.Collections.ArrayList]$Out) {
  if ($o -is [string]) { if ($o.Contains('<<직접입력')) { [void]$Out.Add("  - ${Path}") }; return }
  if (Test-Dict $o) {
    foreach ($k in @($o.Keys)) {
      if ($k.StartsWith('_')) { continue }
      $p = if ($Path) { "$Path.$k" } else { $k }
      Find-Placeholders $o[$k] $p $Out
    }
  } elseif (Test-List $o) {
    for ($i = 0; $i -lt $o.Count; $i++) { Find-Placeholders $o[$i] "$Path[$i]" $Out }
  }
}

# 설정 JSON 을 검사하면서 흔한 실수를 고쳐 읽는다. 값(토큰·URL)은 절대 메시지에 넣지 않는다.
#  고쳐 읽음: 둥근 따옴표, 특수 공백, 빠진 쉼표, 남는 쉼표, 따옴표 없는 서버 이름, "..." , "_설명" 줄
#  못 고치면: 줄 번호 + 항목 이름 + 이유를 돌려준다
function Repair-Json([string]$t) {
  $q = [string][char]34
  $t = $t -replace '[\u201C\u201D\u201E\u201F\uFF02]', $q
  $t = $t -replace '[\u200B-\u200D\u2060\uFEFF]', '' -replace '[\u00A0\u3000]', ' '
  $t = [regex]::Replace($t, '(?m)^[ \t]*"_[^\r\n]*', '')
  $known = 'apiBase', 'projects', 'name', 'pcode', 'token', 'teamsWebhookUrl', 'title', 'sendMode', 'servers', 'thresholds', 'cpu', 'mem', 'disk', 'warn', 'crit', 'apiPaths', 'sm', 'timezone', 'timeoutMs', 'timeoutSec', 'retries', 'bar'
  $rx = New-Object regex '\G(?:(?<ws>\s+)|(?<str>"(?:[^"\\\r\n]|\\["\\/bfnrtu])*")|(?<p>[{}\[\]:,])|(?<bare>[^\s{}\[\]:,"]+))'
  $out = New-Object Text.StringBuilder
  $stack = New-Object System.Collections.Stack
  $state = 'V'; $comma = $false; $key = ''; $pos = 0; $why = ''
  while ($pos -lt $t.Length) {
    $m = $rx.Match($t, $pos)
    if (-not $m.Success) { $why = '큰따옴표가 같은 줄에서 닫히지 않음'; break }
    if ($m.Groups['ws'].Success) { $pos += $m.Length; continue }
    $v = $m.Value
    $isStr = $m.Groups['str'].Success; $isBare = $m.Groups['bare'].Success
    $top = if ($stack.Count) { $stack.Peek() } else { '' }
    if ($state -eq 'E') { $why = '마지막 } 뒤에 글자가 더 있음'; break }
    if ($state -eq 'S' -and $v -ne ',' -and $v -ne '}' -and $v -ne ']') {
      if ($v -eq ':' -or ($isBare -and $top -eq '{')) { $why = '값 뒤에 엉뚱한 글자가 있음 (따옴표 위치 확인)'; break }
      $comma = $true; $state = if ($top -eq '{') { 'K' } else { 'V' }   # 빠진 쉼표 보충
    }
    if ($v -eq ',') {
      if ($state -eq 'S') { $comma = $true; $state = if ($top -eq '{') { 'K' } else { 'V' } }
      elseif (-not ($state -eq 'K' -or ($state -eq 'V' -and $top -eq '['))) { $why = '값이 비어 있음'; break }
    } elseif ($v -eq '}' -or $v -eq ']') {
      $open = if ($v -eq '}') { '{' } else { '[' }
      if ($top -ne $open) { $why = "괄호 짝이 안 맞음 ($v)"; break }
      if ($state -eq 'C' -or ($state -eq 'V' -and $top -eq '{')) { $why = '값이 비어 있음'; break }
      [void]$out.Append($v); [void]$stack.Pop(); $comma = $false
      $state = if ($stack.Count) { 'S' } else { 'E' }
    } elseif ($state -eq 'C') {
      if ($v -ne ':') { $why = '항목 이름 뒤에 : 가 없음'; break }
      [void]$out.Append(':'); $state = 'V'
    } elseif ($state -eq 'K') {
      if (-not $isStr) { $why = '항목 이름에 큰따옴표가 없음'; break }
      if ($comma) { [void]$out.Append(','); $comma = $false }
      [void]$out.Append($v); $key = $v.Trim([char]34); $state = 'C'
    } else {
      $emit = $v
      if ($v -eq ':') { $why = ': 가 두 번 들어감'; break }
      if (-not $stack.Count -and $v -ne '{') { $why = '맨 앞에 { 가 없음'; break }
      if ($isBare -and $v -notmatch '^(-?\d+(\.\d+)?|true|false|null)$') {
        if ($top -ne '[') { $why = '값에 큰따옴표가 없음'; break }
        if ($v -match '^[.\u2026]+$') { $pos += $m.Length; continue }   # 예시의 ... 은 무시
        $emit = $q + $v.Replace('\', '\\') + $q
      }
      if ($comma) { [void]$out.Append(','); $comma = $false }
      [void]$out.Append($emit)
      if ($v -eq '{' -or $v -eq '[') { $stack.Push($v); $state = if ($v -eq '{') { 'K' } else { 'V' } } else { $state = 'S' }
    }
    $pos += $m.Length
  }
  if (-not $why -and $state -ne 'E') { $why = if ($stack.Count) { '닫는 괄호 } 또는 ] 가 빠짐' } else { '내용이 비어 있음' } }
  $msg = ''
  if ($why) {
    $ln = $t.Substring(0, [Math]::Min($pos, $t.Length)).Split([char]10).Count
    $msg = "${ln}번째 줄"
    if ($known -contains $key) { $msg += " · $key 근처" }
    $msg += " · $why"
  }
  return @{ text = $out.ToString(); error = $msg }
}

function Read-Config {
  if (-not (Test-Path $Config)) {
    Stop-WithError "설정 파일 없음: $Config`n  whatap_config.example.json 을 복사해 whatap_config.json 으로 만드세요."
  }
  try {
    # UTF-8(BOM 유무 무관)로 읽고, 아니면 ANSI(메모장 기본 저장)로 읽는다
    $bytes = [IO.File]::ReadAllBytes($Config)
    try { $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes) }
    catch { $text = [Text.Encoding]::Default.GetString($bytes) }
    $text = $text.TrimStart([char]0xFEFF)
  } catch { Stop-WithError "설정 파일을 열 수 없음: $Config" }
  $fix = Repair-Json $text
  if ($fix.error) { Stop-WithError "설정 파일 오류: $($fix.error) ($Config)" }
  # 예외 메시지에는 설정 원문(토큰 포함)이 들어 있으므로 출력하지 않는다
  try { $raw = $JSON.DeserializeObject($fix.text) } catch { Stop-WithError "설정 파일 오류: 형식을 해석하지 못함 ($Config)" }
  if (-not (Test-Dict $raw)) { Stop-WithError '설정 파일 형식 오류: { ... } 객체여야 합니다.' }

  $left = New-Object System.Collections.ArrayList
  Find-Placeholders $raw '' $left
  if ($left.Count -gt 0) {
    Stop-WithError ("직접 입력하지 않은 값이 $($left.Count)개 있습니다 ($Config):`n" + ($left -join "`n"))
  }

  $cfg = @{
    apiBase = ''; projects = @(); teamsWebhookUrl = ''; title = '서버 리소스 현황'
    sendMode = 'always'; servers = @(); timeoutSec = 15; retries = 2; bar = 'image'
    apiPaths = @{ sm = '/open/json/sm'; cpu = '/open/json/infra_cpu' }
    thresholds = @{
      cpu  = @{ warn = 70; crit = 90 }
      mem  = @{ warn = 80; crit = 90 }
      disk = @{ warn = 80; crit = 90 }
    }
  }
  foreach ($k in @($raw.Keys)) {
    if ($k.StartsWith('_')) { continue }
    if ($k -eq 'apiPaths' -or $k -eq 'thresholds') {
      if (Test-Dict $raw[$k]) { foreach ($kk in @($raw[$k].Keys)) { $cfg[$k][$kk] = $raw[$k][$kk] } }
    } elseif ($k -eq 'timeoutMs') {
      $cfg.timeoutSec = [Math]::Max(1, [int]([double]$raw[$k] / 1000))
    } else { $cfg[$k] = $raw[$k] }
  }
  $cfg.projects = @($cfg.projects)
  foreach ($p in $cfg.projects) { if ((Test-Dict $p) -and (Test-Has $p 'token')) { $p['token'] = ([string]$p['token']).Trim() } }
  $cfg.teamsWebhookUrl = ([string]$cfg.teamsWebhookUrl).Trim()
  # 주소창에서 통째로 복사한 http://IP:8080/v2/... 도 허용
  $cfg.apiBase = ([string]$cfg.apiBase).Trim() -replace '^(https?://[^/]+)/v2(/.*)?$', '$1'
  $script:SECRETS = @($cfg.teamsWebhookUrl) + @($cfg.projects | ForEach-Object { Get-Key $_ 'token' })
  $cfg.servers = @($cfg.servers | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
  $cfg.bar = ([string]$cfg.bar).Trim().ToLower()
  if ('image', 'text', 'none' -notcontains $cfg.bar) { Stop-WithError '설정 bar는 image, text, none 중 하나여야 합니다.' }
  if (-not $TestTeams -and $cfg.projects.Count -eq 0) { Stop-WithError '설정에 projects(pcode, token)가 없습니다.' }
  if (-not $DryRun -and -not $Check -and -not $cfg.teamsWebhookUrl) { Stop-WithError '설정에 teamsWebhookUrl이 없습니다.' }
  if (-not $TestTeams) {
    if (-not $cfg.apiBase) { Stop-WithError '설정에 apiBase(와탭 콘솔 주소)가 없습니다. 예: http://10.0.0.1:8080' }
    if ($cfg.apiBase -notmatch '^https?://') { Stop-WithError "apiBase는 http:// 또는 https:// 로 시작해야 합니다: $($cfg.apiBase)" }
  }
  $cfg.apiBase = ([string]$cfg.apiBase).TrimEnd('/')
  return $cfg
}

# ---------------------------------------------------------------- HTTP
function Invoke-Http($Cfg, [string]$Method, [string]$Url, [hashtable]$Headers, [string]$Body) {
  $last = $null
  for ($i = 0; $i -le [int]$Cfg.retries; $i++) {
    try {
      $p = @{ Uri = $Url; Method = $Method; UseBasicParsing = $true; TimeoutSec = [int]$Cfg.timeoutSec }
      if ($Headers) { $p.Headers = $Headers }
      if ($null -ne $Body -and $Body -ne '') {
        $p.Body = $UTF8.GetBytes($Body)
        $p.ContentType = 'application/json; charset=utf-8'
      }
      $r = Invoke-WebRequest @p
      # 응답 문자셋이 없어도 한글이 깨지지 않게 바이트를 UTF-8로 직접 읽는다
      return $UTF8.GetString($r.RawContentStream.ToArray())
    } catch {
      $msg = $_.Exception.Message
      $resp = $_.Exception.Response
      if ($resp) { try { $msg = "HTTP $([int]$resp.StatusCode) $($resp.StatusDescription)" } catch { } }
      $last = $msg
      if ($i -lt [int]$Cfg.retries) { Start-Sleep -Seconds (2 * ($i + 1)) }
    }
  }
  throw $last
}

function Get-WhaTap($Cfg, $Project, [string]$ApiPath) {
  $h = @{ 'x-whatap-token' = [string]$Project.token; 'x-whatap-pcode' = [string]$Project.pcode; 'Accept' = 'application/json' }
  $text = Invoke-Http $Cfg 'GET' ($Cfg.apiBase + $ApiPath) $h $null
  try { $j = $JSON.DeserializeObject($text) }
  catch { $s = $text; if ($s.Length -gt 120) { $s = $s.Substring(0, 120) }; throw "$ApiPath 응답이 JSON이 아님: $s" }
  if ($Dump) {
    if (-not (Test-Path $DUMP_DIR)) { New-Item -ItemType Directory -Path $DUMP_DIR | Out-Null }
    $f = Join-Path $DUMP_DIR ("{0}_{1}_{2}.json" -f $Project.pcode, ($ApiPath -replace '[\\/]', '_'), (Get-Date).ToString('yyyyMMdd_HHmmss'))
    [IO.File]::WriteAllText($f, $text, $UTF8)
    Write-Log 'INFO' "원본 저장: $f"
  }
  return , $j
}

# ---------------------------------------------------------------- 응답 해석 (방어적)
function Test-ServerItem($x) { return (Test-Dict $x) -and ((Test-Has $x 'oid') -or (Test-Has $x 'oname')) }

function Find-ServerArray($j) {
  $cands = @(
    (Get-Key (Get-Key $j 'values') 'servers'), (Get-Key (Get-Key $j 'data') 'servers'), (Get-Key $j 'servers'),
    (Get-Key $j 'values'), (Get-Key $j 'data'), $j
  )
  foreach ($c in $cands) {
    if (Test-List $c) { foreach ($x in $c) { if (Test-ServerItem $x) { return , @($c) } } }
  }
  foreach ($c in $cands) {
    if ((Test-Dict $c) -and $c.Count -gt 0) {
      $vals = @($c.Values); $ok = $true
      foreach ($x in $vals) { if (-not ((Test-Dict $x) -and ((Test-Has $x 'oname') -or (Test-Has $x 'snapshot')))) { $ok = $false; break } }
      if ($ok) { return , $vals }
    }
  }
  return , @()
}

function Get-CpuPct($cpu) {
  if (-not (Test-Dict $cpu)) { return $null }
  $idle = ConvertTo-Num (Get-Key $cpu 'idle')
  if ($null -ne $idle) { return Limit-Pct (100 - $idle) }
  $usr = ConvertTo-Num (Get-Key $cpu 'usr', 'user'); $sys = ConvertTo-Num (Get-Key $cpu 'sys', 'system')
  if ($null -ne $usr -or $null -ne $sys) { return Limit-Pct ([double]$usr + [double]$sys) }
  return Limit-Pct (ConvertTo-Num (Get-Key $cpu 'cpu', 'usage', 'pused'))
}

function Get-MemPct($mem) {
  if (-not (Test-Dict $mem)) { return $null }
  $p = ConvertTo-Num (Get-Key $mem 'pused', 'usedPercent', 'memory_pused')
  if ($null -ne $p) { return Limit-Pct $p }
  $t = ConvertTo-Num (Get-Key $mem 'total'); $u = ConvertTo-Num (Get-Key $mem 'used')
  if ($t -and $null -ne $u) { return Limit-Pct ($u / $t * 100) }
  return $null
}

function Get-DiskMax($disk) {
  $best = @{ pct = $null; mount = '' }
  $entries = @()
  if (Test-Dict $disk) { foreach ($k in $disk.Keys) { $entries += , @($k, $disk[$k]) } }
  elseif (Test-List $disk) { foreach ($d in $disk) { $entries += , @([string](Get-Key $d 'mountPoint', 'mount', 'fileSystem'), $d) } }
  foreach ($e in $entries) {
    $d = $e[1]
    if (-not (Test-Dict $d)) { continue }
    $p = ConvertTo-Num (Get-Key $d 'usedPercent', 'pused')
    if ($null -eq $p) {
      $t = ConvertTo-Num (Get-Key $d 'totalSpace'); $u = ConvertTo-Num (Get-Key $d 'usedSpace')
      if ($t -and $null -ne $u) { $p = $u / $t * 100 }
    }
    if ($null -ne $p -and ($null -eq $best.pct -or $p -gt $best.pct)) {
      $m = Get-Key $d 'mountPoint'; if (-not $m) { $m = $e[0] }
      $best = @{ pct = (Limit-Pct $p); mount = [string]$m }
    }
  }
  return $best
}

function ConvertTo-Servers($Sm, $CpuJson) {
  $cpuMap = Get-Key $CpuJson 'values'
  $list = New-Object System.Collections.ArrayList
  foreach ($s in (Find-ServerArray $Sm)) {
    if (-not (Test-Dict $s)) { continue }
    $snap = Get-Key $s 'snapshot'; if (-not $snap) { $snap = $s }
    $name = [string](Get-Key $s 'oname', 'alias', 'host', 'ip', 'oid'); if (-not $name) { $name = '?' }
    $act = Get-Key $s 'isActive', 'active'
    $active = ($null -eq $act) -or ($act -eq $true) -or ([string]$act -eq 'true') -or ([string]$act -eq '1')
    $cpu = Get-CpuPct (Get-Key $snap 'cpu')
    if ($null -eq $cpu -and (Test-Has $cpuMap $name)) { $cpu = Limit-Pct (ConvertTo-Num $cpuMap[$name]) }
    $dk = Get-DiskMax (Get-Key $snap 'disk')
    [void]$list.Add(@{ name = $name; active = $active; cpu = $cpu; mem = (Get-MemPct (Get-Key $snap 'memory')); disk = $dk.pct; diskMount = $dk.mount })
  }
  return , $list
}

# ---------------------------------------------------------------- 판정
$LEVEL = @{ ok = 0; warn = 1; crit = 2; down = 3 }
function Get-Level($v, $t) {
  if ($null -eq $v) { return 'ok' }
  if ($v -ge [double]$t.crit) { return 'crit' }
  if ($v -ge [double]$t.warn) { return 'warn' }
  return 'ok'
}
function Set-Judge($s, $th) {
  if (-not $s.active) { $s.level = 'down'; $s.lv = @{ cpu = 'ok'; mem = 'ok'; disk = 'ok' }; return $s }
  $s.lv = @{ cpu = (Get-Level $s.cpu $th.cpu); mem = (Get-Level $s.mem $th.mem); disk = (Get-Level $s.disk $th.disk) }
  $s.level = 'ok'
  foreach ($l in $s.lv.Values) { if ($LEVEL[$l] -gt $LEVEL[$s.level]) { $s.level = $l } }
  return $s
}

# ---------------------------------------------------------------- Teams 카드 (Adaptive Card 1.4)
# 이모지는 쓰지 않는다 (구형 Windows 글꼴에서 빈 네모로 나옴). 상태는 글자 + 색으로 표시.
$LABEL = @{ ok = '정상'; warn = '주의'; crit = '위험'; down = '중지' }
$COLOR = @{ ok = 'Good'; warn = 'Warning'; crit = 'Attention'; down = 'Attention' }
$STYLE = @{ ok = 'good'; warn = 'warning'; crit = 'attention'; down = 'attention' }
$METRICS = 'cpu', 'mem', 'disk'
$BAR_RGB = @{ ok = @(91, 158, 95); warn = @(217, 138, 0); crit = @(196, 49, 75) }
$script:BAR_CACHE = @{}
function Format-Pct($v) { if ($null -eq $v) { return '-' } return ('{0}%' -f [Math]::Round([double]$v, [MidpointRounding]::AwayFromZero)) }

function New-Text([string]$Text, [hashtable]$Opt = @{}) {
  $tb = [ordered]@{ type = 'TextBlock'; text = $Text; wrap = $true }
  foreach ($k in $Opt.Keys) { $tb[$k] = $Opt[$k] }
  return $tb
}
function New-Col($Items, [string]$Width = 'stretch') {
  return [ordered]@{ type = 'Column'; width = $Width; items = @($Items) }
}
# 막대 그림 (PNG를 카드 안에 직접 넣음. 외부 주소를 쓰지 않는다)
function Get-BarImage([int]$Pct, [string]$Level) {
  $key = "$Level$Pct"
  if ($script:BAR_CACHE.ContainsKey($key)) { return $script:BAR_CACHE[$key] }
  Add-Type -AssemblyName System.Drawing
  $w = 200; $h = 6
  $bmp = New-Object System.Drawing.Bitmap $w, $h, ([System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $ms = New-Object System.IO.MemoryStream
  try {
    $g.Clear([System.Drawing.Color]::FromArgb(222, 222, 222))
    $c = $BAR_RGB[$Level]
    $br = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb($c[0], $c[1], $c[2]))
    $g.FillRectangle($br, 0, 0, [int]($w * $Pct / 100), $h)
    $br.Dispose()
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $uri = 'data:image/png;base64,' + [Convert]::ToBase64String($ms.ToArray())
  } finally { $g.Dispose(); $bmp.Dispose(); $ms.Dispose() }
  $script:BAR_CACHE[$key] = $uri
  return $uri
}
# 수치 한 칸: 이름 · % · 막대
function New-Metric([string]$Name, $Value, [string]$Level, [string]$Bar) {
  $txt = Format-Pct $Value
  $vo = @{ size = 'Small'; weight = 'Bolder'; horizontalAlignment = 'Right'; wrap = $false }
  if ($Level -ne 'ok') { $vo.color = $COLOR[$Level] }
  $items = @([ordered]@{ type = 'ColumnSet'; columns = @(
        (New-Col (New-Text $Name @{ size = 'Small'; isSubtle = $true; wrap = $false })),
        (New-Col (New-Text $txt $vo) 'auto')) })
  if ($null -ne $Value) {
    $p = [int][Math]::Round([double](Limit-Pct $Value), [MidpointRounding]::AwayFromZero)
    if ($Bar -eq 'image') {
      $items += [ordered]@{ type = 'Image'; url = (Get-BarImage $p $Level); size = 'Stretch'; altText = "$Name $txt"; spacing = 'Small' }
    } elseif ($Bar -eq 'text') {
      $n = [int][Math]::Round($p / 12.5, [MidpointRounding]::AwayFromZero)
      if ($p -gt 0 -and $n -eq 0) { $n = 1 }
      $items += New-Text (([string][char]0x2588 * $n) + ([string][char]0x2591 * (8 - $n))) @{ size = 'Small'; color = $COLOR[$Level]; spacing = 'None'; wrap = $false }
    }
  }
  return New-Col $items
}
# 서버 한 대: 이름(전체) · 상태 / 수치 3칸
function New-ServerBlock($s, [string]$Bar) {
  $items = @([ordered]@{ type = 'ColumnSet'; columns = @(
        (New-Col (New-Text $s.name @{ weight = 'Bolder' })),
        (New-Col (New-Text $LABEL[$s.level] @{ weight = 'Bolder'; color = $COLOR[$s.level]; wrap = $false }) 'auto')) })
  if ($s.level -ne 'down') {
    $cols = @(); foreach ($k in $METRICS) { $cols += New-Metric $k.ToUpper() $s[$k] $s.lv[$k] $Bar }
    $items += [ordered]@{ type = 'ColumnSet'; spacing = 'Small'; columns = $cols }
  }
  $c = [ordered]@{ type = 'Container'; separator = $true; spacing = 'Medium'; items = $items }
  if ($s.level -ne 'ok') { $c.style = $STYLE[$s.level]; $c.bleed = $true }
  return $c
}
# 문제 서버 요약 한 줄
function New-Issue($s) {
  if ($s.level -eq 'down') { $why = '응답 없음' }
  else { $why = (@($METRICS | Where-Object { $s.lv[$_] -ne 'ok' } | ForEach-Object { "$($_.ToUpper()) $(Format-Pct $s[$_])" }) -join ' · ') }
  return [ordered]@{ type = 'RichTextBlock'; spacing = 'Small'; inlines = @(
      [ordered]@{ type = 'TextRun'; text = "$($LABEL[$s.level])  "; weight = 'Bolder'; color = $COLOR[$s.level] },
      [ordered]@{ type = 'TextRun'; text = "$($s.name)  "; weight = 'Bolder' },
      [ordered]@{ type = 'TextRun'; text = $why }) }
}

function New-Card($Cfg, $Projects, [string]$SentAt, [string]$Title) {
  $all = @(); foreach ($p in $Projects) { $all += @($p.servers) }
  $cnt = @{ ok = 0; warn = 0; crit = 0; down = 0 }
  $worst = 'ok'
  foreach ($s in $all) { $cnt[$s.level]++; if ($LEVEL[$s.level] -gt $LEVEL[$worst]) { $worst = $s.level } }
  foreach ($p in $Projects) { if ($p.error -and $LEVEL[$worst] -lt 2) { $worst = 'crit' } }

  $body = New-Object System.Collections.ArrayList
  [void]$body.Add([ordered]@{ type = 'Container'; style = $STYLE[$worst]; bleed = $true; items = @(
      (New-Text $Title @{ weight = 'Bolder'; size = 'Large' }),
      (New-Text $SentAt @{ isSubtle = $true; spacing = 'None'; size = 'Small' })) })

  $cols = @()
  foreach ($l in 'ok', 'warn', 'crit', 'down') {
    $no = @{ size = 'ExtraLarge'; weight = 'Bolder'; horizontalAlignment = 'Center' }
    if ($cnt[$l] -gt 0) { $no.color = $COLOR[$l] } else { $no.isSubtle = $true }
    $cols += New-Col @((New-Text ([string]$cnt[$l]) $no), (New-Text $LABEL[$l] @{ size = 'Small'; isSubtle = $true; spacing = 'None'; horizontalAlignment = 'Center' }))
  }
  [void]$body.Add([ordered]@{ type = 'ColumnSet'; spacing = 'Medium'; columns = $cols })

  # 목록은 지정한 순서 그대로, 문제 서버는 위에 심각한 순으로 요약
  foreach ($l in 'down', 'crit', 'warn') {
    foreach ($s in $all) { if ($s.level -eq $l) { [void]$body.Add((New-Issue $s)) } }
  }

  foreach ($p in $Projects) {
    if ($Projects.Count -gt 1 -or $p.error) { [void]$body.Add((New-Text $p.name @{ weight = 'Bolder'; spacing = 'Medium'; size = 'Medium' })) }
    if ($p.error) { [void]$body.Add((New-Text "조회 실패: $($p.error)" @{ color = 'Attention'; size = 'Small' })); continue }
    foreach ($s in $p.servers) { [void]$body.Add((New-ServerBlock $s $Cfg.bar)) }
  }
  $t = $Cfg.thresholds
  [void]$body.Add((New-Text "기준 주의/위험 · CPU $($t.cpu.warn)/$($t.cpu.crit) · MEM $($t.mem.warn)/$($t.mem.crit) · DISK $($t.disk.warn)/$($t.disk.crit)" @{ spacing = 'Medium'; separator = $true; isSubtle = $true; size = 'Small' }))

  return [ordered]@{
    type = 'message'
    attachments = @([ordered]@{
        contentType = 'application/vnd.microsoft.card.adaptive'
        contentUrl  = $null
        content     = [ordered]@{ '$schema' = 'http://adaptivecards.io/schemas/adaptive-card.json'; type = 'AdaptiveCard'
          version = '1.4'; msteams = @{ width = 'Full' }; body = @($body) }
      })
  }
}

function Send-Teams($Cfg, $Card) {
  [void](Invoke-Http $Cfg 'POST' $Cfg.teamsWebhookUrl $null ($JSON.Serialize($Card)))
}

# ---------------------------------------------------------------- 수집
function Get-ProjectServers($Cfg, $Project) {
  $sm = Get-WhaTap $Cfg $Project $Cfg.apiPaths.sm
  $servers = ConvertTo-Servers $sm $null
  if ($servers.Count -eq 0) { throw "$($Cfg.apiPaths.sm) 응답에서 서버를 찾지 못함 (-DryRun -Dump 로 원본 확인)" }
  $needCpu = $false; foreach ($s in $servers) { if ($s.active -and $null -eq $s.cpu) { $needCpu = $true } }
  if ($needCpu) {
    try { $servers = ConvertTo-Servers $sm (Get-WhaTap $Cfg $Project $Cfg.apiPaths.cpu) }
    catch { Write-Log 'WARN' "$($Project.name) infra_cpu 보조 조회 실패: $_" }
  }
  if ($Cfg.servers.Count -gt 0) {
    # 설정 servers 에 적은 순서 그대로
    $kept = New-Object System.Collections.ArrayList
    $seen = @{}
    foreach ($n in $Cfg.servers) {
      if ($seen.ContainsKey($n)) { continue }
      $seen[$n] = $true
      $hit = @($servers | Where-Object { ([string]$_.name).Trim() -eq $n })
      if ($hit.Count -gt 0) { foreach ($s in $hit) { [void]$kept.Add($s) } }
      # 설정에는 있는데 응답에 없는 서버 = 에이전트 끊김으로 보고
      else { [void]$kept.Add(@{ name = $n; active = $false; cpu = $null; mem = $null; disk = $null }) }
    }
    $servers = $kept
  } else {
    $servers = @($servers | Sort-Object @{ Expression = { $_.name } })
  }
  $judged = @($servers | ForEach-Object { Set-Judge $_ $Cfg.thresholds })
  return , $judged
}

# ---------------------------------------------------------------- 메인
$cfg = Read-Config
$mode = if ($Check) { 'check' } elseif ($TestTeams) { 'test-teams' } elseif ($DryRun) { 'dry-run' } else { 'send' }
Write-Log 'INFO' "v$VERSION 시작 ($mode) console=$($cfg.apiBase) config=$Config"
$now = [DateTime]::ParseExact((Get-Stamp), 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
$sentAt = '{0} ({1}) {2}' -f $now.ToString('yyyy-MM-dd'), '일월화수목금토'[[int]$now.DayOfWeek], $now.ToString('HH:mm')

if ($TestTeams) {
  $test = @(
    @{ name = 'TEST-Server-Name-A'; active = $true; cpu = 23; mem = 61; disk = 48 },
    @{ name = 'TEST-Server-Name-B'; active = $true; cpu = 94; mem = 83; disk = 47 },
    @{ name = 'TEST-Server-Name-C'; active = $false; cpu = $null; mem = $null; disk = $null },
    @{ name = 'TEST-Server-Name-Log-1'; active = $true; cpu = 15; mem = 46; disk = 89 }
  ) | ForEach-Object { Set-Judge $_ $cfg.thresholds }
  $card = New-Card $cfg @(@{ name = '테스트'; servers = @($test) }) $sentAt "$($cfg.title) · 테스트"
  if ($DryRun) { Write-Output $JSON.Serialize($card); exit 0 }
  try { Send-Teams $cfg $card } catch { Stop-WithError "Teams 전송 실패: $_" }
  Write-Log 'INFO' 'Teams 테스트 카드 전송 완료'
  exit 0
}

$projects = New-Object System.Collections.ArrayList
foreach ($p in $cfg.projects) {
  $name = [string](Get-Key $p 'name'); if (-not $name) { $name = [string]$p.pcode }
  $proj = @{ name = $name; pcode = $p.pcode; token = $p.token }
  try {
    $sv = Get-ProjectServers $cfg $proj
    [void]$projects.Add(@{ name = $name; servers = $sv; error = $null })
    $sum = ($sv | ForEach-Object { "$($_.name)=$($_.level)[$(Format-Pct $_.cpu)/$(Format-Pct $_.mem)/$(Format-Pct $_.disk)]" }) -join ' '
    Write-Log 'INFO' "${name}(pcode $($p.pcode), token ****): 서버 $($sv.Count)대 $sum"
  } catch {
    [void]$projects.Add(@{ name = $name; servers = @(); error = "$_" })
    Write-Log 'ERROR' "$name 조회 실패: $_"
  }
}

$errs = @($projects | Where-Object { $_.error })
if ($Check) {
  if ($errs.Count -gt 0) { Stop-WithError ('점검 실패: ' + (($errs | ForEach-Object { "$($_.name) -> $($_.error)" }) -join ' / ')) }
  $n = 0; foreach ($p in $projects) { $n += @($p.servers).Count }
  Write-Log 'INFO' "점검 통과: 콘솔 접속 OK, 서버 ${n}대 확인 (Teams 전송 안 함)"
  exit 0
}

$all = @(); foreach ($p in $projects) { $all += @($p.servers) }
$hasIssue = ($errs.Count -gt 0) -or (@($all | Where-Object { $_.level -ne 'ok' }).Count -gt 0)
if ($cfg.sendMode -eq 'issues' -and -not $hasIssue) { Write-Log 'INFO' '이상 없음 -> sendMode=issues 이므로 전송 생략'; exit 0 }

$card = New-Card $cfg $projects $sentAt $cfg.title
if ($DryRun) { Write-Output $JSON.Serialize($card); Write-Log 'INFO' 'dry-run: 전송 안 함'; exit 0 }
try { Send-Teams $cfg $card } catch { Stop-WithError "Teams 전송 실패: $_" }
$okN = @($all | Where-Object { $_.level -eq 'ok' }).Count
Write-Log 'INFO' "Teams 전송 완료 (정상 $okN/$($all.Count))"
if ($errs.Count -eq $projects.Count) { exit 2 }
exit 0
