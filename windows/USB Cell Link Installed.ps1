$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -Path (Join-Path $PSScriptRoot 'TaskbarIdentity.cs')
[UsbCellLink.TaskbarIdentity]::SetProcessIdentity()
$project = Split-Path $PSScriptRoot -Parent
$native = Join-Path $project 'direct-usb\windows'
$protocol = Join-Path $project 'temporary\windows'
Add-Type -Path @((Join-Path $native 'DirectUsb.cs'),(Join-Path $native 'SharingBridge.cs'),(Join-Path $native 'SocksGateway.cs'),(Join-Path $protocol 'DebugIdentity.cs'),(Join-Path $protocol 'DebugClient.cs'),(Join-Path $protocol 'ConnectionProbe.cs'),(Join-Path $protocol 'InternetHealthMonitor.cs')) -ReferencedAssemblies System.dll,System.Core.dll,System.Security.dll,System.Numerics.dll
$script:stateDirectory = Join-Path $env:LOCALAPPDATA 'USBCellLink'
$script:adapterRecord = Join-Path $script:stateDirectory 'adapter-relay.json'
$script:recordPort = 0
$script:connectionLog = Join-Path $script:stateDirectory 'installed-connection-log.txt'
$script:lastSummary = [DateTime]::MinValue
function Write-InstalledLog([string]$Stage,[string]$Message) {
    try {
        $line = ([string]$Message).Replace("`r",' ').Replace("`n",' | ')
        if ($line.Length -gt 4096) { $line = $line.Substring(0,4096) + ' [truncated]' }
        $entry = '{0} [{1}] {2}{3}' -f [DateTimeOffset]::Now.ToString('o'),$Stage,$line,[Environment]::NewLine
        $encoding = [Text.UTF8Encoding]::new($false)
        New-Item -ItemType Directory -Path $script:stateDirectory -Force | Out-Null
        if ((Test-Path -LiteralPath $script:connectionLog) -and ((Get-Item -LiteralPath $script:connectionLog).Length + $encoding.GetByteCount($entry) -gt 262144)) { [IO.File]::WriteAllText($script:connectionLog,'',$encoding) }
        [IO.File]::AppendAllText($script:connectionLog,$entry,$encoding)
    } catch { } # Logging must not affect connection or recovery.
}
function Write-InstalledBridgeSummary([string]$Stage) {
    if (-not $script:bridge) { return }
    try {
        $summaryMethod = $script:bridge.GetType().GetMethod('GetDiagnosticSummary')
        if ($summaryMethod) {
            $summary = [string]$summaryMethod.Invoke($script:bridge,$null)
            if ($summary.Length -le 1024 -and $summary -match '^[A-Za-z][A-Za-z0-9]*=[0-9]+(;[A-Za-z][A-Za-z0-9]*=[0-9]+)*$') {
                Write-InstalledLog $Stage $summary
                if ($script:socks -and $script:socks.GetType().GetMethod('GetDiagnosticSummary')) {
                    $gatewaySummary = [string]$script:socks.GetDiagnosticSummary()
                    if ($gatewaySummary.Length -le 1024 -and $gatewaySummary -match '^[A-Za-z][A-Za-z0-9]*=[0-9]+(;[A-Za-z][A-Za-z0-9]*=[0-9]+)*$') {
                        Write-InstalledLog 'GATEWAY_SUMMARY' $gatewaySummary
                    }
                }
                $script:lastSummary = [DateTime]::UtcNow
                return
            }
        }
        $numbers = [Collections.Generic.List[string]]::new()
        foreach ($name in @('ActiveChannels','AcceptedChannels','RejectedChannels','ReapedChannels')) {
            $property = $script:bridge.GetType().GetProperty($name)
            if (-not $property) { continue }
            $value = $property.GetValue($script:bridge,$null)
            $number = 0L
            if ([long]::TryParse([string]$value,[ref]$number)) { $numbers.Add($name + '=' + $number) }
        }
        if ($numbers.Count) { Write-InstalledLog $Stage ($numbers -join '; ') }
        $script:lastSummary = [DateTime]::UtcNow
    } catch { Write-InstalledLog 'SUMMARY_ERROR' 'Numeric connection summary could not be read.' }
}
$owner = [Diagnostics.Process]::GetCurrentProcess()
try { $script:ownerStart = $owner.StartTime.ToUniversalTime().ToString('o') } finally { $owner.Dispose() }
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$mutex = [Threading.Mutex]::new($false,"Local\USBCellLink-$sid")
$acquired = $false
try { $acquired = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired = $true }
if (-not $acquired) { [Windows.Forms.MessageBox]::Show('USB Cell Link is already open.') | Out-Null; $mutex.Dispose(); exit }
$script:link = $null; $script:client = $null; $script:identity = $null; $script:bridge = $null; $script:phoneStream = $null; $script:socks = $null; $script:internetHealth = $null
$script:healthRevision = -1L
$script:busy = $false
$script:wantConnection = $false; $script:retryArmed = $false; $script:closing = $false
$script:retryAt = [DateTime]::MinValue; $script:retryDelaySeconds = 15; $script:retryFailure = ''; $script:retryAttempts = 0
$script:brokerRequested = $false; $script:adapterStartedUtc = [DateTime]::MinValue; $script:adapterReady = $false
Write-InstalledLog 'UI_START' 'Installed frontend opened. No connection requested.'

