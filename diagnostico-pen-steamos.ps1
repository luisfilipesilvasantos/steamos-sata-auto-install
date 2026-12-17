# Diagnostico so de leitura: compara a pen com a imagem corrigida
# em blocos de 4 MiB e mostra onde diferem. Nao grava nada.
$ErrorActionPreference = 'Stop'
$ImagePatched = Join-Path $env:USERPROFILE 'Downloads\steamos-3.8.14-sata-auto.img'

function Test-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
if (-not (Test-Admin)) {
    Write-Host 'A pedir permissoes de Administrador...'
    $argLine = "-NoProfile -ExecutionPolicy Bypass -File `"$($MyInvocation.MyCommand.Path)`""
    Start-Process powershell.exe -Verb RunAs -ArgumentList $argLine
    exit 0
}

try {
    if (-not (Test-Path -LiteralPath $ImagePatched -PathType Leaf)) {
        throw "Imagem corrigida nao encontrada: $ImagePatched"
    }
    $usbDisks = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and -not $_.IsSystem -and -not $_.IsBoot })
    if ($usbDisks.Count -eq 0) {
        throw 'Nao encontrei nenhum disco USB. A pen esta ligada?'
    }
    if ($usbDisks.Count -eq 1) {
        $disk = $usbDisks[0]
    } else {
        Write-Host 'Discos USB encontrados:'
        foreach ($d in $usbDisks) {
            Write-Host "  Disco $($d.Number): $($d.FriendlyName), $([Math]::Round($d.Size/1GB,1)) GB"
        }
        $choice = Read-Host 'Escreve o numero do disco da pen SteamOS (Generic Flash Disk, 29.6 GB)'
        $disk = $usbDisks | Where-Object { $_.Number -eq [int]$choice } | Select-Object -First 1
        if (-not $disk) {
            throw "Numero invalido: $choice"
        }
    }
    Write-Host "Pen: $($disk.FriendlyName), $([Math]::Round($disk.Size/1GB,1)) GB, disco $($disk.Number)"

    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class RawDiskDiag {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFile(string name, uint access, uint share,
        IntPtr security, uint creation, uint flags, IntPtr template);
    public static SafeFileHandle OpenRead(string path) {
        SafeFileHandle h = CreateFile(path, 0x80000000u, 0x3u, IntPtr.Zero, 3u, 0u, IntPtr.Zero);
        if (h.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateFile " + path);
        return h;
    }
}
'@

    $total = (Get-Item -LiteralPath $ImagePatched).Length
    $chunkSize = 4194304
    $imgStream = [System.IO.File]::OpenRead($ImagePatched)
    $handle = [RawDiskDiag]::OpenRead("\\.\PhysicalDrive$($disk.Number)")
    $penStream = New-Object System.IO.FileStream($handle, [System.IO.FileAccess]::Read, $chunkSize)
    $diffRanges = @()
    $rangeStart = -1L
    $lastDiffEnd = -1L
    $diffChunks = 0
    $offset = 0L
    $lastShown = -1
    try {
        while ($offset -lt $total) {
            $want = [int][Math]::Min([long]$chunkSize, $total - $offset)
            $imgBuf = New-Object byte[] $want
            $penBuf = New-Object byte[] $want
            $gotImg = 0
            while ($gotImg -lt $want) {
                $r = $imgStream.Read($imgBuf, $gotImg, $want - $gotImg)
                if ($r -le 0) { throw 'Leitura da imagem terminou antes do esperado.' }
                $gotImg += $r
            }
            $gotPen = 0
            while ($gotPen -lt $want) {
                $r = $penStream.Read($penBuf, $gotPen, $want - $gotPen)
                if ($r -le 0) { throw 'Leitura da pen terminou antes do esperado.' }
                $gotPen += $r
            }
            $sha1 = [System.Security.Cryptography.SHA256]::Create()
            $sha2 = [System.Security.Cryptography.SHA256]::Create()
            $h1 = -join ($sha1.ComputeHash($imgBuf) | ForEach-Object { $_.ToString('X2') })
            $h2 = -join ($sha2.ComputeHash($penBuf) | ForEach-Object { $_.ToString('X2') })
            $sha1.Dispose(); $sha2.Dispose()
            if ($h1 -ne $h2) {
                $diffChunks++
                if ($rangeStart -lt 0) { $rangeStart = $offset }
                $lastDiffEnd = $offset + $want
            } else {
                if ($rangeStart -ge 0) {
                    $diffRanges += ,@($rangeStart, $lastDiffEnd)
                    $rangeStart = -1L
                }
            }
            $offset += $want
            $pct = [int](100 * $offset / $total)
            if ($pct -ge ($lastShown + 10)) {
                $lastShown = $pct
                Write-Host "Comparacao: $pct%"
            }
        }
        if ($rangeStart -ge 0) { $diffRanges += ,@($rangeStart, $lastDiffEnd) }
    } finally {
        $imgStream.Dispose()
        $penStream.Dispose()
    }

    Write-Host ''
    if ($diffChunks -eq 0) {
        Write-Host '=== PEN IGUAL A IMAGEM ===' -ForegroundColor Green
    } else {
        Write-Host "Blocos de 4 MiB diferentes: $diffChunks"
        Write-Host 'Intervalos diferentes (MiB desde o inicio da imagem):'
        foreach ($range in $diffRanges) {
            $a = [Math]::Round($range[0] / 1MB, 1)
            $b = [Math]::Round($range[1] / 1MB, 1)
            Write-Host "  $a MiB ate $b MiB"
        }
        Write-Host ''
        Write-Host 'Cola este resultado ao Ziggy antes de regravar.'
    }
} catch {
    Write-Host ''
    Write-Host "ERRO: $($_.Exception.Message)" -ForegroundColor Red
}
Write-Host ''
Write-Host 'Terminou. Le a mensagem acima antes de fechar.'
pause
