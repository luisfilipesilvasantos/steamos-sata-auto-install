# Cria uma pen SteamOS que instala sozinha no SSD SATA do PC de destino.
# - Copia a imagem original (nao a altera)
# - Corrige a copia no WSL Ubuntu: destino SATA, sem sanitize NVMe,
#   arranque automatico do instalador no desktop de recuperacao
# - Grava a copia corrigida na pen F: em modo raw (DD) e verifica
# A pen F: e apagada por completo. No PC de destino, o SSD interno
# e apagado sem mais confirmacoes quando a pen arranca.
$ErrorActionPreference = 'Stop'

# A imagem pode estar solta em Downloads ou dentro da pasta com o mesmo nome.
$ImageCandidates = @(
    (Join-Path $env:USERPROFILE 'Downloads\steamdeck-oobe-repair-20260707.10-3.8.14.img'),
    (Join-Path $env:USERPROFILE 'Downloads\steamdeck-oobe-repair-20260707.10-3.8.14.img\steamdeck-oobe-repair-20260707.10-3.8.14.img')
)
$ImageOriginal = $ImageCandidates[0]
$ImagePatched  = Join-Path $env:USERPROFILE 'Downloads\steamos-3.8.14-sata-auto.img'
$DriveLetter   = 'F'
$ScriptDir     = Split-Path -Parent $MyInvocation.MyCommand.Path
$PatchScript   = Join-Path $ScriptDir 'patch-steamos-image.sh'
$LogFile       = Join-Path $ScriptDir 'criar-pen-steamos-auto.log'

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

Start-Transcript -Path $LogFile -Append | Out-Null

function Fail($Message) {
    Write-Host ''
    Write-Host "ERRO: $Message" -ForegroundColor Red
    Write-Host 'Nada mais foi feito. Ve o log:' $LogFile
    Stop-Transcript | Out-Null
    exit 1
}

