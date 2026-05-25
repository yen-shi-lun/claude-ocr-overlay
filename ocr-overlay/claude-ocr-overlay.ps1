param([switch]$SelfTest)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Runtime.WindowsRuntime

Add-Type @"
using System;
using System.Runtime.InteropServices;

public static class DpiAwareness {
  [DllImport("user32.dll")]
  private static extern bool SetProcessDpiAwarenessContext(IntPtr dpiContext);

  [DllImport("user32.dll")]
  private static extern bool SetProcessDPIAware();

  public static void Enable() {
    // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4
    if (!SetProcessDpiAwarenessContext(new IntPtr(-4))) {
      SetProcessDPIAware();
    }
  }
}
"@

[DpiAwareness]::Enable()

[Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
[Windows.Globalization.Language, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
[Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
[Windows.Graphics.Imaging.SoftwareBitmap, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
[Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime] | Out-Null
[Windows.Storage.FileAccessMode, Windows.Storage, ContentType = WindowsRuntime] | Out-Null
[Windows.Storage.Streams.IRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime] | Out-Null

function Import-Translations {
  $path = Join-Path $PSScriptRoot "translations.json"
  $json = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
  $object = $json | ConvertFrom-Json
  $table = [System.Collections.Hashtable]::new([System.StringComparer]::OrdinalIgnoreCase)
  foreach ($property in $object.PSObject.Properties) {
    $table[$property.Name] = [string]$property.Value
  }
  return $table
}

$Script:Translations = Import-Translations

if ($SelfTest) {
  $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage([Windows.Globalization.Language]::new("en-US"))
  if ($null -eq $engine) {
    throw "Windows OCR engine for en-US is not available."
  }
  "translations=$($Script:Translations.Count)"
  "ocr=en-US"
  exit 0
}

function Await-WinRtOperation {
  param(
    [Parameter(Mandatory = $true)] $Operation,
    [Parameter(Mandatory = $true)] [Type] $ResultType
  )

  $method = [System.WindowsRuntimeSystemExtensions].GetMethods() |
    Where-Object {
      $_.Name -eq "AsTask" -and
      $_.IsGenericMethodDefinition -and
      $_.GetParameters().Count -eq 1 -and
      $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    } |
    Select-Object -First 1

  if ($null -eq $method) {
    throw "Cannot find WindowsRuntimeSystemExtensions.AsTask for IAsyncOperation."
  }

  $task = $method.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
  $task.Wait()
  return $task.Result
}

function Get-VirtualScreenBounds {
  return [System.Windows.Forms.SystemInformation]::VirtualScreen
}

function Capture-ScreenToFile {
  param([Parameter(Mandatory = $true)] [string] $Path)

  $bounds = Get-VirtualScreenBounds
  $bitmap = [System.Drawing.Bitmap]::new($bounds.Width, $bounds.Height)
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen(
      [int]$bounds.Left,
      [int]$bounds.Top,
      0,
      0,
      $bounds.Size,
      [System.Drawing.CopyPixelOperation]::SourceCopy
    )
    $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
  }
  finally {
    $graphics.Dispose()
    $bitmap.Dispose()
  }
}

function Invoke-WindowsOcr {
  param([Parameter(Mandatory = $true)] [string] $ImagePath)

  $language = [Windows.Globalization.Language]::new("en-US")
  $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($language)
  if ($null -eq $engine) {
    throw "Windows OCR engine for en-US is not available."
  }

  $file = Await-WinRtOperation ([Windows.Storage.StorageFile]::GetFileFromPathAsync($ImagePath)) ([Windows.Storage.StorageFile])
  $stream = Await-WinRtOperation ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
  $decoder = Await-WinRtOperation ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
  $bitmap = Await-WinRtOperation ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
  return Await-WinRtOperation ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
}

# 用 char codes 建立 UI 項目符號的字元類（避免在原始碼中直接寫 Unicode，
# 在沒有 BOM 的 PowerShell 5.1 環境下也能正常解析）
$Script:BulletChars = -join (@(0x2022, 0x25E6, 0x2605, 0x2606, 0x25AA, 0x25AB,
                              0x2713, 0x2717, 0x2192, 0x2190, 0x2191, 0x2193,
                              0x00BB, 0x00AB, 0x00B7, 0x25CF, 0x25CB, 0x25A1, 0x25A0) |
                            ForEach-Object { [char]$_ })
$Script:BulletPattern = "^[+\-*" + [regex]::Escape($Script:BulletChars) + "]+\s*"

function Get-Translation {
  param([Parameter(Mandatory = $true)] [string] $Text)

  $clean = ($Text -replace "\s+", " ").Trim()
  if ([string]::IsNullOrWhiteSpace($clean)) { return $null }

  # 嘗試 1：完全匹配
  if ($Script:Translations.ContainsKey($clean)) {
    return $Script:Translations[$clean]
  }

  # 嘗試 2：剝除前綴常見 UI 項目符號後重新匹配（+ - * 等）
  $stripped = $clean -replace $Script:BulletPattern, ""
  if ($stripped -ne $clean -and $Script:Translations.ContainsKey($stripped)) {
    return $Script:Translations[$stripped]
  }

  # 嘗試 3：剝除前綴的「單一字母+空白」（OCR 把圖示誤判為字母，例如圖示 -> K）
  #         但前綴字母本身有對應翻譯則保留（例如 "I" -> "我"）
  if ($clean -match "^([A-Za-z])\s+(.+)$") {
    $firstChar = $matches[1]
    $rest = $matches[2]
    if (-not $Script:Translations.ContainsKey($firstChar) -and $Script:Translations.ContainsKey($rest)) {
      return $Script:Translations[$rest]
    }
  }

  # 嘗試 4：剝除前綴 1~3 個非英數字字元後重新匹配（更積極的圖示處理）
  $rest2 = $clean -replace "^[^A-Za-z0-9]{1,3}\s+", ""
  if ($rest2 -ne $clean -and $Script:Translations.ContainsKey($rest2)) {
    return $Script:Translations[$rest2]
  }

  # 嘗試 5：word-level fallback（未翻譯的字保留原樣，但略過孤立單字母）
  $parts = @()
  $hasTranslation = $false
  foreach ($token in ($clean -split " ")) {
    $word = ($token -replace "^[^\w]+|[^\w]+$", "")
    if ([string]::IsNullOrWhiteSpace($word)) { continue }
    if ($Script:Translations.ContainsKey($word)) {
      $parts += $Script:Translations[$word]
      $hasTranslation = $true
    } else {
      # 略過落單的單個英文字母（很可能是 OCR 把圖示誤判）
      if ($word.Length -eq 1 -and $word -match "[A-Za-z]") { continue }
      $parts += $word
    }
  }

  if ($hasTranslation -and ($parts -join " ") -ne $clean) {
    return ($parts -join " ")
  }

  return $null
}

function Get-LineBounds {
  param([Parameter(Mandatory = $true)] $Line)

  $words = @($Line.Words)
  if ($words.Count -eq 0) {
    return $null
  }

  $left = [double]::PositiveInfinity
  $top = [double]::PositiveInfinity
  $right = 0.0
  $bottom = 0.0

  foreach ($word in $words) {
    $rect = @($word.BoundingRect)[0]
    $x = [double]$rect.X
    $y = [double]$rect.Y
    $w = [double]$rect.Width
    $h = [double]$rect.Height

    if ($x -lt $left) { $left = $x }
    if ($y -lt $top) { $top = $y }
    if (($x + $w) -gt $right) { $right = $x + $w }
    if (($y + $h) -gt $bottom) { $bottom = $y + $h }
  }

  return [pscustomobject]@{
    X = [int][Math]::Round($left)
    Y = [int][Math]::Round($top)
    Width = [int][Math]::Max(1, [Math]::Round($right - $left))
    Height = [int][Math]::Max(1, [Math]::Round($bottom - $top))
  }
}

function New-OverlayForm {
  $bounds = Get-VirtualScreenBounds
  $form = [System.Windows.Forms.Form]::new()
  $form.Text = "Claude OCR Overlay"
  $form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
  $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
  $form.ShowInTaskbar = $true
  $form.TopMost = $true
  $form.BackColor = [System.Drawing.Color]::Magenta
  $form.TransparencyKey = [System.Drawing.Color]::Magenta
  $form.Bounds = $bounds
  return $form
}

function New-ControlPanel {
  param(
    [Parameter(Mandatory = $true)] [System.Windows.Forms.Form] $Overlay,
    [Parameter(Mandatory = $true)] [System.Windows.Forms.Label] $Status
  )

  $panel = [System.Windows.Forms.Panel]::new()
  $panel.BackColor = [System.Drawing.Color]::FromArgb(28, 26, 24)
  $panel.Width = 360
  $panel.Height = 44
  $panel.Left = $Overlay.ClientSize.Width - $panel.Width - 16
  $panel.Top = $Overlay.ClientSize.Height - $panel.Height - 16
  $panel.Anchor = [System.Windows.Forms.AnchorStyles]::Right -bor [System.Windows.Forms.AnchorStyles]::Bottom

  $ocrButton = [System.Windows.Forms.Button]::new()
  $ocrButton.Text = "OCR"
  $ocrButton.Width = 58
  $ocrButton.Height = 28
  $ocrButton.Left = 8
  $ocrButton.Top = 8
  $ocrButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
  $ocrButton.ForeColor = [System.Drawing.Color]::White
  $ocrButton.BackColor = [System.Drawing.Color]::FromArgb(45, 42, 38)
  $ocrButton.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(245, 222, 143)

  $clearButton = [System.Windows.Forms.Button]::new()
  $clearButton.Text = "Clear"
  $clearButton.Width = 58
  $clearButton.Height = 28
  $clearButton.Left = 72
  $clearButton.Top = 8
  $clearButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
  $clearButton.ForeColor = [System.Drawing.Color]::White
  $clearButton.BackColor = [System.Drawing.Color]::FromArgb(45, 42, 38)
  $clearButton.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(245, 222, 143)

  $closeButton = [System.Windows.Forms.Button]::new()
  $closeButton.Text = "Close"
  $closeButton.Width = 58
  $closeButton.Height = 28
  $closeButton.Left = 136
  $closeButton.Top = 8
  $closeButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
  $closeButton.ForeColor = [System.Drawing.Color]::White
  $closeButton.BackColor = [System.Drawing.Color]::FromArgb(45, 42, 38)
  $closeButton.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(245, 222, 143)

  $autoButton = [System.Windows.Forms.Button]::new()
  $autoButton.Text = "Auto"
  $autoButton.Width = 58
  $autoButton.Height = 28
  $autoButton.Left = 200
  $autoButton.Top = 8
  $autoButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
  $autoButton.ForeColor = [System.Drawing.Color]::White
  $autoButton.BackColor = [System.Drawing.Color]::FromArgb(45, 42, 38)
  $autoButton.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(245, 222, 143)

  $intervalButton = [System.Windows.Forms.Button]::new()
  $intervalButton.Text = "5s"
  $intervalButton.Width = 44
  $intervalButton.Height = 28
  $intervalButton.Left = 264
  $intervalButton.Top = 8
  $intervalButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
  $intervalButton.ForeColor = [System.Drawing.Color]::White
  $intervalButton.BackColor = [System.Drawing.Color]::FromArgb(45, 42, 38)
  $intervalButton.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(245, 222, 143)

  $Status.AutoSize = $true
  $Status.Text = "Ready"
  $Status.ForeColor = [System.Drawing.Color]::White
  $Status.BackColor = [System.Drawing.Color]::FromArgb(28, 26, 24)
  $Status.Left = 314
  $Status.Top = 14

  $panel.Controls.Add($ocrButton)
  $panel.Controls.Add($clearButton)
  $panel.Controls.Add($closeButton)
  $panel.Controls.Add($autoButton)
  $panel.Controls.Add($intervalButton)
  $panel.Controls.Add($Status)
  $Overlay.Controls.Add($panel)

  return [pscustomobject]@{
    Panel = $panel
    OcrButton = $ocrButton
    ClearButton = $clearButton
    CloseButton = $closeButton
    AutoButton = $autoButton
    IntervalButton = $intervalButton
  }
}

function Clear-TranslationLabels {
  param(
    [Parameter(Mandatory = $true)] [System.Windows.Forms.Form] $Overlay,
    [Parameter(Mandatory = $true)] [System.Windows.Forms.Control] $Panel
  )

  $Script:OverlayItems = @()
  $Overlay.Invalidate()
}

function Refresh-Overlay {
  param(
    [Parameter(Mandatory = $true)] [System.Windows.Forms.Form] $Overlay,
    [Parameter(Mandatory = $true)] [System.Windows.Forms.Control] $Panel,
    [Parameter(Mandatory = $true)] [System.Windows.Forms.Label] $Status
  )

  if ($Script:IsOcrRunning) {
    return
  }

  $Script:IsOcrRunning = $true
  try {
    Clear-TranslationLabels -Overlay $Overlay -Panel $Panel
    $Status.Text = "OCR..."
    [System.Windows.Forms.Application]::DoEvents()

    $oldOpacity = $Overlay.Opacity
    $Overlay.Opacity = 0
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 160

    $temp = Join-Path $env:TEMP "claude-ocr-overlay.png"
    Capture-ScreenToFile -Path $temp
    $Overlay.Opacity = $oldOpacity
    [System.Windows.Forms.Application]::DoEvents()

    $ocr = Invoke-WindowsOcr -ImagePath $temp
    $count = 0
    foreach ($line in $ocr.Lines) {
      $translated = Get-Translation -Text $line.Text
      if (-not $translated) { continue }

      $bounds = Get-LineBounds -Line $line
      if ($null -eq $bounds) { continue }

      $Script:OverlayItems += [pscustomobject]@{
        X = [int]($bounds.X + $bounds.Width + 8)
        Y = [int]($bounds.Y - 1)
        Text = $translated
      }
      $count += 1
    }

    $Status.Text = "$count"
    $Overlay.Invalidate()
  }
  catch {
    $Overlay.Opacity = 1
    $Status.Text = "Failed"
    [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, "Claude OCR Overlay") | Out-Null
  }
  finally {
    $Script:IsOcrRunning = $false
  }
}

[System.Windows.Forms.Application]::EnableVisualStyles()
$Script:OverlayItems = @()
$Script:IsOcrRunning = $false
$Script:AutoEnabled = $false
$Script:AutoIntervalMs = 5000
$overlay = New-OverlayForm
$status = [System.Windows.Forms.Label]::new()
$controls = New-ControlPanel -Overlay $overlay -Status $status
$timer = [System.Windows.Forms.Timer]::new()
$timer.Interval = $Script:AutoIntervalMs

$overlay.Add_Paint({
  param($sender, $eventArgs)

  $graphics = $eventArgs.Graphics
  $graphics.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::SingleBitPerPixelGridFit
  $brush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 245, 222, 143))
  $font = [System.Drawing.Font]::new("Microsoft JhengHei UI", 10, [System.Drawing.FontStyle]::Regular)

  try {
    foreach ($item in $Script:OverlayItems) {
      $graphics.DrawString([string]$item.Text, $font, $brush, [single]$item.X, [single]$item.Y)
    }
  }
  finally {
    $font.Dispose()
    $brush.Dispose()
  }
})

$controls.OcrButton.Add_Click({
  Refresh-Overlay -Overlay $overlay -Panel $controls.Panel -Status $status
})
$controls.ClearButton.Add_Click({
  Clear-TranslationLabels -Overlay $overlay -Panel $controls.Panel
  $status.Text = "Ready"
})
$controls.CloseButton.Add_Click({
  $timer.Stop()
  $timer.Dispose()
  $overlay.Close()
})
$controls.IntervalButton.Add_Click({
  if ($Script:AutoIntervalMs -eq 5000) {
    $Script:AutoIntervalMs = 3000
    $controls.IntervalButton.Text = "3s"
  } else {
    $Script:AutoIntervalMs = 5000
    $controls.IntervalButton.Text = "5s"
  }
  $timer.Interval = $Script:AutoIntervalMs
})
$controls.AutoButton.Add_Click({
  $Script:AutoEnabled = -not $Script:AutoEnabled
  if ($Script:AutoEnabled) {
    $controls.AutoButton.Text = "Stop"
    $controls.AutoButton.BackColor = [System.Drawing.Color]::FromArgb(103, 61, 42)
    $timer.Start()
    Refresh-Overlay -Overlay $overlay -Panel $controls.Panel -Status $status
  } else {
    $controls.AutoButton.Text = "Auto"
    $controls.AutoButton.BackColor = [System.Drawing.Color]::FromArgb(45, 42, 38)
    $timer.Stop()
  }
})
$timer.Add_Tick({
  Refresh-Overlay -Overlay $overlay -Panel $controls.Panel -Status $status
})

[System.Windows.Forms.Application]::Run($overlay)
