param(
    [string]$TargetDate
)

# API 호출이 하나라도 실패하면 즉시 중단 (실패를 "0건"으로 잘못 보고하지 않도록)
$ErrorActionPreference = "Stop"

# Windows PowerShell 5.1용: HttpUtility 로드, TLS 1.2 사용
if ($PSVersionTable.PSVersion.Major -lt 6) {
    Add-Type -AssemblyName System.Web
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
}

# TargetDate를 입력하지 않으면 자동으로 전일 날짜 사용 (PC 시간대와 무관하게 KST 기준)
if ([string]::IsNullOrWhiteSpace($TargetDate)) {
    $TargetDate = [datetime]::UtcNow.AddHours(9).AddDays(-1).ToString("yyyy-MM-dd")
}

# =========================================================
# CrowdStrike Falcon Alert Daily Report (v2)
# 실행 예:
# powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File .\CrowdStrike_DateAUTO_yclim99_v2.ps1 -TargetDate "2026-08-22"
# =========================================================

# ------------------------------
# 1. API 기본 정보
# ------------------------------
if ($PSScriptRoot) {
    $ScriptDir = $PSScriptRoot
} else {
    $ScriptDir = (Get-Location).Path
}

$ConfigPath = Join-Path -Path $ScriptDir -ChildPath "falcon_config_yclim99.json"

if (-not (Test-Path $ConfigPath)) {
    Write-Host "설정 파일을 찾을 수 없습니다: $ConfigPath"
    exit 1
}

$Config = Get-Content -Path $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json

$BaseUrl = $Config.BaseUrl
$ClientId = $Config.ClientId
$ClientSecret = $Config.ClientSecret
$TeamsWebhookUrl = $Config.TeamsWebhookUrl

# 선택 항목 (없으면 기존 동작 그대로)
# SendWhenZero     : true면 Alert 0건이어도 Teams로 보고
# ActiveSensorDays : 0이면 등록된 전체 호스트, N이면 최근 N일 내 접속한 센서만 집계
$SendWhenZero = ($Config.SendWhenZero -eq $true)
$ActiveSensorDays = 0
if ($Config.ActiveSensorDays) {
    $ActiveSensorDays = [int]$Config.ActiveSensorDays
}

if ([string]::IsNullOrWhiteSpace($BaseUrl) -or
    [string]::IsNullOrWhiteSpace($ClientId) -or
    [string]::IsNullOrWhiteSpace($ClientSecret) -or
    [string]::IsNullOrWhiteSpace($TeamsWebhookUrl)) {

    Write-Host "설정 파일에 BaseUrl, ClientId, ClientSecret, TeamsWebhookUrl 값이 모두 있어야 합니다."
    exit 1
}

# 안내 문구("여기에 ...")가 그대로 남아 있으면 중단
foreach ($Key in "TeamsWebhookUrl", "ClientId", "ClientSecret") {
    if ($Config.$Key -like "*여기에*") {
        Write-Host "falcon_config_yclim99.json의 $Key 값을 아직 입력하지 않았습니다."
        exit 1
    }
}

# ------------------------------
# 2. Access Token 발급
# ------------------------------
$TokenResponse = Invoke-RestMethod `
    -Method Post `
    -Uri "$BaseUrl/oauth2/token" `
    -ContentType "application/x-www-form-urlencoded" `
    -Body @{
        client_id     = $ClientId
        client_secret = $ClientSecret
    }

$AccessToken = $TokenResponse.access_token

if (-not $AccessToken) {
    Write-Host "Access Token 발급 실패"
    exit 1
}

Write-Host "Access Token 발급 성공"

$Headers = @{
    Authorization = "Bearer $AccessToken"
    Accept        = "application/json"
}

# ------------------------------
# 3. 지정일 KST 00:00~23:59 → UTC 변환
# ------------------------------
$StartKst = [datetime]::ParseExact("$TargetDate 00:00:00", "yyyy-MM-dd HH:mm:ss", $null)
$EndKst   = [datetime]::ParseExact("$TargetDate 23:59:59", "yyyy-MM-dd HH:mm:ss", $null)

$StartUtc = $StartKst.AddHours(-9).ToString("yyyy-MM-ddTHH:mm:ssZ")
$EndUtc   = $EndKst.AddHours(-9).ToString("yyyy-MM-ddTHH:mm:ssZ")

Write-Host "KST 시작: $StartKst"
Write-Host "KST 종료: $EndKst"
Write-Host "UTC 시작: $StartUtc"
Write-Host "UTC 종료: $EndUtc"

