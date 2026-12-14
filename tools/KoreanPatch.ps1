param([string]$GameDirectory, [switch]$Restore)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Delta.ps1')

function Find-Touchline {
    $roots = @(
        [Microsoft.Win32.Registry]::GetValue('HKEY_CURRENT_USER\Software\Valve\Steam', 'SteamPath', $null)
        [Microsoft.Win32.Registry]::GetValue('HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Valve\Steam', 'InstallPath', $null)
        [Microsoft.Win32.Registry]::GetValue('HKEY_LOCAL_MACHINE\SOFTWARE\Valve\Steam', 'InstallPath', $null)
        (Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Steam')
    )
    $libraries = @()
    foreach ($root in ($roots | Where-Object { $_ } | Select-Object -Unique)) {
        $libraries += $root
        $vdf = Join-Path $root 'steamapps\libraryfolders.vdf'
        if (-not [IO.File]::Exists($vdf)) { continue }
        foreach ($match in [regex]::Matches([IO.File]::ReadAllText($vdf), '(?im)^\s*"(?:path|\d+)"\s+"([^"]+)"')) {
            $libraries += $match.Groups[1].Value.Replace('\\', '\')
        }
    }
    foreach ($location in ($libraries | Select-Object -Unique)) {
        $apps = Join-Path $location 'steamapps'
        $acf = Join-Path $apps 'appmanifest_5187960.acf'
        $folder = 'Touchline'
        if ([IO.File]::Exists($acf)) {
            $entry = [regex]::Match([IO.File]::ReadAllText($acf), '(?im)^\s*"installdir"\s+"([^"\\/:]+)"')
            if ($entry.Success) { $folder = $entry.Groups[1].Value }
        }
        $candidate = Join-Path (Join-Path $apps 'common') $folder
        if ([IO.File]::Exists((Join-Path $candidate 'Touchline.exe')) -and
            [IO.File]::Exists((Join-Path $candidate 'Touchline.pck'))) { return $candidate }
    }
}

function Assert-GameClosed {
    if (Get-Process -Name Touchline -ErrorAction SilentlyContinue) {
        throw 'Touchline을 종료한 뒤 다시 실행해 주세요.'
    }
}

function Invoke-TouchlinePatch {
    if (-not $GameDirectory) { $GameDirectory = Find-Touchline }
    if (-not $GameDirectory) {
        $GameDirectory = (Read-Host 'Touchline 설치 폴더를 입력하세요. 취소하려면 Enter를 누르세요').Trim().Trim('"')
    }
    if (-not $GameDirectory) { throw '설치 폴더를 선택하지 않았습니다.' }
    $game = (Resolve-Path -LiteralPath $GameDirectory).ProviderPath
    $live = Join-Path $game 'Touchline.pck'
    $saved = Join-Path $game $BackupName
    if (-not [IO.File]::Exists((Join-Path $game 'Touchline.exe')) -or -not [IO.File]::Exists($live)) {
        throw '지정한 폴더에서 Touchline.exe와 Touchline.pck를 찾지 못했습니다.'
    }
    Write-Host "게임 폴더  $game"
    Assert-GameClosed
    $meta = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'manifest.json')) | ConvertFrom-Json
    if ($meta.original -ne $OriginalHash -or $meta.appId -ne 5187960 -or $meta.build -ne 27363723 -or
        $meta.patched -notmatch '^[0-9a-f]{64}$') { throw '패치 버전 정보를 확인할 수 없습니다.' }
    Write-Host '게임 파일을 확인하는 중입니다.'
    $before = Get-PatchHash $live
    if ($before -notin @($OriginalHash, $meta.patched)) {
        throw '지원하는 Steam 버전(v0.233.0, 빌드 27363723)과 다르거나 파일이 변경되었습니다. 설치된 파일은 유지합니다.'
    }
    if ($Restore -and $before -eq $OriginalHash) {
        Write-Host '이미 원본 상태입니다.'
        return
    }
    $backup = Get-PatchHash $saved
    if ($backup -and $backup -ne $OriginalHash) { throw '기존 백업이 원본과 달라 중단했습니다.' }
    if ($before -eq $meta.patched -and -not $backup) { throw '복원에 필요한 원본 백업이 없습니다. Steam에서 게임 파일 무결성을 확인하세요.' }
    if (-not $Restore -and $before -eq $meta.patched) {
        Write-Host '이미 한글 패치가 설치되어 있습니다.'
        return
    }

    $scratch = Join-Path $game ('.Touchline-KO-' + [guid]::NewGuid().ToString('N'))
    $candidate = $scratch + '.new'
    $source = $scratch + '.base'
    $target = $scratch + '.data'
    $undo = $scratch + '.old'
    try {
        if ($Restore) {
            Write-Host '원본을 복원하는 중입니다.'
            [IO.File]::Copy($saved, $candidate, $false)
            $expected = $OriginalHash
        } else {
            $delta = Join-Path $PSScriptRoot 'Deltas\Touchline.pck.delta'
            if ((Get-PatchHash $delta) -ne $meta.delta) { throw '변경분이 없거나 손상되었습니다. ZIP 파일을 다시 풀어 주세요.' }
            Write-Host '한국어 리소스를 적용하는 중입니다.'
            Write-DeltaSource $live $source
            if (-not [TouchlineDelta]::ApplyDeltaW(0, $source, $delta, $target)) {
                throw [ComponentModel.Win32Exception]::new([Runtime.InteropServices.Marshal]::GetLastWin32Error())
            }
            Write-PatchedPack $live $target $candidate
            $expected = $meta.patched
        }
        if ((Get-PatchHash $candidate) -ne $expected) { throw '생성한 파일이 예상 결과와 다릅니다. 게임 파일은 그대로 유지합니다.' }
        if ((Get-PatchHash $live) -ne $before) { throw '작업 중 게임 파일이 변경되었습니다.' }
        Assert-GameClosed
        if (-not $backup) {
            if ([IO.File]::Exists($saved)) { throw '작업 중 백업 파일이 생성되었습니다.' }
            $previous = $saved
        } else {
            $previous = $undo
        }
        [IO.File]::Replace($candidate, $live, $previous)
        try {
            if ((Get-PatchHash $live) -ne $expected) { throw '교체된 파일을 확인할 수 없습니다.' }
        } catch {
            if ((Get-PatchHash $previous) -eq $before) {
                [IO.File]::Replace($previous, $live, [NullString]::Value)
            }
            throw
        }
        if ([IO.File]::Exists($undo)) { [IO.File]::Delete($undo) }
        if ($Restore) { Write-Host 'Touchline 원본을 복원했습니다.' }
        else { Write-Host '한글 패치를 설치했습니다.' }
        Write-Host "원본 백업  $saved"
    } finally {
        foreach ($file in $source, $target, $candidate) {
            if ([IO.File]::Exists($file)) { [IO.File]::Delete($file) }
        }
    }
}

$lock = [Threading.Mutex]::new($false, 'Local\TouchlineKoreanPatch')
$owns = $false
try {
    try { $owns = $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owns = $true }
    if (-not $owns) { throw '다른 설치 또는 복원 작업이 진행 중입니다.' }
    Invoke-TouchlinePatch
} finally {
    if ($owns) { $lock.ReleaseMutex() }
    $lock.Dispose()
}