function Copy-WithProgress($Source, $Destination, $Label) {
    $inStream = [System.IO.File]::OpenRead($Source)
    $outStream = [System.IO.File]::Create($Destination)
    try {
        $buffer = New-Object byte[] 4194304
        $total = $inStream.Length
        $done = 0L
        $lastShown = -1
        while (($read = $inStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $outStream.Write($buffer, 0, $read)
            $done += $read
            $pct = [int](100 * $done / $total)
            if ($pct -ge ($lastShown + 5)) {
                $lastShown = $pct
                Write-Host ("{0}: {1}% ({2:N1} de {3:N1} GB)" -f $Label, $pct, ($done / 1GB), ($total / 1GB))
            }
        }
        $outStream.Flush($true)
    } finally {
        $inStream.Dispose()
        $outStream.Dispose()
    }
}

function ConvertTo-WslPath($WinPath) {
    # Conversao manual: passar caminhos com barras invertidas pelo wsl.exe
    # faz o WSL comer as barras (C:\Users vira C:Users). Nao usar wslpath.
    if ($WinPath -match '^([A-Za-z]):\\(.*)$') {
        $drive = $Matches[1].ToLowerInvariant()
        $rest = $Matches[2] -replace '\\', '/'
        return "/mnt/$drive/$rest"
    }
    return $null
}

function Get-Sha256OfFile($Path) {
    # Sem Get-FileHash: esse cmdlet pode nao existir neste PowerShell.
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $stream = [System.IO.File]::OpenRead($Path)
    try {
        $hash = $sha.ComputeHash($stream)
    } finally {
        $stream.Dispose()
        $sha.Dispose()
    }
    return (-join ($hash | ForEach-Object { $_.ToString('X2') }))
}

try {
    foreach ($candidate in $ImageCandidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $ImageOriginal = $candidate
            break
        }
    }
    Write-Host '=== Pen SteamOS automatica para SSD SATA (Ryzen 3200G) ==='
    Write-Host "Imagem original: $ImageOriginal"
    Write-Host "Copia corrigida: $ImagePatched"
    Write-Host "Pen de destino : ${DriveLetter}:\"
    Write-Host ''

    if (-not (Test-Path -LiteralPath $ImageOriginal)) {
        Fail "Imagem nao encontrada em Downloads, nem solta nem dentro da pasta .img. Confirma o caminho e tenta outra vez."
    }
    if (-not (Test-Path -LiteralPath $PatchScript)) {
        Fail "Falta o ficheiro patch-steamos-image.sh ao lado deste script. Extrai o zip todo para a mesma pasta."
    }

    $imageInfo = Get-Item -LiteralPath $ImageOriginal
    $imageGB = $imageInfo.Length / 1GB
    Write-Host ("Tamanho da imagem: {0:N2} GB" -f $imageGB)
    if ($imageInfo.Length -lt 6GB) {
        Fail "A imagem tem menos de 6 GB, parece ainda comprimida (.bz2). Extrai primeiro ate ficar com cerca de 7,6 GB."
    }
    if ($imageInfo.Length -gt 10GB) {
        Fail "A imagem tem mais de 10 GB, nao e a esperada. A abortar por seguranca."
    }

    $downloadsDrive = Get-PSDrive -Name 'C'
    if ($downloadsDrive.Free -lt ($imageInfo.Length * 1.2)) {
        Fail "Pouco espaco livre no C: para a copia corrigida. Liberta pelo menos 10 GB."
    }

    $volume = Get-Volume -DriveLetter $DriveLetter -ErrorAction SilentlyContinue
    if (-not $volume) {
        Fail "Nao ha nenhum volume ${DriveLetter}:. Liga a pen e confirma que ela e o ${DriveLetter}:."
    }
    $partition = Get-Partition -DriveLetter $DriveLetter
    $disk = Get-Disk -Number $partition.DiskNumber
    Write-Host ("Pen detetada: disco {0}, {1}, {2:N1} GB, bus {3}" -f $disk.Number, $disk.FriendlyName, ($disk.Size / 1GB), $disk.BusType)
    if ($disk.BusType -ne 'USB') {
        Fail "O disco do ${DriveLetter}: nao e USB (bus $($disk.BusType)). A abortar para nao apagar um disco interno."
    }
    if ($disk.IsSystem -or $disk.IsBoot) {
        Fail "O disco do ${DriveLetter}: e disco de sistema/arranque. A abortar."
    }
    if ($disk.Size -lt $imageInfo.Length) {
        Fail "A pen e mais pequena que a imagem. Usa uma pen de 16 GB ou maior."
    }
    if ($disk.Size -gt 512GB) {
        Fail "A pen tem mais de 512 GB, nao parece uma pen. A abortar por seguranca."
    }

    $wslList = (& wsl.exe --list --quiet 2>$null | Out-String) -replace "`0", ''
    if ($wslList -notmatch 'Ubuntu') {
        Fail "O WSL Ubuntu nao esta instalado e e preciso para corrigir a imagem. Instala com: wsl --install -d ubuntu"
    }
    Write-Host 'WSL Ubuntu: encontrado.'
    Write-Host ''
    Write-Host 'RESUMO DO QUE VAI ACONTECER:' -ForegroundColor Yellow
    Write-Host "1. Copia da imagem para $ImagePatched (a original fica intacta)."
    Write-Host '2. Correcao da copia no WSL. Vai pedir a password do Ubuntu.'
    Write-Host "3. A pen ${DriveLetter}: ($($disk.FriendlyName)) e APAGADA e gravada em modo raw."
    Write-Host '4. Verificacao por leitura e hash SHA256.'
    Write-Host '5. No PC do 3200G, arrancar pela pen instala o SteamOS sozinho'
    Write-Host '   no unico disco interno e desliga o PC no fim. Esse SSD e apagado.'
    Write-Host ''
    $confirm = Read-Host "Escreve APAGAR $DriveLetter para continuar"
    if ($confirm -ne "APAGAR $DriveLetter") {
        Fail 'Confirmacao nao corresponde. Nada foi apagado.'
    }

    Write-Host ''
    Write-Host 'Passo 1/4: a copiar a imagem...'
    Copy-WithProgress $ImageOriginal $ImagePatched 'Copia'

    Write-Host ''
    Write-Host 'Passo 2/4: a corrigir a copia no WSL Ubuntu...'
    Write-Host 'Se pedir password, e a password que definiste no Ubuntu.'
    $patchWsl = ConvertTo-WslPath $PatchScript
    $imageWsl = ConvertTo-WslPath $ImagePatched
    Write-Host "Script no WSL: $patchWsl"
    Write-Host "Imagem no WSL: $imageWsl"
    if (-not $patchWsl -or -not $imageWsl) {
        Fail 'Nao consegui converter os caminhos para o WSL.'
    }
    & wsl.exe -d Ubuntu -- bash $patchWsl $imageWsl
    if ($LASTEXITCODE -ne 0) {
        Fail "A correcao no WSL falhou com codigo $LASTEXITCODE. A pen ainda nao foi tocada."
    }

    Write-Host ''
    Write-Host 'Passo 3/4: a gravar a pen em modo raw...'
    # Reconfirmar a pen imediatamente antes de apagar.
    $partition2 = Get-Partition -DriveLetter $DriveLetter
    $disk2 = Get-Disk -Number $partition2.DiskNumber
    if ($disk2.Number -ne $disk.Number -or $disk2.FriendlyName -ne $disk.FriendlyName -or $disk2.BusType -ne 'USB') {
        Fail 'A pen mudou desde a verificacao inicial. A abortar.'
    }

    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class RawDisk {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFile(string name, uint access, uint share,
        IntPtr security, uint creation, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle handle, uint code,
        IntPtr inBuffer, uint inSize, IntPtr outBuffer, uint outSize,
        out uint returned, IntPtr overlapped);
    public static SafeFileHandle Open(string path, bool write) {
        uint access = write ? 0xC0000000u : 0x80000000u;
        SafeFileHandle h = CreateFile(path, access, 0x3u, IntPtr.Zero, 3u, 0u, IntPtr.Zero);
        if (h.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateFile " + path);
        return h;
    }
    public static void Ioctl(SafeFileHandle h, uint code) {
        uint returned;
        if (!DeviceIoControl(h, code, IntPtr.Zero, 0, IntPtr.Zero, 0, out returned, IntPtr.Zero)) {
            int err = Marshal.GetLastWin32Error();
            throw new Win32Exception(err, "DeviceIoControl " + code.ToString("X") + " erro Win32 " + err);
        }
    }
}
'@

    $volumeHandles = @()
    try {
        $diskOffline = $false
        try {
            Set-Disk -Number $disk.Number -IsOffline $true -ErrorAction Stop
            $diskOffline = $true
            Write-Host 'Disco posto offline para escrita raw.'
        } catch {
            Write-Host 'Disco nao ficou offline. A bloquear e desmontar os volumes.'
        }
        if (-not $diskOffline) {
            foreach ($part in (Get-Partition -DiskNumber $disk.Number)) {
                if ($part.DriveLetter) {
                    $vh = [RawDisk]::Open("\\.\$($part.DriveLetter):", $true)
                    $volumeHandles += $vh
                    $locked = $false
                    foreach ($attempt in 1..5) {
                        try {
                            [RawDisk]::Ioctl($vh, 0x00090018)  # FSCTL_LOCK_VOLUME
                            $locked = $true
                            break
                        } catch {
                            Write-Host "Volume $($part.DriveLetter): ocupado, tentativa $attempt de 5..."
                            Start-Sleep -Seconds 2
                        }
                    }
                    if (-not $locked) {
                        Write-Host "Volume $($part.DriveLetter): nao bloqueou. A forcar a desmontagem na mesma."
                    }
                    try {
                        [RawDisk]::Ioctl($vh, 0x00090020)  # FSCTL_DISMOUNT_VOLUME
                        Write-Host "Volume $($part.DriveLetter): desmontado."
                    } catch {
                        Write-Host "Aviso: desmontagem do volume $($part.DriveLetter): falhou: $($_.Exception.Message)"
                    }
                }
            }
        }

        $physicalPath = "\\.\PhysicalDrive$($disk.Number)"
        $diskHandle = [RawDisk]::Open($physicalPath, $true)
        $diskStream = New-Object System.IO.FileStream($diskHandle, [System.IO.FileAccess]::ReadWrite, 4194304)
        try {
            $inStream = [System.IO.File]::OpenRead($ImagePatched)
            try {
                $buffer = New-Object byte[] 4194304
                $total = $inStream.Length
                $done = 0L
                $lastShown = -1
                while (($read = $inStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                    $diskStream.Write($buffer, 0, $read)
                    $done += $read
                    $pct = [int](100 * $done / $total)
                    if ($pct -ge ($lastShown + 5)) {
                        $lastShown = $pct
                        Write-Host ("Gravacao: {0}% ({1:N1} de {2:N1} GB)" -f $pct, ($done / 1GB), ($total / 1GB))
                    }
                }
                $diskStream.Flush($true)
            } finally {
                $inStream.Dispose()
            }
        } finally {
            $diskStream.Dispose()
        }
        # Verificar ANTES de desbloquear/por online: depois disso o
        # Windows monta a pen e pode escrever nela, mudando o hash.
    Write-Host 'Gravacao terminada.'

    Write-Host ''
    Write-Host 'Passo 4/4: a verificar a pen por leitura (hash SHA256)...'
    $imageHash = Get-Sha256OfFile $ImagePatched
    $physicalPath = "\\.\PhysicalDrive$($disk.Number)"
    $readHandle = [RawDisk]::Open($physicalPath, $false)
    $readStream = New-Object System.IO.FileStream($readHandle, [System.IO.FileAccess]::Read, 4194304)
    try {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $buffer = New-Object byte[] 4194304
        $remaining = (Get-Item -LiteralPath $ImagePatched).Length
        $done = 0L
        $lastShown = -1
        while ($remaining -gt 0) {
            $want = [int][Math]::Min([long]$buffer.Length, $remaining)
            $read = $readStream.Read($buffer, 0, $want)
            if ($read -le 0) { throw 'Leitura da pen terminou antes do esperado.' }
            $sha.TransformBlock($buffer, 0, $read, $buffer, 0) | Out-Null
            $remaining -= $read
            $done += $read
            $pct = [int](100 * $done / (Get-Item -LiteralPath $ImagePatched).Length)
            if ($pct -ge ($lastShown + 10)) {
                $lastShown = $pct
                Write-Host "Verificacao: $pct%"
            }
        }
        $sha.TransformFinalBlock($buffer, 0, 0) | Out-Null
        $penHash = -join ($sha.Hash | ForEach-Object { $_.ToString('X2') })
    } finally {
        $readStream.Dispose()
    }
    if ($penHash -ne $imageHash) {
        Fail 'O hash da pen nao corresponde ao da imagem corrigida. Nao uses esta pen, grava outra vez.'
    }
    Write-Host 'Verificacao OK: a pen tem exatamente a imagem corrigida.'
    } finally {
        foreach ($vh in $volumeHandles) {
            try { [RawDisk]::Ioctl($vh, 0x0009001C) } catch {}
            $vh.Dispose()
        }
        try { Set-Disk -Number $disk.Number -IsOffline $false -ErrorAction Stop } catch {}
        Update-HostStorageCache
        Start-Sleep -Seconds 3
    }

    Write-Host ''
    Write-Host '=== PEN PRONTA ===' -ForegroundColor Green
    Write-Host 'No PC do Ryzen 3200G:'
    Write-Host '1. Desliga todos os discos menos o SSD SATA de destino.'
    Write-Host '2. BIOS: UEFI, Secure Boot desligado, CSM desligado, UMA 4G se existir.'
    Write-Host '3. Arranca pela pen, entrada UEFI. Nao cliques em nada.'
    Write-Host '4. O instalador abre sozinho, apaga o SSD, instala e desliga o PC.'
    Write-Host '   Pode demorar 10 a 30 minutos. Nao desligues a meio.'
    Write-Host '5. Com o PC desligado, retira a pen e liga outra vez.'
    Write-Host '6. Primeiro arranque: idioma, cabo de rede, login Steam, atualizacoes.'
    Write-Host ''
    Write-Host 'Se o Windows disser que a pen precisa de formatacao, clica Cancelar.'
    Stop-Transcript | Out-Null
    exit 0
} catch {
    Write-Host ''
    Write-Host "ERRO: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Log: $LogFile"
    try { Stop-Transcript | Out-Null } catch {}
    exit 1
}