# ------------------------------
# 4. Alert 조회 필터
# Endpoint Protection Alert 기준
# 필요 시 product:'epp' 제거 가능
# ------------------------------
$Filter = "product:'epp'+created_timestamp:>='$StartUtc'+created_timestamp:<='$EndUtc'"

Write-Host "`n사용 필터:"
Write-Host $Filter

# ------------------------------
# 5. Alerts 상세 전체 조회
# /alerts/combined/alerts/v1
# limit 최대 1000, after 토큰으로 반복 조회
# ------------------------------
$AllAlerts = @()
$After = $null

do {
    $DetailBodyObject = @{
        filter = $Filter
        sort   = "created_timestamp.asc"
        limit  = 1000
    }

    if ($After) {
        $DetailBodyObject.after = $After
    }

    $DetailBody = ConvertTo-Json -InputObject $DetailBodyObject -Depth 10 -Compress

    $AlertResponse = Invoke-RestMethod `
        -Method Post `
        -Uri "$BaseUrl/alerts/combined/alerts/v1" `
        -Headers $Headers `
        -ContentType "application/json" `
        -Body $DetailBody

    if ($AlertResponse.resources) {
        $AllAlerts += $AlertResponse.resources
    }

    $After = $AlertResponse.meta.pagination.after

    Write-Host "현재 누적 조회 건수: $($AllAlerts.Count)"

} while ($After)

if ($AllAlerts.Count -eq 0) {
    Write-Host "`n조회된 Alert가 없습니다."
    if (-not $SendWhenZero) {
        exit 0
    }
}

# ------------------------------
# 6. 탐지 / 차단 집계
# severity 기준:
# 0~59   = 단순/낮음/중간
# 60~100 = 높음/심각
#
# 분류 기준:
# - action = none → 탐지
# - action 값이 있고 none이 아니면 → 차단
# - action 값이 비어 있으면 pattern_disposition_description 기준으로 판단
# - 조치 실패(Kill Action Failed 등)는 차단 성공이 아니므로 탐지로 포함
# ------------------------------

$DetectLowMid = 0
$DetectHighCritical = 0

$BlockLowMid = 0
$BlockHighCritical = 0

$UnknownLowMid = 0
$UnknownHighCritical = 0

foreach ($Alert in $AllAlerts) {

    # severity 값 처리
    $Severity = 0
    if ($null -ne $Alert.severity) {
        $Severity = [int]$Alert.severity
    }

    $IsHigh = $Severity -ge 60

    # action 값 처리
    $Action = ""
    if ($null -ne $Alert.action) {
        $Action = [string]$Alert.action
    }

    # pattern_disposition_description 값 처리
    $DispositionDesc = ""
    if ($null -ne $Alert.pattern_disposition_description) {
        $DispositionDesc = [string]$Alert.pattern_disposition_description
    }

    # 1순위: action 기준
    if ($Action -eq "none") {

        if ($IsHigh) {
            $DetectHighCritical++
        } else {
            $DetectLowMid++
        }

    } elseif (-not [string]::IsNullOrWhiteSpace($Action)) {

        if ($IsHigh) {
            $BlockHighCritical++
        } else {
            $BlockLowMid++
        }

    } else {

        # 2순위: pattern_disposition_description 기준
        if ($DispositionDesc -match "Prevention|Blocked|Block|Quarantine|Quarantined|Prevented|Killed|process killed|operation blocked") {

            if ($IsHigh) {
                $BlockHighCritical++
            } else {
                $BlockLowMid++
            }

        } elseif ($DispositionDesc -match "Detection|Failed|Action Failed|Kill Action Failed") {

            if ($IsHigh) {
                $DetectHighCritical++
            } else {
                $DetectLowMid++
            }

        } else {

            if ($IsHigh) {
                $UnknownHighCritical++
            } else {
                $UnknownLowMid++
            }
        }
    }
}

$DetectTotal = $DetectLowMid + $DetectHighCritical
$BlockTotal = $BlockLowMid + $BlockHighCritical
$UnknownTotal = $UnknownLowMid + $UnknownHighCritical
$GrandTotal = $DetectTotal + $BlockTotal + $UnknownTotal

# ------------------------------
# 7. 보고서 출력
# ------------------------------

