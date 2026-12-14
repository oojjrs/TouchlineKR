param([Parameter(Mandatory=$true)][string]$GameDirectory)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Delta.ps1')

$project = Split-Path -Parent $PSScriptRoot
$work = Join-Path $project '$Trash'
$release = Join-Path $project 'release'
$folder = (Resolve-Path -LiteralPath $GameDirectory).ProviderPath
$source = Join-Path $folder $BackupName
if (-not [IO.File]::Exists($source)) { $source = Join-Path $folder 'Touchline.pck' }
if ((Get-PatchHash $source) -ne $OriginalHash) { throw 'Original Touchline Steam build 27363723 required.' }

$null = [IO.Directory]::CreateDirectory($work)
$null = [IO.Directory]::CreateDirectory($release)
& node (Join-Path $PSScriptRoot 'build_patch.cjs') $source
if ($LASTEXITCODE -ne 0) { throw 'Could not assemble Korean resources.' }

$instance = Join-Path $work ([guid]::NewGuid().ToString('N'))
$payload = Join-Path $instance 'package'
$null = [IO.Directory]::CreateDirectory((Join-Path $payload 'Deltas'))
$delta = Join-Path $payload 'Deltas\Touchline.pck.delta'
$base = Join-Path $instance 'source.bin'
$target = Join-Path $work 'target.bin'
$pack = Join-Path $instance 'Touchline.pck'
$utf8 = [Text.UTF8Encoding]::new($false)
$utf8Bom = [Text.UTF8Encoding]::new($true)
try {
    Write-DeltaSource $source $base
    $empty = [TouchlineDelta+DeltaInput]::new()
    if (-not [TouchlineDelta]::CreateDeltaW(1,0,0,$base,$target,[NullString]::Value,[NullString]::Value,$empty,[IntPtr]::Zero,0,$delta)) {
        throw [ComponentModel.Win32Exception]::new([Runtime.InteropServices.Marshal]::GetLastWin32Error())
    }
    Write-PatchedPack $source $target $pack
    $manifest = [ordered]@{
        appId = 5187960
        build = 27363723
        original = $OriginalHash
        patched = (Get-PatchHash $pack).ToLowerInvariant()
        delta = (Get-PatchHash $delta).ToLowerInvariant()
    }
    [IO.File]::WriteAllText((Join-Path $payload 'manifest.json'), ($manifest | ConvertTo-Json), $utf8)
    foreach ($name in 'Delta.ps1', 'KoreanPatch.ps1', 'Start-KoreanPatch.ps1') {
        $code = [IO.File]::ReadAllText((Join-Path $PSScriptRoot $name))
        [IO.File]::WriteAllText((Join-Path $payload $name), $code, $utf8Bom)
    }
    foreach ($name in 'Install.cmd','Restore.cmd') {
        [IO.File]::Copy((Join-Path $PSScriptRoot $name), (Join-Path $payload $name))
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = Join-Path $instance 'Touchline-KO.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($payload, $archive)
    $out = Join-Path $release 'Touchline-KO.zip'
    if ([IO.File]::Exists($out)) {
        [IO.File]::Replace($archive, $out, [NullString]::Value)
    } else {
        [IO.File]::Move($archive, $out)
    }
    Write-Output $out
    $manifest | ConvertTo-Json
} finally {
    foreach ($tempFile in $base,$pack) {
        if ([IO.File]::Exists($tempFile)) { [IO.File]::Delete($tempFile) }
    }
}
