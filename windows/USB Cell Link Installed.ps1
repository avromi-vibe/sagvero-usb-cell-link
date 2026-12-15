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
$form.ClientSize = [Drawing.Size]::new(700,560)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'; $form.MaximizeBox = $false
$form.Font = [Drawing.Font]::new('Segoe UI',10)
$form.BackColor = [Drawing.Color]::FromArgb(11,18,24)
$form.ForeColor = [Drawing.Color]::FromArgb(245,241,234)
function Add-Label([string]$Text,[int]$Y,[int]$Height) {
    $item = [Windows.Forms.Label]::new(); $item.Text = $Text
    $item.Location = [Drawing.Point]::new(24,$Y); $item.Size = [Drawing.Size]::new(650,$Height)
    $form.Controls.Add($item); return $item
}
function Add-Button([string]$Text,[int]$X,[int]$Y,[int]$Width) {
    $item = [Windows.Forms.Button]::new(); $item.Text = $Text
    $item.Location = [Drawing.Point]::new($X,$Y); $item.Size = [Drawing.Size]::new($Width,44)
    $item.FlatStyle = 'Flat'; $item.BackColor = [Drawing.Color]::FromArgb(35,39,43); $item.ForeColor = [Drawing.Color]::White; $item.FlatAppearance.BorderSize = 0
    $form.Controls.Add($item); return $item
}
$script:brandImage = $null
$brandImagePath = Join-Path $project 'assets\sagvero-wordmark.png'
if (Test-Path -LiteralPath $brandImagePath) {
    $script:brandImage = [Drawing.Image]::FromFile($brandImagePath)
    $brandMark = [Windows.Forms.PictureBox]::new()
    $brandMark.Location = [Drawing.Point]::new(24,16); $brandMark.Size = [Drawing.Size]::new(180,120)
    $brandMark.SizeMode = 'Zoom'; $brandMark.Image = $script:brandImage
    $form.Controls.Add($brandMark)
}
$title = Add-Label 'USB Cell Link' 42 48
$title.Location = [Drawing.Point]::new(230,42); $title.Width = 446
$title.Font = [Drawing.Font]::new('Georgia',25,[Drawing.FontStyle]::Regular)
$title.ForeColor = [Drawing.Color]::FromArgb(230,195,154)
$summary = Add-Label 'Your phone. Your connection. One click to get online.' 94 48
$summary.Location = [Drawing.Point]::new(230,94); $summary.Width = 430
$instructions = Add-Label "1. Open USB Cell Link Internet on your phone and tap Start sharing.`r`n2. Connect the USB cable and enable USB debugging.`r`n3. Click Connect below to start your Windows connection.`r`n4. Approve the phone authorization prompt if asked." 161 112
$connect = Add-Button 'Connect' 24 296 320
$connect.BackColor = [Drawing.Color]::FromArgb(145,111,77)
$disconnect = Add-Button 'Disconnect' 360 296 316
$disconnect.Enabled = $false
$installer = Add-Button 'Get phone app' 24 357 210
$status = Add-Label 'Ready when you are. Connect starts the phone link and Windows adapter together.' 420 66
$status.ForeColor = [Drawing.Color]::FromArgb(230,195,154)
$status.Add_TextChanged({ Write-InstalledLog 'STATUS' $status.Text })
$note = Add-Label 'Created by Sagvero  |  USB Cell Link 0.6.7' 492 24
$note.Font = [Drawing.Font]::new('Segoe UI',9)
$permissionNote = Add-Label 'Windows connection service installed once. Connect without an admin prompt.' 522 24
$permissionNote.Font = [Drawing.Font]::new('Segoe UI',9)
if ($script:brandImage) { $brandMark.BringToFront() }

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
        $status.Text = 'Copy the selected APK to the phone and install it there. Then open USB Cell Link Internet and tap Start sharing.'
    } catch { $status.Text = $_.Exception.GetBaseException().Message }
})
function Start-InstalledConnection {
    if ($script:busy -or $script:bridge -or $script:closing -or -not $script:wantConnection) { return }
    $script:busy = $true
    $connect.Enabled = $false
    try {
        $status.Text = 'Opening the phone connection. Unlock the phone and approve its USB debugging prompt...'; $form.Refresh()
        $script:link = Open-InstalledDebugInterface
        $script:identity = [UsbCellLink.DebugIdentity]::new((Join-Path $script:stateDirectory 'temporary-debug-key.bin'))
        $script:client = [UsbCellLink.DebugClient]::new($script:link.OpenDebugStream(),$script:identity)
        $script:client.Connect(45000)
        Write-InstalledLog 'USB_AUTH_READY' 'Phone authorization completed.'
        try { $script:phoneStream = $script:client.Open('tcp:19871',15000) }
        catch { throw 'The installed phone app could not be reached. Open USB Cell Link Internet on the phone, tap Start sharing, and try Connect again.' }
        $script:bridge = [UsbCellLink.SharingBridge]::new($script:phoneStream,35)
        $status.Text = 'Waiting for the installed phone app. Open USB Cell Link Internet and tap Start sharing.'; $form.Refresh()
        if (-not $script:bridge.WaitForPhone(30000)) { throw 'The installed phone app did not answer. Open USB Cell Link Internet on the phone and tap Start sharing.' }
        Write-InstalledLog 'PHONE_APP_READY' 'Installed phone relay answered.'
        $status.Text = 'Checking HTTPS internet access through the phone...'; $form.Refresh()
        [void][UsbCellLink.ConnectionProbe]::Check($script:bridge.Port,20000)
        Write-InstalledLog 'HTTPS_VERIFIED' 'HTTPS internet check passed through the phone.'
        $status.Text = 'Checking UDP support in the phone app...'; $form.Refresh()
        $script:socks = [UsbCellLink.SocksGateway]::new($script:bridge.Port)
        try { $script:socks.VerifyUdp() }
        catch { throw "The phone app could not start its UDP relay. Install the matching Android update, restart sharing, and reconnect. $($_.Exception.GetBaseException().Message)" }
        Save-InstalledRelayRecord $script:bridge.Port
        Write-InstalledBridgeSummary 'SESSION_READY_SUMMARY'
        $connect.Enabled = $false; $disconnect.Enabled = $true
        $status.Text = 'Phone verified. Starting your Windows connection...'; $form.Refresh()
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
                $status.Text = 'Connected. IPv4 TCP, UDP and DNS are active. Keep this window open while using your phone connection.'
                $status.ForeColor = [Drawing.Color]::FromArgb(245,241,234)
            }
            'Unavailable' {
                $status.Text = 'USB connected - internet check failed. '+[string]$snapshot.LastError+' Checking again automatically.'
                $status.ForeColor = [Drawing.Color]::FromArgb(230,195,154)
            }
            default {
                $status.Text = 'USB connected. Checking internet access through your phone...'
                $status.ForeColor = [Drawing.Color]::FromArgb(230,195,154)
            }
        }
        Write-InstalledLog 'INTERNET_HEALTH' ('State='+$state+'; Revision='+$script:healthRevision+'; '+[string]$snapshot.LastError)
    } catch {
        if ($script:healthRevision -ne -2L) {
            $script:healthRevision = -2L
            $status.Text = 'USB connected. The internet check is temporarily unavailable.'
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
    $status.Text = 'USB connected. Checking internet access through your phone...'
    $status.ForeColor = [Drawing.Color]::FromArgb(230,195,154)
    if (-not $script:internetHealth) {
        $script:healthRevision = -1L
        try { $script:internetHealth = New-InstalledInternetHealthMonitor $script:bridge.Port }
        catch {
            $status.Text = 'USB connected. The internet check could not start.'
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
    try { Stop-InstalledRelay; $status.Text = 'Disconnected. Your phone link and Windows connection have been stopped.' }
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
finally { $script:closing = $true; Stop-InstalledConnectionIntent; $timer.Dispose(); try { Stop-InstalledRelay } finally { $form.Dispose(); if ($script:brandImage) { $script:brandImage.Dispose() }; $mutex.ReleaseMutex(); $mutex.Dispose() } }