$Report = @(
    [PSCustomObject]@{
        구분 = "탐지 건수"
        위험도 = "단순/낮음/중간"
        건수 = $DetectLowMid
    }
    [PSCustomObject]@{
        구분 = "탐지 건수"
        위험도 = "높음/심각"
        건수 = $DetectHighCritical
    }
    [PSCustomObject]@{
        구분 = "탐지 건수"
        위험도 = "전체 건수"
        건수 = $DetectTotal
    }
    [PSCustomObject]@{
        구분 = "차단 건수"
        위험도 = "단순/낮음/중간"
        건수 = $BlockLowMid
    }
    [PSCustomObject]@{
        구분 = "차단 건수"
        위험도 = "높음/심각"
        건수 = $BlockHighCritical
    }
    [PSCustomObject]@{
        구분 = "차단 건수"
        위험도 = "전체 건수"
        건수 = $BlockTotal
    }
)

# 분류 불가가 있을 때만 출력
if ($UnknownTotal -gt 0) {
    $Report += [PSCustomObject]@{
        구분 = "분류 불가"
        위험도 = "단순/낮음/중간"
        건수 = $UnknownLowMid
    }
    $Report += [PSCustomObject]@{
        구분 = "분류 불가"
        위험도 = "높음/심각"
        건수 = $UnknownHighCritical
    }
    $Report += [PSCustomObject]@{
        구분 = "분류 불가"
        위험도 = "전체 건수"
        건수 = $UnknownTotal
    }
}

$Report += [PSCustomObject]@{
    구분 = "전체"
    위험도 = "전체 Alert"
    건수 = $GrandTotal
}

Write-Host "`n[일일보고 집계 결과]"
$Report | Format-Table -AutoSize

# ------------------------------
# 8. 현재 센서 OS별 설치 현황 조회
# 상세조회 없이 OS별 total만 조회
# ------------------------------

Write-Host "`n[현재 센서 OS별 설치 현황 조회 시작]"

function Get-DeviceCountByFilter {
    param(
        [string]$Filter
    )

    # 최근 N일 내 접속한 센서만 집계
    if ($ActiveSensorDays -gt 0) {
        $Since = [datetime]::UtcNow.AddDays(-$ActiveSensorDays).ToString("yyyy-MM-ddTHH:mm:ssZ")
        $ActiveFilter = "last_seen:>='$Since'"
        if ($Filter) {
            $Filter = "$Filter+$ActiveFilter"
        } else {
            $Filter = $ActiveFilter
        }
    }

    $EncodedFilter = [System.Web.HttpUtility]::UrlEncode($Filter)

    # limit=1만 조회하고, meta.pagination.total 값만 사용
    $Uri = "$BaseUrl/devices/queries/devices/v1?filter=$EncodedFilter&limit=1"

    $Response = Invoke-RestMethod `
        -Method Get `
        -Uri $Uri `
        -Headers $Headers `
        -ContentType "application/json"

    if ($Response.meta.pagination.total -ne $null) {
        return [int]$Response.meta.pagination.total
    } else {
        return 0
    }
}

$SensorWindows = Get-DeviceCountByFilter "platform_name:'Windows'"
$SensorMac     = Get-DeviceCountByFilter "platform_name:'Mac'"
$SensorLinux   = Get-DeviceCountByFilter "platform_name:'Linux'"

# Windows/Mac/Linux가 아닌 센서만 직접 조회
$OtherFilter = "platform_name:!'Windows'+platform_name:!'Mac'+platform_name:!'Linux'"
$SensorOther = Get-DeviceCountByFilter $OtherFilter

# 총 센서 수량 = 4개 항목의 합
$SensorTotal = $SensorWindows + $SensorMac + $SensorLinux + $SensorOther

$SensorOsReport = @(
    [PSCustomObject]@{ OS = "Windows";      설치수 = $SensorWindows }
    [PSCustomObject]@{ OS = "Mac OS";       설치수 = $SensorMac }
    [PSCustomObject]@{ OS = "Linux";        설치수 = $SensorLinux }
    [PSCustomObject]@{ OS = "Other Sensor"; 설치수 = $SensorOther }
    [PSCustomObject]@{ OS = "총 센서 수량"; 설치수 = $SensorTotal }
)

Write-Host "`n[현재 센서 설치 현황]"
$SensorOsReport | Format-Table -AutoSize

# 검산: 필터 없이 조회한 전체 수와 비교
$SensorAll = Get-DeviceCountByFilter ""
if ($SensorAll -ne $SensorTotal) {
    Write-Host "[확인 필요] 합계 $SensorTotal / CrowdStrike 전체 $SensorAll (OS 정보가 없는 호스트 가능성)"
}

