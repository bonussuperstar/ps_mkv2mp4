#Requires -Version 5.1
<#
.SYNOPSIS
    Conversor ràpid MKV a MP4 amb finestra Drag & Drop, mode avançat per xarxes socials
    i detecció automàtica d'acceleració per maquinari (NVIDIA -> AMD -> Intel).
#>

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Habilitar nitidesa en pantalles High-DPI
try {
    Add-Type -TypeDefinition @"
    using System.Runtime.InteropServices;
    public class DpiFix {
        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();
    }
"@ -ErrorAction SilentlyContinue
    [DpiFix]::SetProcessDPIAware() | Out-Null
} catch {}

[System.Windows.Forms.Application]::EnableVisualStyles()

# --- Localització de FFmpeg i FFprobe ---
$script:BaseDir = if ($PSScriptRoot) { $PSScriptRoot } else { [System.AppDomain]::CurrentDomain.BaseDirectory }

function Find-Binary([string]$Name) {
    $localPath = Join-Path $script:BaseDir $Name
    if (Test-Path $localPath) { return $localPath }
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

$script:FfmpegPath  = Find-Binary "ffmpeg.exe"
$script:FfprobePath = Find-Binary "ffprobe.exe"

if (-not $script:FfmpegPath) {
    [System.Windows.Forms.MessageBox]::Show(
        "No s'ha trobat 'ffmpeg.exe'. Col·loca'l a la mateixa carpeta que aquest script o afegeix-lo al PATH del sistema.",
        "FFmpeg no trobat",
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null
    exit 1
}

# --- Detecció real de codificador per maquinari (NVIDIA -> AMD -> Intel -> CPU) ---
function Get-BestHardwareEncoder {
    $candidates = @(
        @{ Codec = "h264_nvenc"; Label = "NVIDIA NVENC (h264_nvenc)" },
        @{ Codec = "h264_amf";   Label = "AMD AMF (h264_amf)" },
        @{ Codec = "h264_qsv";   Label = "Intel QuickSync (h264_qsv)" }
    )

    foreach ($item in $candidates) {
        $codec = $item.Codec
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:FfmpegPath
        $psi.Arguments = "-hide_banner -loglevel error -f lavfi -i `"nullsrc=s=256x256:d=0.1`" -c:v $codec -f null -"
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardError = $true

        $proc = [System.Diagnostics.Process]::Start($psi)
        $proc.WaitForExit(5000) | Out-Null
        if ($proc.HasExited -and $proc.ExitCode -eq 0) {
            return $item
        }
        if (-not $proc.HasExited) { $proc.Kill() }
    }

    return @{ Codec = "libx264"; Label = "CPU Software (libx264)" }
}

$script:HwEncoder = Get-BestHardwareEncoder

# --- Inspecció del fitxer (pes i durada) ---
function Get-MediaDetails([string]$FilePath) {
    $sizeMB = [math]::Round(((Get-Item $FilePath).Length / 1MB), 2)
    $durationSec = 0.0

    if ($script:FfprobePath) {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:FfprobePath
        $psi.Arguments = "-v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 `"$FilePath`""
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        $out = $proc.StandardOutput.ReadToEnd().Trim()
        $proc.WaitForExit(4000) | Out-Null
        [double]::TryParse($out, [System.Globalization.NumberStyles]::Any, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$durationSec) | Out-Null
    }

    if ($durationSec -le 0) {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:FfmpegPath
        $psi.Arguments = "-hide_banner -i `"$FilePath`""
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardError = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        $err = $proc.StandardError.ReadToEnd()
        $proc.WaitForExit(4000) | Out-Null
        if ($err -match "Duration:\s*(\d{2}):(\d{2}):(\d{2}\.\d+)") {
            $durationSec = ([int]$Matches[1] * 3600) + ([int]$Matches[2] * 60) + [double]::Parse($Matches[3], [System.Globalization.CultureInfo]::InvariantCulture)
        }
    }

    return @{
        SizeMB      = $sizeMB
        DurationSec = [math]::Max($durationSec, 1.0)
    }
}

# --- Càlcul intel·ligent de bitrate segons pes del fitxer i plataforma ---
function Get-EncodingProfile([double]$SizeMB, [double]$DurationSec, [int]$Height, [int]$PresetIndex) {
    # Sostres i mínims raonables segons resolució (kbps)
    switch ($Height) {
        480  { $maxCap = 1200; $minFloor = 250; $audioKbps = 96;  $balancedKbps = 950 }
        720  { $maxCap = 2500; $minFloor = 450; $audioKbps = 128; $balancedKbps = 2000 }
        1080 { $maxCap = 4500; $minFloor = 800; $audioKbps = 160; $balancedKbps = 3800 }
        default { $maxCap = 2500; $minFloor = 450; $audioKbps = 128; $balancedKbps = 2000 }
    }

    # Límits de pes objectiu segons plataforma seleccionada
    switch ($PresetIndex) {
        0 { $targetMaxMB = 45.0 }   # Bluesky / Xarxes lleuger (< 50 MB)
        1 { $targetMaxMB = 120.0 }  # Twitter / X lleuger (< 512 MB, pujada ràpida)
        2 { $targetMaxMB = 20.0 }   # Ultra lleuger / Missatgeria
        3 { $targetMaxMB = 0.0 }    # Sense límit fix (qualitat web equilibrada)
        default { $targetMaxMB = 45.0 }
    }

    # Bitrate original aproximat per evitar inflar fitxers que ja són petits
    $origTotalKbps = ($SizeMB * 8192.0) / $DurationSec
    $origVideoCap  = [math]::Max($minFloor, [math]::Floor($origTotalKbps * 0.90))

    if ($targetMaxMB -gt 0) {
        # Factor 0.92 de marge per capçaleres MP4 i pics VBR
        $budgetTotalKbps = ($targetMaxMB * 8192.0 * 0.92) / $DurationSec
        $calcVideoKbps   = [math]::Floor($budgetTotalKbps - $audioKbps)
        $videoKbps       = [math]::Min($maxCap, [math]::Max($minFloor, $calcVideoKbps))

        # Si el fitxer original ja pesa menys del límit, no superem el seu bitrate original
        if ($SizeMB -le $targetMaxMB) {
            $videoKbps = [math]::Min($videoKbps, [math]::Max($minFloor, $origVideoCap))
        }
    } else {
        $videoKbps = [math]::Min($balancedKbps, [math]::Max($minFloor, $origVideoCap))
    }

    $estSizeMB = [math]::Round((($videoKbps + $audioKbps) * $DurationSec) / 8192.0, 1)

    return @{
        VideoKbps = $videoKbps
        AudioKbps = $audioKbps
        EstSizeMB = $estSizeMB
        TargetMB  = $targetMaxMB
    }
}

# --- Construcció de la interfície gràfica ---
$script:Form = New-Object System.Windows.Forms.Form
$script:Form.Text = "MKV -> MP4 Conversor Ràpid"
$script:Form.Size = New-Object System.Drawing.Size(540, 360)
$script:Form.MinimumSize = New-Object System.Drawing.Size(540, 360)
$script:Form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedSingle
$script:Form.MaximizeBox = $false
$script:Form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$script:Form.BackColor = [System.Drawing.Color]::FromArgb(245, 247, 250)
$script:Form.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)

# Zona Drag & Drop
$script:DropPanel = New-Object System.Windows.Forms.Panel
$script:DropPanel.Location = New-Object System.Drawing.Point(16, 14)
$script:DropPanel.Size = New-Object System.Drawing.Size(492, 120)
$script:DropPanel.BackColor = [System.Drawing.Color]::White
$script:DropPanel.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
$script:DropPanel.AllowDrop = $true
$script:DropPanel.Cursor = [System.Windows.Forms.Cursors]::Hand

$script:DropLabel = New-Object System.Windows.Forms.Label
$script:DropLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
$script:DropLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
$script:DropLabel.Text = "Arrossega aquí els fitxers .MKV`r`n(o fes clic per seleccionar-los manualment)"
$script:DropLabel.Font = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
$script:DropLabel.ForeColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
$script:DropPanel.Controls.Add($script:DropLabel)
$script:Form.Controls.Add($script:DropPanel)

# Checkbox Mode Avançat
$script:ChkAdvanced = New-Object System.Windows.Forms.CheckBox
$script:ChkAdvanced.Location = New-Object System.Drawing.Point(18, 144)
$script:ChkAdvanced.Size = New-Object System.Drawing.Size(490, 24)
$script:ChkAdvanced.Text = "Mode avançat (canviar resolució i comprimir per Twitter/X o Bluesky)"
$script:ChkAdvanced.Font = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Bold)
$script:ChkAdvanced.ForeColor = [System.Drawing.Color]::FromArgb(26, 54, 93)
$script:Form.Controls.Add($script:ChkAdvanced)

# Panell d'opcions avançades (ocult per defecte)
$script:AdvGroup = New-Object System.Windows.Forms.GroupBox
$script:AdvGroup.Location = New-Object System.Drawing.Point(16, 174)
$script:AdvGroup.Size = New-Object System.Drawing.Size(492, 148)
$script:AdvGroup.Text = "Perfils de sortida lleugers i acceleració HW"
$script:AdvGroup.Visible = $false

$lblRes = New-Object System.Windows.Forms.Label
$lblRes.Location = New-Object System.Drawing.Point(12, 26)
$lblRes.Size = New-Object System.Drawing.Size(145, 22)
$lblRes.Text = "Resolució de sortida:"
$script:AdvGroup.Controls.Add($lblRes)

$script:CmbRes = New-Object System.Windows.Forms.ComboBox
$script:CmbRes.Location = New-Object System.Drawing.Point(160, 23)
$script:CmbRes.Size = New-Object System.Drawing.Size(316, 25)
$script:CmbRes.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
[void]$script:CmbRes.Items.Add("480p (SD - Lleuger / Mòbil)")
[void]$script:CmbRes.Items.Add("720p (HD - Recomanat xarxes)")
[void]$script:CmbRes.Items.Add("1080p (Full HD - Alta definició)")
$script:CmbRes.SelectedIndex = 1
$script:AdvGroup.Controls.Add($script:CmbRes)

$lblPreset = New-Object System.Windows.Forms.Label
$lblPreset.Location = New-Object System.Drawing.Point(12, 58)
$lblPreset.Size = New-Object System.Drawing.Size(145, 22)
$lblPreset.Text = "Preset plataforma / pes:"
$script:AdvGroup.Controls.Add($lblPreset)

$script:CmbPreset = New-Object System.Windows.Forms.ComboBox
$script:CmbPreset.Location = New-Object System.Drawing.Point(160, 55)
$script:CmbPreset.Size = New-Object System.Drawing.Size(316, 25)
$script:CmbPreset.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
[void]$script:CmbPreset.Items.Add("Bluesky / Xarxes lleuger (màx. ~45 MB)")
[void]$script:CmbPreset.Items.Add("Twitter / X estàndard lleuger (màx. ~120 MB)")
[void]$script:CmbPreset.Items.Add("Ultra lleuger / Missatgeria (màx. ~20 MB)")
[void]$script:CmbPreset.Items.Add("Qualitat web equilibrada (sense límit fix)")
$script:CmbPreset.SelectedIndex = 0
$script:AdvGroup.Controls.Add($script:CmbPreset)

$script:LblHwInfo = New-Object System.Windows.Forms.Label
$script:LblHwInfo.Location = New-Object System.Drawing.Point(12, 90)
$script:LblHwInfo.Size = New-Object System.Drawing.Size(466, 20)
$script:LblHwInfo.Text = "Codificador detectat: $($script:HwEncoder.Label)"
$script:LblHwInfo.ForeColor = [System.Drawing.Color]::FromArgb(22, 101, 52)
$script:AdvGroup.Controls.Add($script:LblHwInfo)

$script:LblWeightInfo = New-Object System.Windows.Forms.Label
$script:LblWeightInfo.Location = New-Object System.Drawing.Point(12, 114)
$script:LblWeightInfo.Size = New-Object System.Drawing.Size(466, 24)
$script:LblWeightInfo.Text = "Detecció de pes activa: s'ajustarà el bitrate segons la mida del fitxer."
$script:LblWeightInfo.ForeColor = [System.Drawing.Color]::FromArgb(74, 85, 104)
$script:AdvGroup.Controls.Add($script:LblWeightInfo)

$script:Form.Controls.Add($script:AdvGroup)

# Barra de progrés i registre d'estat
$script:ProgressBar = New-Object System.Windows.Forms.ProgressBar
$script:ProgressBar.Location = New-Object System.Drawing.Point(16, 176)
$script:ProgressBar.Size = New-Object System.Drawing.Size(492, 18)
$script:ProgressBar.Style = [System.Windows.Forms.ProgressBarStyle]::Continuous
$script:Form.Controls.Add($script:ProgressBar)

$script:TxtLog = New-Object System.Windows.Forms.TextBox
$script:TxtLog.Location = New-Object System.Drawing.Point(16, 202)
$script:TxtLog.Size = New-Object System.Drawing.Size(492, 105)
$script:TxtLog.Multiline = $true
$script:TxtLog.ReadOnly = $true
$script:TxtLog.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
$script:TxtLog.BackColor = [System.Drawing.Color]::White
$script:TxtLog.Font = New-Object System.Drawing.Font("Consolas", 8.5)
$script:TxtLog.Text = "Preparat. Mode actual: Còpia directa (remux sense pèrdua a MP4)."
$script:Form.Controls.Add($script:TxtLog)

# --- Ajust dinàmic de la finestra en activar/desactivar Mode Avançat ---
function Update-Layout {
    if ($script:ChkAdvanced.Checked) {
        $script:AdvGroup.Visible = $true
        $script:ProgressBar.Location = New-Object System.Drawing.Point(16, 332)
        $script:TxtLog.Location = New-Object System.Drawing.Point(16, 358)
        $script:Form.ClientSize = New-Object System.Drawing.Size(524, 476)
    } else {
        $script:AdvGroup.Visible = $false
        $script:ProgressBar.Location = New-Object System.Drawing.Point(16, 176)
        $script:TxtLog.Location = New-Object System.Drawing.Point(16, 202)
        $script:Form.ClientSize = New-Object System.Drawing.Size(524, 320)
    }
}

$script:ChkAdvanced.Add_CheckedChanged({
    Update-Layout
    if ($script:ChkAdvanced.Checked) {
        Add-Log "Mode avançat activat -> $($script:HwEncoder.Label)"
    } else {
        Add-Log "Mode simple activat -> Còpia directa d'àudio i vídeo a MP4."
    }
})

function Add-Log([string]$Message) {
    $timestamp = (Get-Date).ToString("HH:mm:ss")
    $script:TxtLog.AppendText("`r`n[$timestamp] $Message")
    $script:TxtLog.SelectionStart = $script:TxtLog.Text.Length
    $script:TxtLog.ScrollToCaret()
}

function Get-SafeOutputPath([string]$InputPath, [string]$Suffix) {
    $dir  = [System.IO.Path]::GetDirectoryName($InputPath)
    $name = [System.IO.Path]::GetFileNameWithoutExtension($InputPath)
    $candidate = Join-Path $dir "$name$Suffix.mp4"
    $counter = 1
    while (Test-Path $candidate) {
        $candidate = Join-Path $dir "${name}${Suffix}_$counter.mp4"
        $counter++
    }
    return $candidate
}

# --- Processament dels fitxers ---
function Invoke-ConvertFiles([string[]]$Files) {
    $mkvFiles = $Files | Where-Object { (Test-Path $_ -PathType Leaf) -and ([System.IO.Path]::GetExtension($_).ToLower() -eq ".mkv") }

    if (-not $mkvFiles -or $mkvFiles.Count -eq 0) {
        Add-Log "Cap fitxer .MKV vàlid detectat."
        return
    }

    $script:DropPanel.Enabled = $false
    $script:ChkAdvanced.Enabled = $false
    $script:AdvGroup.Enabled = $false
    $script:ProgressBar.Value = 0
    $script:ProgressBar.Maximum = $mkvFiles.Count

    $index = 0
    foreach ($file in $mkvFiles) {
        $index++
        $fileName = [System.IO.Path]::GetFileName($file)
        $origSizeMB = [math]::Round(((Get-Item $file).Length / 1MB), 2)

        if (-not $script:ChkAdvanced.Checked) {
            # MODE SIMPLE: Còpia directa d'àudio i vídeo al contenidor MP4
            $outPath = Get-SafeOutputPath -InputPath $file -Suffix ""
            Add-Log "[$index/$($mkvFiles.Count)] Copiant fluxos: $fileName ($origSizeMB MB)..."
            $ffArgs = "-y -hide_banner -loglevel error -i `"$file`" -c:v copy -c:a copy -movflags +faststart `"$outPath`""
        } else {
            # MODE AVANÇAT: Detecció de pes + Reescalat + Acceleració HW
            $height = switch ($script:CmbRes.SelectedIndex) {
                0 { 480 }
                1 { 720 }
                2 { 1080 }
                default { 720 }
            }

            $info = Get-MediaDetails -FilePath $file
            $prof = Get-EncodingProfile -SizeMB $info.SizeMB -DurationSec $info.DurationSec -Height $height -PresetIndex $script:CmbPreset.SelectedIndex

            $script:LblWeightInfo.Text = "Detectat: $($info.SizeMB) MB ($([math]::Round($info.DurationSec))s) -> ~$($prof.EstSizeMB) MB ($($prof.VideoKbps) kbps)"
            $outPath = Get-SafeOutputPath -InputPath $file -Suffix "_${height}p"

            $vRate = "$($prof.VideoKbps)k"
            $vMax  = "$([math]::Floor($prof.VideoKbps * 1.25))k"
            $vBuf  = "$([math]::Floor($prof.VideoKbps * 2.0))k"
            $aRate = "$($prof.AudioKbps)k"

            $codec = $script:HwEncoder.Codec
            $hwFlags = switch ($codec) {
                "h264_nvenc" { "-c:v h264_nvenc -preset p4 -rc vbr -b:v $vRate -maxrate $vMax -bufsize $vBuf" }
                "h264_amf"   { "-c:v h264_amf -quality balanced -rc vbr_peak -b:v $vRate -maxrate $vMax -bufsize $vBuf" }
                "h264_qsv"   { "-c:v h264_qsv -preset medium -b:v $vRate -maxrate $vMax -bufsize $vBuf" }
                default      { "-c:v libx264 -preset fast -b:v $vRate -maxrate $vMax -bufsize $vBuf" }
            }

            Add-Log "[$index/$($mkvFiles.Count)] Codificant ${height}p ($codec, $vRate): $fileName ($origSizeMB MB)..."
            $ffArgs = "-y -hide_banner -loglevel error -i `"$file`" -vf `"scale=-2:${height}`" $hwFlags -pix_fmt yuv420p -c:a aac -b:a $aRate -movflags +faststart `"$outPath`""
        }

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:FfmpegPath
        $psi.Arguments = $ffArgs
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardError = $true

        $proc = [System.Diagnostics.Process]::Start($psi)
        while (-not $proc.HasExited) {
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 50
        }

        $errText = $proc.StandardError.ReadToEnd()
        if ($proc.ExitCode -eq 0 -and (Test-Path $outPath)) {
            $newSizeMB = [math]::Round(((Get-Item $outPath).Length / 1MB), 2)
            $outName = [System.IO.Path]::GetFileName($outPath)
            Add-Log "OK -> $outName ($origSizeMB MB -> $newSizeMB MB)"
        } else {
            Add-Log "ERROR amb $fileName`: $errText"
        }

        $script:ProgressBar.Value = $index
    }

    $script:DropPanel.Enabled = $true
    $script:ChkAdvanced.Enabled = $true
    $script:AdvGroup.Enabled = $true
    Add-Log "Procés finalitzat."
}

# --- Esdeveniments Drag & Drop i Clic ---
$script:DropPanel.Add_DragEnter({
    param($sender, $e)
    if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
        $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy
        $script:DropPanel.BackColor = [System.Drawing.Color]::FromArgb(235, 248, 255)
    }
})

$script:DropPanel.Add_DragLeave({
    $script:DropPanel.BackColor = [System.Drawing.Color]::White
})

$script:DropPanel.Add_DragDrop({
    param($sender, $e)
    $script:DropPanel.BackColor = [System.Drawing.Color]::White
    $dropped = $e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
    Invoke-ConvertFiles -Files $dropped
})

$selectClick = {
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Filter = "Fitxers Matroska (*.mkv)|*.mkv"
    $dlg.Multiselect = $true
    $dlg.Title = "Selecciona un o més fitxers MKV"
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        Invoke-ConvertFiles -Files $dlg.FileNames
    }
}

$script:DropPanel.Add_Click($selectClick)
$script:DropLabel.Add_Click($selectClick)

Update-Layout
[void]$script:Form.ShowDialog()