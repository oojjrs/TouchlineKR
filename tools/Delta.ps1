$OriginalHash = 'd356f26ce9de833dec1374f0031fced400e821fb2ef25bf11020430fed9acfb7'
$BackupName = 'Touchline.pck.original-27363723.bak'
$IndexOffset = 1082011568

function Get-PatchHash([string]$File) {
    if (-not [IO.File]::Exists($File)) { return '' }
    return (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash
}

function Write-DeltaSource([string]$Original, [string]$OutputFile) {
    $source = [IO.File]::OpenRead($Original)
    try {
        $target = [IO.File]::Open($OutputFile, 'CreateNew', 'Write', 'None')
        try {
            $ranges = @(
                @(1000623168, 3112343),
                @(1080032112, 3404),
                @(1073796768, 5703),
                @(1078098032, 209160),
                @(1077422688, 37235),
                @($IndexOffset, 724992)
            )
            $buffer = [byte[]]::new(65536)
            foreach ($range in $ranges) {
                $source.Position = $range[0]
                $left = $range[1]
                while ($left -gt 0) {
                    $count = $source.Read($buffer, 0, [Math]::Min($buffer.Length, $left))
                    if (-not $count) { throw 'Unexpected end of Touchline.pck.' }
                    $target.Write($buffer, 0, $count)
                    $left -= $count
                }
            }
        } finally { $target.Dispose() }
    } finally { $source.Dispose() }
}

function Write-PatchedPack([string]$Original, [string]$Changes, [string]$Destination) {
    $patch = [IO.File]::ReadAllBytes($Changes)
    if ($patch.Length -lt 8 -or $patch.Length -gt 16777216) { throw 'Invalid patch size.' }
    $index = [BitConverter]::ToInt64($patch, 0)
    if ($index -lt $IndexOffset -or $index -ge $IndexOffset + $patch.Length - 8) { throw 'Invalid index position.' }
    [IO.File]::Copy($Original, $Destination, $false)
    $file = [IO.File]::Open($Destination, 'Open', 'Write', 'None')
    try {
        $file.Position = $IndexOffset
        $file.Write($patch, 8, $patch.Length - 8)
        $file.SetLength($file.Position)
        $file.Position = 32
        $file.Write($patch, 0, 8)
        $file.Flush($true)
    } finally { $file.Dispose() }
}

if (-not ('TouchlineDelta' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class TouchlineDelta
{
    [StructLayout(LayoutKind.Sequential)]
    public struct DeltaInput
    {
        public IntPtr Start;
        public UIntPtr Size;
        public int Editable;
    }

    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("msdelta.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    public static extern bool CreateDeltaW(long type, long flags, long reset, string source,
        string target, string sourceOptions, string targetOptions, DeltaInput options,
        IntPtr timestamp, uint hash, string delta);

    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("msdelta.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    public static extern bool ApplyDeltaW(long flags, string source, string delta, string target);
}
"@
}