# Other Sensor가 있으면 어떤 장비인지 이 화면에만 표시 (Teams, 파일에는 넣지 않음)
if ($SensorOther -gt 0) {
    try {
        $EncodedOther = [System.Web.HttpUtility]::UrlEncode($OtherFilter)
        $OtherIds = @((Invoke-RestMethod -Method Get -Uri "$BaseUrl/devices/queries/devices/v1?filter=$EncodedOther&limit=20" -Headers $Headers).resources)
        $OtherBody = ConvertTo-Json -InputObject @{ ids = $OtherIds } -Compress
        $OtherDevices = (Invoke-RestMethod -Method Post -Uri "$BaseUrl/devices/entities/devices/v2" -Headers $Headers -ContentType "application/json" -Body $OtherBody).resources
        Write-Host "[Other Sensor 상세 - 최대 20대]"
        $OtherDevices | Select-Object hostname, platform_name, os_version, last_seen | Format-Table -AutoSize
    }
    catch {
        Write-Host "Other Sensor 상세 조회 실패 (보고에는 영향 없음): $($_.Exception.Message)"
    }
}

# ------------------------------
# 9. 단일 CSV 저장
# 스크립트 폴더 아래 Report_CSV 폴더에 저장 (없으면 생성)
# ------------------------------

# 스크립트 실행 위치 기준 절대경로 생성
if ($PSScriptRoot) {
    $ScriptDir = $PSScriptRoot
} else {
    $ScriptDir = (Get-Location).Path
}

$CsvFileName = "falcon_daily_report_${TargetDate}_yclim99.csv"
$CsvDir = Join-Path -Path $ScriptDir -ChildPath "Report_CSV"
$HtmlDir = Join-Path -Path $ScriptDir -ChildPath "Report_HTML"
foreach ($Dir in $CsvDir, $HtmlDir) {
    if (-not (Test-Path $Dir)) {
        New-Item -ItemType Directory -Path $Dir | Out-Null
    }
}
$CsvPath = Join-Path -Path $CsvDir -ChildPath $CsvFileName

# 최종 CSV 데이터 구성
$FinalReport = @()

# Alert 탐지/차단 결과
$FinalReport += [PSCustomObject]@{
    영역 = "Alert"
    구분 = "탐지"
    항목 = "단순/낮음/중간"
    건수 = $DetectLowMid
}

$FinalReport += [PSCustomObject]@{
    영역 = "Alert"
    구분 = "탐지"
    항목 = "높음/심각"
    건수 = $DetectHighCritical
}

$FinalReport += [PSCustomObject]@{
    영역 = "Alert"
    구분 = "탐지"
    항목 = "전체"
    건수 = $DetectTotal
}

$FinalReport += [PSCustomObject]@{
    영역 = "Alert"
    구분 = "차단"
    항목 = "단순/낮음/중간"
    건수 = $BlockLowMid
}

$FinalReport += [PSCustomObject]@{
    영역 = "Alert"
    구분 = "차단"
    항목 = "높음/심각"
    건수 = $BlockHighCritical
}

$FinalReport += [PSCustomObject]@{
    영역 = "Alert"
    구분 = "차단"
    항목 = "전체"
    건수 = $BlockTotal
}

if ($UnknownTotal -gt 0) {
    $FinalReport += [PSCustomObject]@{
        영역 = "Alert"
        구분 = "분류 불가"
        항목 = "단순/낮음/중간"
        건수 = $UnknownLowMid
    }

    $FinalReport += [PSCustomObject]@{
        영역 = "Alert"
        구분 = "분류 불가"
        항목 = "높음/심각"
        건수 = $UnknownHighCritical
    }

    $FinalReport += [PSCustomObject]@{
        영역 = "Alert"
        구분 = "분류 불가"
        항목 = "전체"
        건수 = $UnknownTotal
    }
}

$FinalReport += [PSCustomObject]@{
    영역 = "Alert"
    구분 = "전체"
    항목 = "전체 Alert"
    건수 = $GrandTotal
}

# 센서 OS별 설치 현황
if ($SensorOsReport) {
    foreach ($Row in $SensorOsReport) {
        $FinalReport += [PSCustomObject]@{
            영역 = "Sensor"
            구분 = "현재 센서 설치 현황"
            항목 = $Row.OS
            건수 = $Row.설치수
        }
    }
}