$form = [Windows.Forms.Form]::new()
$form.Text = 'Sagvero | USB Cell Link'
$iconPath = Join-Path $project 'assets\sagvero-usb.ico'
if (Test-Path -LiteralPath $iconPath) { $form.Icon = [Drawing.Icon]::new($iconPath) }
$form.ClientSize = [Drawing.Size]::new(720,580)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'; $form.MaximizeBox = $false
$form.AutoScaleMode = 'Dpi'
$form.Font = [Drawing.Font]::new('Segoe UI',10)
$form.BackColor = [Drawing.Color]::FromArgb(11,18,24)
$form.ForeColor = [Drawing.Color]::FromArgb(245,241,234)
function Add-UiLabel($Parent,[string]$Text,[int]$X,[int]$Y,[int]$Width,[int]$Height,[single]$Size=10) {
    $item = [Windows.Forms.Label]::new(); $item.Text = $Text
    $item.Location = [Drawing.Point]::new($X,$Y); $item.Size = [Drawing.Size]::new($Width,$Height)
    $item.Font = [Drawing.Font]::new('Segoe UI',$Size)
    $Parent.Controls.Add($item); return $item
}
$script:buttonImages = [Collections.Generic.List[Drawing.Image]]::new()
function New-ButtonIcon([string]$Kind,[Drawing.Color]$Color) {
    $bitmap = [Drawing.Bitmap]::new(24,24)
    $g = [Drawing.Graphics]::FromImage($bitmap); $g.SmoothingMode = 'AntiAlias'
    $pen = [Drawing.Pen]::new($Color,1.8); $pen.StartCap = 'Round'; $pen.EndCap = 'Round'
    try {
        if ($Kind -eq 'connect') { $g.DrawArc($pen,4,4,16,16, -46,272); $g.DrawLine($pen,12,2,12,11) }
        elseif ($Kind -eq 'disconnect') { $g.DrawRectangle($pen,5,5,14,14) }
        else { $g.DrawRectangle($pen,6,2,12,20); $g.DrawLine($pen,10,18,14,18) }
    } finally { $pen.Dispose(); $g.Dispose() }
    $script:buttonImages.Add($bitmap)
    return $bitmap
}
function Add-Button([string]$Text,[int]$X,[int]$Y,[int]$Width,[string]$Kind) {
    $item = [Windows.Forms.Button]::new(); $item.Text = $Text
    $item.Location = [Drawing.Point]::new($X,$Y); $item.Size = [Drawing.Size]::new($Width,52)
    $item.FlatStyle = 'Flat'; $item.BackColor = [Drawing.Color]::FromArgb(23,32,40)
    $item.ForeColor = [Drawing.Color]::FromArgb(245,241,234)
    $item.Font = [Drawing.Font]::new('Segoe UI',11,[Drawing.FontStyle]::Bold)
    $item.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(58,66,72)
    $item.Image = New-ButtonIcon $Kind ([Drawing.Color]::FromArgb(245,241,234))
    $item.ImageAlign = 'MiddleLeft'; $item.Padding = [Windows.Forms.Padding]::new(20,0,20,0)
    $item.Cursor = [Windows.Forms.Cursors]::Hand
    $item.Add_Paint({
        param($sender,$event)
        $event.Graphics.Clear($sender.BackColor)
        if ($sender.FlatAppearance.BorderSize -gt 0) { [Windows.Forms.ControlPaint]::DrawBorder($event.Graphics,$sender.ClientRectangle,$sender.FlatAppearance.BorderColor,[Windows.Forms.ButtonBorderStyle]::Solid) }
        $textColor = if ($sender.Enabled) { $sender.ForeColor } else { [Drawing.Color]::FromArgb(113,126,136) }
        if ($sender.Image) {
            $imageY = [int](($sender.Height - $sender.Image.Height) / 2)
            if ($sender.Enabled) { $event.Graphics.DrawImage($sender.Image,24,$imageY) }
            else { [Windows.Forms.ControlPaint]::DrawImageDisabled($event.Graphics,$sender.Image,24,$imageY,$sender.BackColor) }
        }
        $textBounds = [Drawing.Rectangle]::new(52,0,$sender.Width - 76,$sender.Height)
        [Windows.Forms.TextRenderer]::DrawText($event.Graphics,$sender.Text,$sender.Font,$textBounds,$textColor,[Windows.Forms.TextFormatFlags]'HorizontalCenter,VerticalCenter')
    })
    $form.Controls.Add($item); return $item
}
$script:brandImage = $null
function Open-SagveroWebsite {
    try { Start-Process 'https://sagvero.com' | Out-Null }
    catch { [Windows.Forms.MessageBox]::Show('Open https://sagvero.com in your browser.','Sagvero') | Out-Null }
}
$brandImagePath = Join-Path $project 'assets\sagvero-wordmark.png'
if (Test-Path -LiteralPath $brandImagePath) {
    $script:brandImage = [Drawing.Image]::FromFile($brandImagePath)
    $brandMark = [Windows.Forms.PictureBox]::new()
    $brandMark.Location = [Drawing.Point]::new(26,12); $brandMark.Size = [Drawing.Size]::new(164,110)
    $brandMark.SizeMode = 'Zoom'; $brandMark.Image = $script:brandImage
    $brandMark.Cursor = [Windows.Forms.Cursors]::Hand
    $brandMark.AccessibleName = 'Visit sagvero.com'; $brandMark.AccessibleRole = 'Link'; $brandMark.TabStop = $true
    $brandMark.Add_Click({ Open-SagveroWebsite })
    $brandMark.Add_KeyDown({ param($sender,$eventArgs)
        if ($eventArgs.KeyCode -in @([Windows.Forms.Keys]::Enter,[Windows.Forms.Keys]::Space)) {
            Open-SagveroWebsite; $eventArgs.Handled = $true; $eventArgs.SuppressKeyPress = $true
        }
    })
    $form.Controls.Add($brandMark)
}
$title = Add-UiLabel $form 'USB Cell Link' 218 37 448 46 26
$title.Font = [Drawing.Font]::new('Georgia',26)
$title.ForeColor = [Drawing.Color]::FromArgb(230,195,154)
$subtitle = Add-UiLabel $form 'USB internet sharing' 221 89 430 24 10
$subtitle.ForeColor = [Drawing.Color]::FromArgb(163,173,181)
$divider = [Windows.Forms.Panel]::new(); $divider.Bounds = [Drawing.Rectangle]::new(32,144,656,1)
$divider.BackColor = [Drawing.Color]::FromArgb(45,55,63); $form.Controls.Add($divider)
$stepTitles = @('Start sharing','Plug in your phone','Connect')
$stepDetails = @('Open the phone app.','Use your USB cable.','Start your connection below.')
for ($i=0; $i -lt 3; $i++) {
    $x = 32 + $i * 223
    $number = Add-UiLabel $form ([string]($i+1)).PadLeft(2,'0') $x 172 32 24 11
    $number.ForeColor = [Drawing.Color]::FromArgb(230,195,154)
    $step = Add-UiLabel $form $stepTitles[$i] ($x+34) 172 185 24 10
    $step.Font = [Drawing.Font]::new('Segoe UI',10,[Drawing.FontStyle]::Bold)
    $detail = Add-UiLabel $form $stepDetails[$i] $x 205 214 26 9
    $detail.ForeColor = [Drawing.Color]::FromArgb(163,173,181)
}
$card = [Windows.Forms.Panel]::new(); $card.Bounds = [Drawing.Rectangle]::new(32,252,656,136)
$card.BackColor = [Drawing.Color]::FromArgb(20,29,37); $card.AutoScroll = $true
$card.AutoScrollMargin = [Drawing.Size]::new(0,12); $form.Controls.Add($card)
$cardHeading = Add-UiLabel $card 'CONNECTION' 20 16 612 20 9
$cardHeading.ForeColor = [Drawing.Color]::FromArgb(163,173,181)
$status = Add-UiLabel $card 'Ready to connect.' 20 46 612 78 11
$status.MaximumSize = [Drawing.Size]::new(612,0); $status.MinimumSize = [Drawing.Size]::new(612,78); $status.AutoSize = $true
$status.ForeColor = [Drawing.Color]::FromArgb(230,195,154)
$status.Add_TextChanged({ Write-InstalledLog 'STATUS' $status.Text })
$connect = Add-Button 'Connect' 32 412 320 'connect'
$connect.BackColor = [Drawing.Color]::FromArgb(230,195,154)
$connect.ForeColor = [Drawing.Color]::FromArgb(11,18,24)
$connect.Image = New-ButtonIcon 'connect' ([Drawing.Color]::FromArgb(11,18,24))
$connect.FlatAppearance.BorderSize = 0
$disconnect = Add-Button 'Disconnect' 368 412 320 'disconnect'
$disconnect.Enabled = $false
$installer = Add-Button 'Phone setup' 32 480 190 'phone'
$installer.Height = 42; $installer.Font = [Drawing.Font]::new('Segoe UI',9)
$installer.BackColor = $form.BackColor; $installer.FlatAppearance.BorderSize = 0
$credits = Add-UiLabel $form 'Created by Sagvero' 32 550 360 20 9
$credits.ForeColor = [Drawing.Color]::FromArgb(135,148,158)
$version = Add-UiLabel $form '0.6.9' 596 550 92 20 9
$version.TextAlign = 'TopRight'; $version.ForeColor = $credits.ForeColor

