# Verifica, so por leitura, se a pen F: tem exatamente a imagem
# corrigida steamos-3.8.14-sata-auto.img. Nao apaga nem grava nada.
$ErrorActionPreference = 'Stop'
$ImagePatched = Join-Path $env:USERPROFILE 'Downloads\steamos-3.8.14-sata-auto.img'
$DriveLetter = 'F'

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
    $disk = $null
    $partition = Get-Partition -DriveLetter $DriveLetter -ErrorAction SilentlyContinue
    if ($partition) {
        $candidate = Get-Disk -Number $partition.DiskNumber
        if ($candidate.BusType -eq 'USB' -and -not $candidate.IsSystem -and -not $candidate.IsBoot) {
            $disk = $candidate
        }
    }
    if (-not $disk) {
        # Depois da gravacao raw a letra F: pode desaparecer.
        # Aceitar apenas se houver exatamente um disco USB.
        $usbDisks = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and -not $_.IsSystem -and -not $_.IsBoot })
        if ($usbDisks.Count -eq 1) {
            $disk = $usbDisks[0]
        } elseif ($usbDisks.Count -eq 0) {
            throw 'Nao encontrei nenhum disco USB. A pen esta ligada?'
        } else {
            $list = ($usbDisks | ForEach-Object { "disco $($_.Number) $($_.FriendlyName)" }) -join '; '
            throw "Ha mais do que um disco USB ($list). Desliga os outros e tenta outra vez."
        }
    }
    Write-Host "Pen: $($disk.FriendlyName), $([Math]::Round($disk.Size/1GB,1)) GB, disco $($disk.Number)"
    Write-Host "Imagem: $ImagePatched"

    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class RawDiskRead {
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

    Write-Host 'A calcular o hash da imagem...'
    $shaImg = [System.Security.Cryptography.SHA256]::Create()
    $imgStream = [System.IO.File]::OpenRead($ImagePatched)
    try { $imageHash = -join ($shaImg.ComputeHash($imgStream) | ForEach-Object { $_.ToString('X2') }) }
    finally { $imgStream.Dispose(); $shaImg.Dispose() }
    Write-Host "Hash da imagem: $imageHash"

    Write-Host 'A ler a pen e a calcular o hash...'
    $total = (Get-Item -LiteralPath $ImagePatched).Length
    $handle = [RawDiskRead]::OpenRead("\\.\PhysicalDrive$($disk.Number)")
    $penStream = New-Object System.IO.FileStream($handle, [System.IO.FileAccess]::Read, 4194304)
    try {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $buffer = New-Object byte[] 4194304
        $remaining = $total
        $done = 0L
        $lastShown = -1
        while ($remaining -gt 0) {
            $want = [int][Math]::Min([long]$buffer.Length, $remaining)
            $read = $penStream.Read($buffer, 0, $want)
            if ($read -le 0) { throw 'Leitura da pen terminou antes do esperado.' }
            $sha.TransformBlock($buffer, 0, $read, $buffer, 0) | Out-Null
            $remaining -= $read
            $done += $read
            $pct = [int](100 * $done / $total)
            if ($pct -ge ($lastShown + 10)) {
                $lastShown = $pct
                Write-Host "Leitura da pen: $pct%"
            }
        }
        $sha.TransformFinalBlock($buffer, 0, 0) | Out-Null
        $penHash = -join ($sha.Hash | ForEach-Object { $_.ToString('X2') })
        $sha.Dispose()
    } finally {
        $penStream.Dispose()
    }
    Write-Host "Hash da pen   : $penHash"
    if ($penHash -eq $imageHash) {
        Write-Host ''
        Write-Host '=== PEN PRONTA E VERIFICADA ===' -ForegroundColor Green
        Write-Host 'A pen tem exatamente a imagem corrigida. Podes arrancar o PC do 3200G com ela.'
    } else {
        Write-Host ''
        Write-Host 'ERRO: o hash da pen nao corresponde ao da imagem.' -ForegroundColor Red
        Write-Host 'Nao uses esta pen. Corre criar-pen-steamos-auto.bat outra vez.'
    }
} catch {
    Write-Host ''
    Write-Host "ERRO: $($_.Exception.Message)" -ForegroundColor Red
}
Write-Host ''
Write-Host 'Terminou. Le a mensagem acima antes de fechar.'
pause