# CSV 저장 - Excel에서 한글이 깨지지 않도록 UTF-8 BOM 포함
$CsvContent = $FinalReport | ConvertTo-Csv -NoTypeInformation

$Utf8BomEncoding = New-Object System.Text.UTF8Encoding $true

[System.IO.File]::WriteAllLines(
    $CsvPath,
    $CsvContent,
    $Utf8BomEncoding
)

Write-Host "`n통합 CSV 저장 완료:"
Write-Host $CsvPath

# ------------------------------
# 10. Teams Webhook 전송 - Adaptive Card
# ------------------------------

# ------------------------------
# 9-1. Confluence 붙여넣기용 HTML 표 저장
# ------------------------------
function New-HtmlTable {
    param(
        [string]$Title,
        [string]$Header,
        $Rows
    )

    $Lines = foreach ($Row in $Rows) {
        "<tr><td>$($Row[0])</td><td>$($Row[1])</td></tr>"
    }
    return "<section><button>복사</button><div class=""c""><h3>$Title</h3><table><tbody><tr><th>$Header</th><th>수량</th></tr>$($Lines -join '')</tbody></table></div></section>"
}

$HtmlTables = @(
    New-HtmlTable "탐지 건수" "위험도" @(
        @("단순/낮음/중간", $DetectLowMid),
        @("높음/심각", $DetectHighCritical),
        @("전체 건수", $DetectTotal)
    )
    New-HtmlTable "차단 건수" "위험도" @(
        @("단순/낮음/중간", $BlockLowMid),
        @("높음/심각", $BlockHighCritical),
        @("전체 건수", $BlockTotal)
    )
    New-HtmlTable "센서 설치 현황" "센서 타입" @(
        @("Windows", $SensorWindows),
        @("Mac OS", $SensorMac),
        @("Linux", $SensorLinux),
        @("Other Sensor", $SensorOther),
        @("총 센서 수량", $SensorTotal)
    )
) -join "`r`n"

$UnknownNote = ""
if ($UnknownTotal -gt 0) {
    $UnknownNote = "<p class=""warn"">분류 불가 $($UnknownTotal)건</p>"
}

