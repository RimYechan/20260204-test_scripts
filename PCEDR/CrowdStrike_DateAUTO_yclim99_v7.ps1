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
# CrowdStrike Falcon Alert Daily Report (v7)
# 실행 예:
# powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File .\CrowdStrike_DateAUTO_yclim99_v7.ps1 -TargetDate "2026-08-22"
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
# 3~6. 하루치 Alert 조회 및 탐지 / 차단 집계
#
# 조회: KST 00:00~23:59를 UTC로 변환, product:'epp' (Endpoint Protection)
#       limit 최대 1000, after 토큰으로 반복 조회
#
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
function Get-AlertCounts {
    param(
        [string]$Date
    )

    $StartKst = [datetime]::ParseExact("$Date 00:00:00", "yyyy-MM-dd HH:mm:ss", $null)
    $EndKst   = [datetime]::ParseExact("$Date 23:59:59", "yyyy-MM-dd HH:mm:ss", $null)
    $StartUtc = $StartKst.AddHours(-9).ToString("yyyy-MM-ddTHH:mm:ssZ")
    $EndUtc   = $EndKst.AddHours(-9).ToString("yyyy-MM-ddTHH:mm:ssZ")

    $AlertFilter = "product:'epp'+created_timestamp:>='$StartUtc'+created_timestamp:<='$EndUtc'"
    Write-Host "`n[$Date Alert 조회] $AlertFilter"

    $Counts = [PSCustomObject]@{
        DetectLow = 0; DetectHigh = 0
        BlockLow = 0; BlockHigh = 0
        UnknownLow = 0; UnknownHigh = 0
        Total = 0
    }
    $After = $null

    do {
        $DetailBodyObject = @{
            filter = $AlertFilter
            sort   = "created_timestamp.asc"
            limit  = 1000
        }
        if ($After) {
            $DetailBodyObject.after = $After
        }

        $AlertResponse = Invoke-RestMethod `
            -Method Post `
            -Uri "$BaseUrl/alerts/combined/alerts/v1" `
            -Headers $Headers `
            -ContentType "application/json" `
            -Body (ConvertTo-Json -InputObject $DetailBodyObject -Depth 10 -Compress)

        foreach ($Alert in $AlertResponse.resources) {
            if ($null -eq $Alert) { continue }

            $Severity = 0
            if ($null -ne $Alert.severity) { $Severity = [int]$Alert.severity }
            $Action = [string]$Alert.action
            $DispositionDesc = [string]$Alert.pattern_disposition_description

            # 1순위: action, 2순위: pattern_disposition_description
            if ($Action -eq "none") {
                $Kind = "Detect"
            } elseif (-not [string]::IsNullOrWhiteSpace($Action)) {
                $Kind = "Block"
            } elseif ($DispositionDesc -match "Prevention|Blocked|Block|Quarantine|Quarantined|Prevented|Killed|process killed|operation blocked") {
                $Kind = "Block"
            } elseif ($DispositionDesc -match "Detection|Failed|Action Failed|Kill Action Failed") {
                $Kind = "Detect"
            } else {
                $Kind = "Unknown"
            }

            $Level = "Low"
            if ($Severity -ge 60) { $Level = "High" }

            $Counts."$Kind$Level"++
            $Counts.Total++
        }

        $After = $AlertResponse.meta.pagination.after
        Write-Host "현재 누적 조회 건수: $($Counts.Total)"

    } while ($After)

    return $Counts
}

$Today = Get-AlertCounts $TargetDate

if ($Today.Total -eq 0) {
    Write-Host "`n조회된 Alert가 없습니다."
    if (-not $SendWhenZero) {
        exit 0
    }
}

$DetectLowMid        = $Today.DetectLow
$DetectHighCritical  = $Today.DetectHigh
$BlockLowMid         = $Today.BlockLow
$BlockHighCritical   = $Today.BlockHigh
$UnknownLowMid       = $Today.UnknownLow
$UnknownHighCritical = $Today.UnknownHigh

$DetectTotal  = $DetectLowMid + $DetectHighCritical
$BlockTotal   = $BlockLowMid + $BlockHighCritical
$UnknownTotal = $UnknownLowMid + $UnknownHighCritical
$GrandTotal   = $Today.Total

# 전일 비교용. 조회에 실패하면 증감만 비우고 보고는 계속 진행
$PreviousDate = [datetime]::ParseExact($TargetDate, "yyyy-MM-dd", $null).AddDays(-1).ToString("yyyy-MM-dd")
$Previous = $null
try {
    $Previous = Get-AlertCounts $PreviousDate
}
catch {
    Write-Host "전일 Alert 조회 실패 (탐지/차단 증감 생략): $($_.Exception.Message)"
}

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

# 실행할 때마다 새 파일: 이름 끝에 실행 시각을 붙여 기존 파일을 덮어쓰지 않음
$RunStamp = Get-Date -Format "yyyyMMdd-HHmmss"
$CsvFileName = "falcon_daily_report_${TargetDate}_yclim99_$RunStamp.csv"
$CsvDir = Join-Path -Path $ScriptDir -ChildPath "Report_CSV"
if (-not (Test-Path $CsvDir)) {
    New-Item -ItemType Directory -Path $CsvDir | Out-Null
}
$CsvPath = Join-Path -Path $CsvDir -ChildPath $CsvFileName

# 전일 센서 수량: CrowdStrike에서 과거 값을 조회할 수 없어 전일 CSV 사용 (없으면 증감 생략)
$PreviousSensor = @{}
# 전일 날짜의 CSV가 여러 개면 가장 최근에 저장된 파일 사용 (이전 버전의 파일 이름도 인식)
$PreviousCsv = Get-ChildItem -Path $CsvDir -Filter "falcon_daily_report_${PreviousDate}_yclim99*.csv" |
    Sort-Object LastWriteTime | Select-Object -Last 1
if ($PreviousCsv) {
    Write-Host "`n센서 증감 비교 파일: $($PreviousCsv.Name)"
    try {
        Import-Csv -Path $PreviousCsv.FullName -Encoding UTF8 | Where-Object { $_.영역 -eq "Sensor" } | ForEach-Object {
            $PreviousSensor[$_.항목] = [int]$_.건수
        }
    }
    catch {
        $PreviousSensor = @{}
        Write-Host "전일 CSV 읽기 실패 (센서 증감 생략): $($_.Exception.Message)"
    }
} else {
    Write-Host "`n$PreviousDate CSV 없음 (센서 증감 생략)"
}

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

$SavedCsv = Get-Item -Path $CsvPath
Write-Host "`n통합 CSV 저장 완료 ($($SavedCsv.Length) bytes):"
Write-Host $SavedCsv.FullName

# ------------------------------
# 10. Teams Webhook 전송
# ------------------------------

# 천 단위 쉼표 (1000 -> 1,000)
function Format-Count {
    param([int]$Value)
    return $Value.ToString("N0", [System.Globalization.CultureInfo]::InvariantCulture)
}

# 총 센서 수량 대비 비율 (예: "(95%)"). 소수점은 버리고, 1% 미만은 표시하지 않음
function Format-Percent {
    param(
        [int]$Value,
        [int]$Total
    )

    if ($Total -le 0) { return "" }
    $Percent = [math]::Floor(100.0 * $Value / $Total)
    if ($Percent -lt 1) { return "" }
    return "($Percent%)"
}

# 전일 대비 증감 칸. 비교할 값이 없으면($null) 빈칸
function New-DeltaText {
    param(
        [int]$Value,
        $PreviousValue,
        [string]$Weight
    )

    $Text = [string][char]0x00A0
    $Color = "Default"
    $Subtle = $false

    if ($null -ne $PreviousValue) {
        $Delta = $Value - [int]$PreviousValue
        if ($Delta -gt 0) {
            $Text = "▲ $(Format-Count $Delta)"
            $Color = "Attention"
        } elseif ($Delta -lt 0) {
            $Text = "▼ $(Format-Count (-$Delta))"
            $Color = "Accent"
        } else {
            $Text = "－"
            $Subtle = $true
        }
    }

    return @{ type = "TextBlock"; text = $Text; color = $Color; isSubtle = $Subtle; weight = $Weight; horizontalAlignment = "Right" }
}

# 센서 로고 (40x40 PNG, 흰 배경)
$Icons = @{
    Windows = "iVBORw0KGgoAAAANSUhEUgAAACgAAAAoCAYAAACM/rhtAAAAqElEQVR4AezSwQ3EIAwEwFV64UEFNEN5NEMFPCjmTv77g1enxJdF2o+VlcLg6/Pwc+HhRz/IPlBOwVIKIplzwhLpWsfTzino3eSumQRZeQlKkBVg+9pBCbICbD/nDo4xEEmtFZZI1zqedk7B3jsiWWvBEula538EvZvcNcu5g+dav2tIkLWVoARZAbavHXyn4N4bkbTWYIl0reNpawc9lZOZBE+0vG+/AAAA//+V+U7nAAAABklEQVQDAJszU8Dw/JolAAAAAElFTkSuQmCC"
    Mac     = "iVBORw0KGgoAAAANSUhEUgAAACgAAAAoCAYAAACM/rhtAAAD5klEQVR4AcxYSyh1URT+KPIq5BGlJGQgUpIUKfLKwKu8S5H3YyAGyoQMCEWZkIgMhGRGZEJK3iWPopQBBh5JKAb/b+1+97/X3fucfe49p9zuPmfvtdb37e+cs/c5ey/HP7/854hf/jNc4Pr6Opqbm5GUlITz83PNt8MwgW9vb2hpaUFdXR1WVlZwd3cHDw+P3yHw5eUF5eXlWF5eNglyc3NDUFCQqS1bMeQOtre34/j42EJDRkaGRVu2obvA7e1t0Lj7KaC6uvqnSaqtu8Dp6Wmrjtva2hAeHm5llzHoLnBtbc2i3/r6etTW1lrYtDR0Ffj8/Gzqm14rs7OzaG1tNdlsqWgW+P7+jsvLSxweHuL+/t6iT09PT8zPz7MJMjExgdjYWOanV8zBwQH29vZYW8tBWiCRV1ZWIjo6GllZWSgsLERCQgKSk5PR19eHk5MT1m9MTAxcXFywurqKhoYGUJvuZlFREUpKSthYJPzCwgKLVztICezq6mLkm5ubVnw3NzcYHx9Hbm4u4uPjUVpaivT0dDQ2NoLG4+vrqxWGnkBHRwdycnJwe3tr5Tc3qAqsqqrCzMyMOUZYf3x8xO7uLq6uroQx5o7T01Pk5eXh+vra3GxRVxTY09ODjY0NC4DejYeHB+zv7wtphQLphTs1NSUE6uFwdXVlk4ruoohPKHBsbEyE0c0+ODjIJpESIVfg09MTeBNCiUirLzMzE2lpaaowrkCjxZEqmnx0VitcgWdnZ2o4u/zu7u6qj/a7A65AmlnfAUacfXx8pGm5Aj8/P6UJbAn8+PiQhnEFent7SxPYEkjf5q/NpBSUK9DX11cKbE8QLR5k8FyB/v7+Mli7Yubm5qTwXIFRUVFS4P9B2muLi4s4OjpSBXIFRkREwMvLSxVsbwCttmk1pMTDFUiAuLg4OhlaaMFL3+GdnR1hP0KBtKgUonR00BKtrKyMrSl5tEKB9K20JRPA60TGFhISwg0TCnRycgIt07konY2BgYFITU3lsgoFUjR90Gl/QXUjC+VwRPyKAv38/NDU1CTC6mKPjIxEQUGBkMtR6PnnoE13aGjov5b+p/7+fjg4OAiJVQUScnR0lG0lqa5noT2PWkpESmBwcDCGh4cVr1Sr8Pz8fKlJKCWQOk9JSUF3dzdVuYW+35Riq6mpYWOKxhY38MtIcbTZ/6qq/qUFElNxcTFGRkYQFhZGTQQEBCA7OxuTk5PY2tpiPsoN9vb2YmlpiSUwKyoqQGPY2dmZbewHBgZYHCOQOGgSSHx09ZQ5vbi4YBuroaEhJCYmksuq0IV0dnayFDClRigBQNkEq0AFg2aBClyGuP4CAAD//1QtFoQAAAAGSURBVAMAYnK/wIgBmB8AAAAASUVORK5CYII="
    Linux   = "iVBORw0KGgoAAAANSUhEUgAAACgAAAAoCAYAAACM/rhtAAAE7UlEQVR4AeRYWSh+WxRfR0gpc4ZIKOSBB5klKVE88GKKB0kyJy/ygAgPHjwZQhkyJklISUKSeciQMg8ZQ8g83Wvtvu+755xvn3O+43+7qftl7b3Wb629zs/Z+5y99tH665f/tOCX//4fBE9PT2FychKampqITE1Nwfn5+b8yN390Bzc3NyEyMhICAwMhKSkJysvLiSQmJkJAQABERUXB/v7+HxH9McGVlRWIjY2FjY0NQQIYEx0dDTs7O4IxUo4fEXx5eYHMzEx4enqSyg+3t7eQnZ0Nn5+fkrG0gB8RbGlpgYuLC1o+Kra9vQ0DAwNUnxT4I4Ld3d2cvA4ODhwbDT7W09ODsGyRTfD6+hqOjo7IhbS1tWF0dBSGh4ehvb2dYNh0dnYSbHBwEHR0dBCC5eVl+Pr6IrqcRjbBq6srVX5fX1+wtbUltpeXF+Bdc3FxAQ8PD4I5OzuDj48P0d/e3oA9loAaNLIJvr6+qtLOzMzA4eEhsefm5mBvbw/w1bOwsECwra0tmJ6eJjo2/wnB+/t7vBaR9/d3CA4OhtDQUIiPjycYNnFxcQQLDw+Hj48PhIjgE00UGY3sO3h3d6eWHqcVXyVsQYwfyP7n+D4hWzZBnEZ+somJCXB3d4esrCwiqCPGj1MuBz4uZssmuLi4qJbv4eGBbHUdHR2AgtseYvzApaUlPiRpyyKIU6R8ANiZTUxMoLS0FEJCQoiUlJSAkZERO4To+CA9Pz8TXdNGFsGuri5gP8V4ERsbG7JLYGFgZmYGKDExMdDf3w+WlpYYohK8q729vSpbE0Vjgo+Pj6SUYic1NTWFtrY2MDc3Z8NEt7KygtbWVjAwMCC2sqmvrwfcy5W2VK8xwYqKCs6LlmEYaGhoAGtra8Fr2NnZQVVVFcePtWNlZSUHEzM0Iri6ukoWPztRREQEuLq6siGqjrtNUFAQx4eF7fr6OgcTMiQJfp+pID8/X218RkaGGiYEpKSkqLkKCwsBc6s5eIAkQVzsuGWxx7m5uQFOHxsT03Fv5j8wa2trMDQ0JDaM+CQJsqsUMuK7CQsL+27l/dHGYNUjlUWUIJ4nsEziJ/H39+dDkrafn59azOzsLJycnKjhbECUINZ67GCl7uTkpFQVvXSHpRctanx8nAarMFGCWE6pIhWKrq4uaGmJDlNEcjsLCwsuoLDwLipUaid6Jdq5AwtPTZ4+6tUo4NnZGQX9BxIlSCutcOjl5SV2sgRf0LQBNzc3NFiFiRLU19dXBbKVsbExtqmRPjIyQo3T09Oj4kpQlCBtj8WB1dXVgHsz6prI7ffZuKamhhoqtDaVwaIEPT09lXGqHtcffnfJycnhlPOqAJ6CazY9PR1wKnEszw3e3t58iGMLEsSjZF9fHycYDYZhsIOV708f+HVBaE9FMvPz84DbHB7cGYYBhmHIWHaD52Wh1xnGUQk2NzeTTxtiJTpOGybe3d3FPGrCMAwcHx8DfunCWLUABXBwcACpqamkbFNAnI5KsLa2lhMkZjQ2Ngq66+rqBH18B5ZufAxtKkEsBtCpiTg6OgqG2dvbC/r4Dtp6xxgqQSxOc3NzyQlNeVKj9UVFRVBQUIB5qFJWVgYYQxvLxvLy8qC4uJiag0rQ2NgY0tLSyGcz9lmXryckJIChoSE1MYJ4JMAY/ji+nZycDELvXCpBTP5b5NcT/BsAAP//g1gMeQAAAAZJREFUAwC0W4XPCbTA3QAAAABJRU5ErkJggg=="
    Other   = "iVBORw0KGgoAAAANSUhEUgAAACgAAAAoCAYAAACM/rhtAAAB30lEQVR4AexXu4rCQBQ9CFqJgv+ghZUgWqmNIPgTivbaWVoJfoD22gr+gK0PtBJRC1E/QGzE0m6XG5jByexCMtlxo0zgZG7m3ptzcmYCSeDL50cAPj+MQK8LZBzU5uByucRwOESv19MK4litVr8+h7TEt9sNtVoN1WoV3W4X/X5fK4ijUqmgXq/jfr9LQiWBrVYLi8VCKtQ9MZ/P0W63JRpB4Ha7xWw240X5fB6NRkMriIMRTiYTHA4HdmmNgsD9fm9N0qlYLGIwGKDZbGoFcRAXcRJ2ux0NHIJA2n8sk0wmWah9fOa6Xq8CnyBQyPjkwgj0uhDGQeOgVwe89ps9aBz06oDX/vfag8FgkD/w4/Hgse7gmSsUCgl0goPxeJwn6bvQ/mXBk1KgPnG5XDCdTvkNEokEjykQBGYyGUSjUZrH8XhELpcDidaJQqGA0+lkccZiMWSzWStmJ0Egiet0Oiz38pG4w+GwwCsIpEy5XMZ4PEY6nYa9mPJ/jUgkYnERZ6lUkm4vCaSKVCqF0WiEzWaD8/nsCPTvQr0Eip32rddri4s4qdeOHwXai/7z+nMF2t9s+sFnTlNsz7Oc2/FzHXTrhGq9soNO31JW93KBqoRu+5QddEukWm8EqjrH+r4BAAD//4Rf5goAAAAGSURBVAMABMj7wMqQwQcAAAAASUVORK5CYII="
}

# 카드의 한 줄: (로고) 항목 ... 수량, 전일 대비 증감
function New-CardRow {
    param(
        [string]$Label,
        [int]$Value,
        $PreviousValue,
        [string]$Icon,
        [string]$Suffix,
        [switch]$Total,
        [switch]$First
    )

    $Weight = "Default"
    if ($Total) { $Weight = "Bolder" }

    $Columns = @()
    if ($Icon) {
        $Columns += @{
            type = "Column"; width = "auto"; verticalContentAlignment = "Center"
            items = @(@{ type = "Image"; url = "data:image/png;base64,$Icon"; width = "20px"; altText = $Label })
        }
    }
    $Columns += @{
        type = "Column"; width = "stretch"; verticalContentAlignment = "Center"
        items = @(@{ type = "TextBlock"; text = $Label; weight = $Weight; wrap = $true })
    }
    $Columns += @{
        type = "Column"; width = "auto"; verticalContentAlignment = "Center"
        items = @(@{ type = "TextBlock"; text = "$(Format-Count $Value)$Suffix"; weight = $Weight; horizontalAlignment = "Right" })
    }
    $Columns += @{
        type = "Column"; width = "64px"; verticalContentAlignment = "Center"
        items = @(New-DeltaText $Value $PreviousValue $Weight)
    }

    return @{ type = "ColumnSet"; spacing = "Small"; separator = (-not $First); columns = $Columns }
}

# 카드 맨 위 구분 줄 (칸 너비는 아래 묶음과 동일)
function New-CardHeader {
    $Cell = {
        param($Text, $Align)
        @{ type = "TextBlock"; text = $Text; size = "Small"; weight = "Bolder"; isSubtle = $true; horizontalAlignment = $Align }
    }

    return @{
        type = "ColumnSet"
        spacing = "Large"
        columns = @(
            @{ type = "Column"; width = "64px"; items = @(& $Cell "구분" "Center") }
            @{
                type = "Column"; width = "stretch"
                items = @(@{
                    type = "ColumnSet"
                    columns = @(
                        @{ type = "Column"; width = "stretch"; items = @(& $Cell "항목" "Left") }
                        @{ type = "Column"; width = "auto"; items = @(& $Cell "수량" "Right") }
                        @{ type = "Column"; width = "64px"; items = @(& $Cell "전일 대비" "Right") }
                    )
                })
            }
        )
    }
}

# 카드의 한 묶음: 왼쪽 색 칸 + 오른쪽 줄들
function New-CardGroup {
    param(
        [string]$Title,
        [string]$Style,
        [string]$Color,
        [object[]]$Rows,
        [string]$Spacing = "Large"
    )

    return @{
        type = "ColumnSet"
        spacing = $Spacing
        columns = @(
            @{
                type = "Column"; width = "64px"; style = $Style; verticalContentAlignment = "Center"
                items = @(@{ type = "TextBlock"; text = $Title; weight = "Bolder"; color = $Color; horizontalAlignment = "Center" })
            }
            @{ type = "Column"; width = "stretch"; items = $Rows }
        )
    }
}

# 전일 값 (없으면 $null)
$PrevDetectLow = $null; $PrevDetectHigh = $null; $PrevDetectTotal = $null
$PrevBlockLow = $null; $PrevBlockHigh = $null; $PrevBlockTotal = $null
if ($Previous) {
    $PrevDetectLow   = $Previous.DetectLow
    $PrevDetectHigh  = $Previous.DetectHigh
    $PrevDetectTotal = $Previous.DetectLow + $Previous.DetectHigh
    $PrevBlockLow    = $Previous.BlockLow
    $PrevBlockHigh   = $Previous.BlockHigh
    $PrevBlockTotal  = $Previous.BlockLow + $Previous.BlockHigh
}

$CardBody = @(
    @{ type = "TextBlock"; text = "CrowdStrike 일일보고"; weight = "Bolder"; size = "Large" }
    @{ type = "TextBlock"; text = "$TargetDate 00:00 ~ 23:59"; isSubtle = $true; size = "Small"; spacing = "None" }
    (New-CardHeader)
    (New-CardGroup "탐지" "accent" "Accent" @(
        (New-CardRow "단순/낮음/중간" $DetectLowMid $PrevDetectLow -First),
        (New-CardRow "높음/심각" $DetectHighCritical $PrevDetectHigh),
        (New-CardRow "전체 건수" $DetectTotal $PrevDetectTotal -Total)
    ) "Small")
    (New-CardGroup "차단" "attention" "Attention" @(
        (New-CardRow "단순/낮음/중간" $BlockLowMid $PrevBlockLow -First),
        (New-CardRow "높음/심각" $BlockHighCritical $PrevBlockHigh),
        (New-CardRow "전체 건수" $BlockTotal $PrevBlockTotal -Total)
    ))
    (New-CardGroup "센서" "emphasis" "Default" @(
        (New-CardRow "Windows" $SensorWindows $PreviousSensor["Windows"] $Icons.Windows (Format-Percent $SensorWindows $SensorTotal) -First),
        (New-CardRow "Mac OS" $SensorMac $PreviousSensor["Mac OS"] $Icons.Mac (Format-Percent $SensorMac $SensorTotal)),
        (New-CardRow "Linux" $SensorLinux $PreviousSensor["Linux"] $Icons.Linux (Format-Percent $SensorLinux $SensorTotal)),
        (New-CardRow "Other Sensor" $SensorOther $PreviousSensor["Other Sensor"] $Icons.Other (Format-Percent $SensorOther $SensorTotal)),
        (New-CardRow "총 센서 수량" $SensorTotal $PreviousSensor["총 센서 수량"] -Total)
    ))
)

$TeamsPayloadObject = @{
    type = "message"
    attachments = @(
        @{
            contentType = "application/vnd.microsoft.card.adaptive"
            content = @{
                '$schema' = "http://adaptivecards.io/schemas/adaptive-card.json"
                type = "AdaptiveCard"
                version = "1.4"
                body = $CardBody
            }
        }
    )
}

$TeamsPayload = $TeamsPayloadObject | ConvertTo-Json -Depth 50 -Compress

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