function Save-InstalledRelayRecord([int]$Port) {
    if ($Port -lt 1 -or $Port -gt 65535) { throw 'The verified relay port is invalid.' }
    New-Item -ItemType Directory -Path $script:stateDirectory -Force | Out-Null
    $pending = $script:adapterRecord + '.' + [Guid]::NewGuid().ToString('N') + '.tmp'
    try {
        $record = @{ Version=1; RelayPort=$Port; SocksPort=$script:socks.Port; OwnerPid=$PID; OwnerStartUtc=$script:ownerStart }
        [IO.File]::WriteAllText($pending,($record | ConvertTo-Json),[Text.UTF8Encoding]::new($false))
        if (Test-Path -LiteralPath $script:adapterRecord) { [IO.File]::Replace($pending,$script:adapterRecord,$null) }
        else { [IO.File]::Move($pending,$script:adapterRecord) }
        $script:recordPort = $Port
    } finally { if (Test-Path -LiteralPath $pending) { Remove-Item -LiteralPath $pending } }
}
function Remove-InstalledRelayRecord {
    if (-not $script:recordPort -or -not (Test-Path -LiteralPath $script:adapterRecord)) { return }
    $record = Get-Content -LiteralPath $script:adapterRecord -Raw | ConvertFrom-Json
    if ($record.OwnerPid -eq $PID -and $record.OwnerStartUtc -eq $script:ownerStart -and $record.RelayPort -eq $script:recordPort) {
        Remove-Item -LiteralPath $script:adapterRecord
    }
    $script:recordPort = 0
}
function Invoke-BrokerCommand([string]$Command) {
    $pipe = [IO.Pipes.NamedPipeClientStream]::new('.', 'SagveroUSBCellLink', [IO.Pipes.PipeDirection]::InOut, [IO.Pipes.PipeOptions]::Asynchronous, [Security.Principal.TokenImpersonationLevel]::Impersonation)
    try {
        try { $pipe.Connect(1500) }
        catch { throw 'The Sagvero connection service is unavailable. Run the updated Windows installer to install or repair it.' }
        $wire = [Text.Encoding]::UTF8.GetBytes($Command + "`n")
        $pipe.Write($wire,0,$wire.Length); $pipe.Flush()
        $deadline = [DateTime]::UtcNow.AddSeconds(4)
        $reply = [Collections.Generic.List[byte]]::new()
        $buffer = [byte[]]::new(512)
        while ($reply.Count -lt 4096) {
            $read = $pipe.BeginRead($buffer,0,$buffer.Length,$null,$null)
            # Do not dispose an async result's wait handle while pipe I/O is
            # pending: its completion can still signal that handle and crash
            # the host. Poll completion without creating a wait handle instead.
            while (-not $read.IsCompleted -and [DateTime]::UtcNow -lt $deadline) { [Threading.Thread]::Sleep(10) }
            if (-not $read.IsCompleted) { throw 'The Sagvero connection service did not respond. Try Connect again.' }
            $count = $pipe.EndRead($read)
            if ($count -eq 0) { throw 'The Sagvero connection service closed its response. Try Connect again.' }
            for ($i=0; $i -lt $count; $i++) {
                if ($buffer[$i] -eq 10) {
                    $response = [Text.Encoding]::UTF8.GetString($reply.ToArray()).TrimEnd([char]13)
                    if ($response.StartsWith('OK|')) { $response = $response.Substring(3) }
                    if ($response.StartsWith('ERROR|')) { throw $response.Substring(6) }
                    if ($response -eq 'BUSY') { throw 'Another connection is still using the Sagvero service. Wait a moment, then try Connect again.' }
                    if ($response -notin @('STARTING','ACTIVE','STOPPED','STOPPING')) { throw 'The Sagvero connection service returned an unexpected response.' }
                    return $response
                }
                $reply.Add($buffer[$i])
            }
        }
        throw 'The Sagvero connection service response was too large.'
    } finally { $pipe.Dispose() }
}
function Stop-InstalledRelay {
    $failures = [Collections.Generic.List[string]]::new()
    Write-InstalledBridgeSummary 'SESSION_END_SUMMARY'
    if ($script:brokerRequested) {
        try { [void](Invoke-BrokerCommand 'STOP') } catch { $failures.Add($_.Exception.GetBaseException().Message) }
        $script:brokerRequested = $false
    }
    try { Remove-InstalledRelayRecord } catch { $failures.Add($_.Exception.GetBaseException().Message) }
    foreach ($name in @('internetHealth','socks','bridge','phoneStream','client','identity','link')) {
        $resource = Get-Variable -Name $name -Scope Script -ValueOnly
        if ($resource) {
            try { $resource.Dispose() } catch { $failures.Add($_.Exception.GetBaseException().Message) }
            Set-Variable -Name $name -Scope Script -Value $null
        }
    }
    $connect.Enabled = $true; $disconnect.Enabled = $false
    $script:adapterReady = $false
    $script:healthRevision = -1L
    $status.ForeColor = [Drawing.Color]::FromArgb(230,195,154)

    if ($failures.Count) { Write-InstalledLog 'CLEANUP_ERROR' ($failures -join ' '); throw ($failures -join ' ') }
}
function Open-InstalledDebugInterface {
    $selected = $null; $lastFailure = ''
    try {
        foreach ($path in [UsbCellLink.DirectUsb]::FindPaths()) {
            if ([UsbCellLink.DirectUsb]::IsAccessoryPath($path)) { continue }
            $candidate = $null
            try {
                $candidate = [UsbCellLink.DirectUsb]::new($path,$true)
                if ($candidate.IsDebugInterface) {
                    if ($selected) { throw 'More than one phone interface is accessible. Connect only the Galaxy A16.' }
                    $selected = $candidate; $candidate = $null
                }
            } catch {
                if ($_.Exception.Message -like 'More than one*') { throw }
                $lastFailure = $_.Exception.GetBaseException().Message
            } finally { if ($candidate) { $candidate.Dispose() } }
        }
        if (-not $selected) { throw "The phone USB debugging interface could not be opened. Check the USB cable and debugging setting. $lastFailure" }
        return $selected
    } catch { if ($selected) { $selected.Dispose() }; throw }
}
$installer.Add_Click({
    try {
        $apk = (Resolve-Path -LiteralPath (Join-Path $project 'USB-Cell-Link-Internet.apk')).Path
        Start-Process explorer.exe -ArgumentList ('/select,"'+$apk+'"')
        [void][Windows.Forms.MessageBox]::Show("Install the selected phone app, then tap Start sharing.`r`n`r`nFirst connection: enable USB debugging in the phone's Developer options. Connect the cable, unlock your phone, and approve its authorization prompt. Then click Connect here.",'Phone setup','OK','Information')
    } catch { $status.Text = $_.Exception.GetBaseException().Message }
})
function Start-InstalledConnection {
    if ($script:busy -or $script:bridge -or $script:closing -or -not $script:wantConnection) { return }
    $script:busy = $true
    $connect.Enabled = $false
    try {
        $status.Text = 'Connecting to your phone. Approve the phone prompt if asked...'; $form.Refresh()
        $script:link = Open-InstalledDebugInterface
        $script:identity = [UsbCellLink.DebugIdentity]::new((Join-Path $script:stateDirectory 'temporary-debug-key.bin'))
        $script:client = [UsbCellLink.DebugClient]::new($script:link.OpenDebugStream(),$script:identity)
        $script:client.Connect(45000)
        Write-InstalledLog 'USB_AUTH_READY' 'Phone authorization completed.'
        try { $script:phoneStream = $script:client.Open('tcp:19871',15000) }
        catch { throw 'The installed phone app could not be reached. Open USB Cell Link Internet on the phone, tap Start sharing, and try Connect again.' }
        $script:bridge = [UsbCellLink.SharingBridge]::new($script:phoneStream,35)
        $status.Text = 'Waiting for your phone. Tap Start sharing in the phone app.'; $form.Refresh()
        if (-not $script:bridge.WaitForPhone(30000)) { throw 'The installed phone app did not answer. Open USB Cell Link Internet on the phone and tap Start sharing.' }
        Write-InstalledLog 'PHONE_APP_READY' 'Installed phone relay answered.'
        $status.Text = 'Checking internet access...'; $form.Refresh()
        [void][UsbCellLink.ConnectionProbe]::Check($script:bridge.Port,20000)
        Write-InstalledLog 'HTTPS_VERIFIED' 'HTTPS internet check passed through the phone.'
        $status.Text = 'Preparing your connection...'; $form.Refresh()
        $script:socks = [UsbCellLink.SocksGateway]::new($script:bridge.Port)
        try { $script:socks.VerifyUdp() }
        catch { throw "The phone app could not start its UDP relay. Install the matching Android update, restart sharing, and reconnect. $($_.Exception.GetBaseException().Message)" }
        Save-InstalledRelayRecord $script:bridge.Port
        Write-InstalledBridgeSummary 'SESSION_READY_SUMMARY'
        $connect.Enabled = $false; $disconnect.Enabled = $true
        $status.Text = 'Starting your connection...'; $form.Refresh()
        $script:adapterStartedUtc = [DateTime]::UtcNow
        $script:adapterReady = $false
        $script:brokerRequested = $true
        $ownerTicks = ([DateTime]$script:ownerStart).ToUniversalTime().Ticks
        $brokerState = Invoke-BrokerCommand ('START|'+$script:bridge.Port+'|'+$script:socks.Port+'|'+$PID+'|'+$ownerTicks)
        if ($brokerState -notin @('STARTING','ACTIVE')) { throw 'The Windows connection service is stopping. Wait a moment, then try Connect again.' }

    } catch {
        $failure = $_.Exception.GetBaseException().Message
        Write-InstalledLog 'CONNECT_ERROR' $failure
        Handle-InstalledConnectionFailure $failure
    } finally { $script:busy = $false }
}
function Stop-InstalledConnectionIntent {
    $script:wantConnection = $false
    $script:retryArmed = $false
    $script:retryAt = [DateTime]::MinValue
    $script:retryFailure = ''
    $script:retryDelaySeconds = 15
    $script:retryAttempts = 0
}
function Schedule-InstalledReconnect([string]$Failure) {
    if (-not $script:wantConnection -or -not $script:retryArmed -or $script:closing) { return $false }
    $delay = $script:retryDelaySeconds
    $script:retryAt = [DateTime]::UtcNow.AddSeconds($delay)
    $script:retryDelaySeconds = [Math]::Min(60, $delay * 2)
    $script:retryFailure = $Failure
    $connect.Enabled = $false; $disconnect.Enabled = $true
    $status.Text = 'Connection interrupted: '+$Failure+' Retrying in '+$delay+' seconds. Click Disconnect to stop retrying.'
    Write-InstalledLog 'RECONNECT_SCHEDULED' ('DelaySeconds='+$delay+'; '+$Failure)
    return $true
}
function Handle-InstalledConnectionFailure([string]$Failure) {
    if ([string]::IsNullOrWhiteSpace($Failure)) { $Failure = 'The phone connection ended.' }
    try { Stop-InstalledRelay } catch { $Failure += ' Cleanup: '+$_.Exception.GetBaseException().Message }
    if (-not (Schedule-InstalledReconnect $Failure)) {
        Stop-InstalledConnectionIntent
        $status.Text = $Failure
    }
}
function New-InstalledInternetHealthMonitor([int]$RelayPort) {
    return [UsbCellLink.InternetHealthMonitor]::new($RelayPort)
}
function Update-InstalledInternetHealth {
    if ($script:closing -or $script:busy -or -not $script:wantConnection -or -not $script:adapterReady -or -not $script:internetHealth -or -not $script:bridge -or -not $script:bridge.IsConnected -or $script:retryAt -ne [DateTime]::MinValue) { return }
    try {
        $snapshot = $script:internetHealth.GetSnapshot()
        if ([long]$snapshot.Revision -eq $script:healthRevision) { return }
        $script:healthRevision = [long]$snapshot.Revision
        $state = [string]$snapshot.State
        switch ($state) {
            'Online' {
                $status.Text = 'Connected. Keep this window open.'
                $status.ForeColor = [Drawing.Color]::FromArgb(245,241,234)
            }
            'Unavailable' {
                $status.Text = 'Phone connected - internet check failed. '+[string]$snapshot.LastError+' Checking again automatically.'
                $status.ForeColor = [Drawing.Color]::FromArgb(230,195,154)
            }
            default {
                $status.Text = 'Phone connected. Checking internet access...'
                $status.ForeColor = [Drawing.Color]::FromArgb(230,195,154)
            }
        }
        Write-InstalledLog 'INTERNET_HEALTH' ('State='+$state+'; Revision='+$script:healthRevision+'; '+[string]$snapshot.LastError)
    } catch {
        if ($script:healthRevision -ne -2L) {
            $script:healthRevision = -2L
            $status.Text = 'Phone connected. Internet check temporarily unavailable.'
            $status.ForeColor = [Drawing.Color]::FromArgb(230,195,154)
            Write-InstalledLog 'INTERNET_HEALTH' 'State=Checking; Internet check status is temporarily unavailable.'
        }
    }
}
function Set-InstalledConnectionActive {
    $script:adapterReady = $true
    $script:retryArmed = $true
    $script:retryAt = [DateTime]::MinValue
    $script:retryDelaySeconds = 15
    $script:retryFailure = ''
    if ($script:retryAttempts -gt 0) { Write-InstalledLog 'RECONNECT_RECOVERED' ('Attempts='+$script:retryAttempts) }
    $script:retryAttempts = 0
    $status.Text = 'Phone connected. Checking internet access...'
    $status.ForeColor = [Drawing.Color]::FromArgb(230,195,154)
    if (-not $script:internetHealth) {
        $script:healthRevision = -1L
        try { $script:internetHealth = New-InstalledInternetHealthMonitor $script:bridge.Port }
        catch {
            $status.Text = 'Phone connected. Internet check could not start.'
            Write-InstalledLog 'INTERNET_HEALTH' 'State=Checking; Internet check could not start.'
        }
    }
    Update-InstalledInternetHealth
}
function Invoke-InstalledReconnectTick {
    if ($script:closing -or $script:busy -or -not $script:wantConnection -or -not $script:retryArmed -or $script:retryAt -eq [DateTime]::MinValue) { return }
    $seconds = [Math]::Max(0,[int][Math]::Ceiling(($script:retryAt - [DateTime]::UtcNow).TotalSeconds))
    if ($seconds -gt 0) {
        $status.Text = 'Connection interrupted: '+$script:retryFailure+' Retrying in '+$seconds+' seconds. Click Disconnect to stop retrying.'
        return
    }
    $script:retryAt = [DateTime]::MinValue
    $script:retryAttempts++
    Write-InstalledLog 'RECONNECT_ATTEMPT' ('Attempt='+$script:retryAttempts)
    Start-InstalledConnection
}
$connect.Add_Click({
    if ($script:busy -or $script:bridge -or $script:closing) { return }
    Stop-InstalledConnectionIntent
    $script:wantConnection = $true
    Start-InstalledConnection
})
$disconnect.Add_Click({
    Stop-InstalledConnectionIntent
    try { Stop-InstalledRelay; $status.Text = 'Disconnected.' }
    catch { $status.Text = $_.Exception.GetBaseException().Message }
})
$timer = [Windows.Forms.Timer]::new(); $timer.Interval = 1000
function Invoke-InstalledConnectionTick {
    if ($script:closing -or $script:busy) { return }
    Invoke-InstalledReconnectTick
    if ($script:busy -or -not $script:bridge) { return }
    if ($script:bridge.IsConnected) {
        if ($script:brokerRequested) {
            try {
                $brokerState = Invoke-BrokerCommand 'STATUS'
                if ($brokerState -eq 'ACTIVE') {
                    if (-not $script:adapterReady) {
                        Set-InstalledConnectionActive
                    }
                } elseif ($brokerState -in @('STOPPED','STOPPING')) {
                    throw 'The Windows connection stopped. Click Connect to retry.'
                } elseif (([DateTime]::UtcNow - $script:adapterStartedUtc).TotalSeconds -gt 90) {
                    throw 'The Windows connection did not finish starting. Click Connect to retry.'
                }
            } catch {
                $failure = $_.Exception.GetBaseException().Message
                Handle-InstalledConnectionFailure $failure
                return
            }
        }
        Update-InstalledInternetHealth
        if (([DateTime]::UtcNow - $script:lastSummary).TotalSeconds -ge 30) { Write-InstalledBridgeSummary 'CONNECTION_SUMMARY' }
        return
    }
    $failure = $script:bridge.LastError
    Handle-InstalledConnectionFailure $failure
}
$timer.Add_Tick({ Invoke-InstalledConnectionTick })
$form.Add_FormClosing({ $script:closing = $true; Stop-InstalledConnectionIntent; $timer.Stop(); Write-InstalledLog 'UI_CLOSE' 'Installed frontend closing.'; try { Stop-InstalledRelay } catch { [Windows.Forms.MessageBox]::Show($_.Exception.GetBaseException().Message,'Connection cleanup') | Out-Null } })
[UsbCellLink.TaskbarIdentity]::SetWindowIdentity($form.Handle,(Join-Path $project 'USBCellLink.exe'))
try { $timer.Start(); [void]$form.ShowDialog() }
finally { $script:closing = $true; Stop-InstalledConnectionIntent; $timer.Dispose(); try { Stop-InstalledRelay } finally { $form.Dispose(); if ($script:brandImage) { $script:brandImage.Dispose() }; foreach ($buttonImage in $script:buttonImages) { $buttonImage.Dispose() }; $mutex.ReleaseMutex(); $mutex.Dispose() } }