$HtmlTemplate = @'
<!DOCTYPE html>
<html lang="ko">
<head>
<meta charset="utf-8">
<title>CrowdStrike 일일보고 __DATE__</title>
<style>
body { font-family: "Malgun Gothic", sans-serif; max-width: 520px; margin: 32px auto; padding: 0 16px; color: #172b4d; }
h1 { font-size: 20px; margin: 0; }
h3 { font-size: 16px; margin: 0 0 8px; }
header { display: flex; justify-content: space-between; align-items: center; }
section { position: relative; margin-top: 28px; }
section button { position: absolute; right: 0; top: -4px; }
table { border-collapse: collapse; width: 100%; }
th, td { border: 1px solid #c1c7d0; padding: 8px 12px; text-align: left; }
th { background: #f4f5f7; }
td:last-child, th:last-child { width: 30%; text-align: right; }
tr:last-child td { font-weight: bold; }
button { font: inherit; font-size: 14px; padding: 4px 12px; border: 1px solid #0c66e4; border-radius: 4px; background: #fff; color: #0c66e4; cursor: pointer; }
#all { background: #0c66e4; color: #fff; }
.warn { color: #ae2e24; font-weight: bold; }
</style>
</head>
<body>
<header><h1>CrowdStrike 일일보고 __DATE__</h1><button id="all">전체 복사</button></header>
__NOTE__
__TABLES__
<script>
var target = [];
// 서식은 빼고 제목과 표 구조만 복사
document.addEventListener('copy', function (e) {
  if (!target.length) return;
  e.preventDefault();
  e.clipboardData.setData('text/html', target.map(function (n) { return n.innerHTML; }).join(''));
  e.clipboardData.setData('text/plain', target.map(function (n) {
    return n.querySelector('h3').textContent + '\n' + Array.from(n.querySelectorAll('tr')).map(function (t) {
      return Array.from(t.children).map(function (c) { return c.textContent; }).join('\t');
    }).join('\n');
  }).join('\n\n'));
});
document.querySelectorAll('button').forEach(function (b) {
  var label = b.textContent;
  b.addEventListener('click', function () {
    target = b.id === 'all' ? Array.from(document.querySelectorAll('.c')) : [b.parentNode.querySelector('.c')];
    b.textContent = document.execCommand('copy') ? '복사됨' : '복사 실패';
    target = [];
    setTimeout(function () { b.textContent = label; }, 1500);
  });
});
</script>
</body>
</html>
'@

$HtmlPath = Join-Path -Path $HtmlDir -ChildPath "falcon_daily_report_${TargetDate}_yclim99.html"
$HtmlContent = $HtmlTemplate.Replace("__DATE__", $TargetDate).Replace("__NOTE__", $UnknownNote).Replace("__TABLES__", $HtmlTables)
[System.IO.File]::WriteAllText($HtmlPath, $HtmlContent, $Utf8BomEncoding)

Write-Host "`n보고서 표 저장 완료:"
Write-Host $HtmlPath

if ($ActiveSensorDays -gt 0) {
    $SensorBasis = "최근 $($ActiveSensorDays)일 내 접속"
} else {
    $SensorBasis = "등록된 전체 호스트"
}

$TeamsPayloadObject = @{
    type = "message"
    attachments = @(
        @{
            contentType = "application/vnd.microsoft.card.adaptive"
            content = @{
                '$schema' = "http://adaptivecards.io/schemas/adaptive-card.json"
                type = "AdaptiveCard"
                version = "1.4"
                body = @(
                    @{
                        type = "TextBlock"
                        text = "CrowdStrike 일일보고"
                        weight = "Bolder"
                        size = "Large"
                    }
                    @{
                        type = "TextBlock"
                        text = "조회 기간: $TargetDate 00:00:00 ~ $TargetDate 23:59:59"
                        wrap = $true
                    }
                    @{ type = "TextBlock"; text = "탐지 건수"; weight = "Bolder"; separator = $true }
                    @{
                        type = "FactSet"
                        facts = @(
                            @{ title = "단순/낮음/중간"; value = "$DetectLowMid" }
                            @{ title = "높음/심각"; value = "$DetectHighCritical" }
                            @{ title = "전체 건수"; value = "$DetectTotal" }
                        )
                    }
                    @{ type = "TextBlock"; text = "차단 건수"; weight = "Bolder"; separator = $true }
                    @{
                        type = "FactSet"
                        facts = @(
                            @{ title = "단순/낮음/중간"; value = "$BlockLowMid" }
                            @{ title = "높음/심각"; value = "$BlockHighCritical" }
                            @{ title = "전체 건수"; value = "$BlockTotal" }
                        )
                    }
                    @{ type = "TextBlock"; text = "전체 Alert: $GrandTotal"; separator = $true }
                    @{ type = "TextBlock"; text = "센서 설치 현황"; weight = "Bolder"; separator = $true }
                    @{
                        type = "FactSet"
                        facts = @(
                            @{ title = "Windows"; value = "$SensorWindows" }
                            @{ title = "Mac OS"; value = "$SensorMac" }
                            @{ title = "Linux"; value = "$SensorLinux" }
                            @{ title = "Other Sensor"; value = "$SensorOther" }
                            @{ title = "총 센서 수량"; value = "$SensorTotal" }
                        )
                    }
                    @{
                        type = "TextBlock"
                        text = "센서 기준: $SensorBasis"
                        wrap = $true
                        size = "Small"
                    }
                    @{
                        type = "TextBlock"
                        text = "보고서 표: $HtmlPath"
                        wrap = $true
                        size = "Small"
                    }
                )
            }
        }
    )
}

$TeamsPayload = $TeamsPayloadObject | ConvertTo-Json -Depth 20

# 한글 깨짐 방지: UTF-8 byte array로 전송
$Utf8NoBom = New-Object System.Text.UTF8Encoding $false
$TeamsPayloadBytes = $Utf8NoBom.GetBytes($TeamsPayload)

try {
    $InvokeParams = @{
        Method      = "Post"
        Uri         = $TeamsWebhookUrl
        ContentType = "application/json; charset=utf-8"
        Body        = $TeamsPayloadBytes
    }

    # WSL/Linux에서 회사 SSL Inspection 인증서 문제 임시 우회
    # 정식 운영은 회사 Root CA를 WSL에 등록하는 방식 권장
    if ($IsLinux -and $PSVersionTable.PSVersion.Major -ge 7) {
        $InvokeParams.SkipCertificateCheck = $true
    }

    Invoke-RestMethod @InvokeParams

    Write-Host "Teams 전송 완료"
}
catch {
    Write-Host "Teams 전송 실패"
    Write-Host $_.Exception.Message
    exit 1
}
