param([string]$GameDirectory, [switch]$Restore, [switch]$AfterElevation)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

function Set-TouchlineLanguage([string]$SettingsFile, [bool]$Revert) {
    if (-not [IO.File]::Exists($SettingsFile)) { return }
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $text = $utf8.GetString([IO.File]::ReadAllBytes($SettingsFile))
    $pattern = [regex]'(?m)^language="([a-zA-Z_]+)"(?=\r?$)'
    $matchesFound = $pattern.Matches($text)
    if ($matchesFound.Count -ne 1) { return }
    $old = $matchesFound[0].Groups[1].Value
    $backup = $SettingsFile + '.original-27363723.bak'
    $language = 'ko'
    if ($Revert) {
        if ($old -ne 'ko') { return }
        $language = 'en'
        if ([IO.File]::Exists($backup)) {
            $prior = $pattern.Match([IO.File]::ReadAllText($backup)).Groups[1].Value
            if ($prior -in @('de','pt_BR','zh_CN','es','fr','ja','tw','en')) { $language = $prior }
        }
    }
    if ($old -eq $language) { return }
    $updated = $pattern.Replace($text, ('language="' + $language + '"'))
    $temp = $SettingsFile + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($temp, $updated, $utf8)
        if ($utf8.GetString([IO.File]::ReadAllBytes($SettingsFile)) -cne $text) { throw '설정이 변경되었습니다.' }
        if (Get-Process -Name Touchline -ErrorAction SilentlyContinue) { throw '게임이 실행 중입니다.' }
        if ($Revert -or [IO.File]::Exists($backup)) {
            [IO.File]::Replace($temp, $SettingsFile, [NullString]::Value)
        } else {
            [IO.File]::Replace($temp, $SettingsFile, $backup)
        }
        Write-Host "게임 언어  $language"
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

$code = 1
try {
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        & (Join-Path $PSScriptRoot 'KoreanPatch.ps1') -GameDirectory $GameDirectory -Restore:$Restore
        $code = 0
    } else {
        if ($AfterElevation) { throw '관리자 권한을 확인할 수 없습니다.' }
        $info = [Diagnostics.ProcessStartInfo]::new()
        $info.FileName = Join-Path $PSHOME 'powershell.exe'
        $info.UseShellExecute = $true
        $info.Verb = 'runas'
        $info.WorkingDirectory = $PSScriptRoot
        $info.Arguments = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "{0}" -AfterElevation' -f $PSCommandPath
        if ($Restore) { $info.Arguments += ' -Restore' }
        if ($GameDirectory) {
            $dir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($GameDirectory)
            if ($dir.Contains('"')) { throw '게임 폴더 경로가 올바르지 않습니다.' }
            if ($dir.EndsWith('\')) { $dir += '.' }
            $info.Arguments += ' -GameDirectory "{0}"' -f $dir
        }
        $child = [Diagnostics.Process]::Start($info)
        try {
            $child.WaitForExit()
            $code = $child.ExitCode
        } finally { $child.Dispose() }
    }
    if ($code -eq 0 -and -not $AfterElevation) {
        try {
            Set-TouchlineLanguage (Join-Path $env:LOCALAPPDATA 'Touchline\settings.cfg') $Restore.IsPresent
        } catch {
            Write-Warning ('게임 파일은 적용했지만 언어 설정을 변경하지 못했습니다. ' + $_.Exception.Message)
        }
        if ($Restore) { Write-Host '복원이 완료되었습니다.' }
        else { Write-Host '설치가 완료되었습니다. 필요하면 Settings > General > Language에서 한국어를 선택하세요.' }
    }
} catch {
    $reason = $_.Exception.GetBaseException()
    if ($reason -is [ComponentModel.Win32Exception] -and $reason.NativeErrorCode -eq 1223) {
        Write-Host '관리자 권한 요청을 취소했습니다.'
        $code = 1223
    } else {
        [Console]::Error.WriteLine('작업을 완료하지 못했습니다. ' + $reason.Message)
        $code = 1
    }
}

if (-not $AfterElevation -or $code -ne 0) {
    [void](Read-Host '창을 닫으려면 Enter를 누르세요')
}
exit $code
