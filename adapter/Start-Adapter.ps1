param(
    [Parameter(Mandatory=$true)][ValidateRange(1,65535)][int]$RelayPort,
    [Parameter(Mandatory=$true)][ValidateRange(1,65535)][int]$SocksPort,
    [Parameter(Mandatory=$true)][string]$RelayRecord,
    [string]$BinaryDirectory,
    [string]$StartupLogPath,
    [string]$StateDirectory
)
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrEmpty($StartupLogPath)) { $StartupLogPath = Join-Path $env:LOCALAPPDATA 'USBCellLink\adapter-startup.log' }
$script:startupStage = 'SUPERVISOR_BEGIN'
function Write-AdapterStartupLog([string] $Stage, [string] $Message) {
    try {
        $line = ([string]$Message).Replace("`r",' ').Replace("`n",' | ')
        if ($line.Length -gt 4096) { $line = $line.Substring(0,4096) }
        $entry = '{0} [{1}] {2}{3}' -f [DateTimeOffset]::Now.ToString('o'),$Stage,$line,[Environment]::NewLine
        $encoding = [Text.UTF8Encoding]::new($false)
        New-Item -ItemType Directory -Path (Split-Path $StartupLogPath -Parent) -Force | Out-Null
        if ((Test-Path -LiteralPath $StartupLogPath) -and ((Get-Item -LiteralPath $StartupLogPath).Length + $encoding.GetByteCount($entry) -gt 262144)) { [IO.File]::WriteAllText($StartupLogPath,'',$encoding) }
        [IO.File]::AppendAllText($StartupLogPath,$entry,$encoding)
    } catch { }
}
function Set-AdapterStartupStage([string] $Stage) { $script:startupStage = $Stage; Write-AdapterStartupLog $Stage 'Beginning stage.' }
try {
Set-AdapterStartupStage 'SUPERVISOR_BEGIN'
if ([string]::IsNullOrEmpty($BinaryDirectory)) { $BinaryDirectory = Join-Path $PSScriptRoot 'bin' }
$recordHash = (Get-FileHash -LiteralPath $RelayRecord -Algorithm SHA256).Hash
function Assert-RelayOwner {
    if ((Get-FileHash -LiteralPath $RelayRecord -Algorithm SHA256).Hash -ne $recordHash) { throw 'The phone relay session changed; restart the adapter.' }
    $record = Get-Content -LiteralPath $RelayRecord -Raw | ConvertFrom-Json
    if ($record.Version -ne 1 -or [int]$record.RelayPort -ne $RelayPort -or [int]$record.SocksPort -ne $SocksPort -or [int]$record.OwnerPid -le 0) { throw 'The adapter relay record is invalid.' }
    $owner = [Diagnostics.Process]::GetProcessById([int]$record.OwnerPid)
    try { if ($owner.HasExited -or $owner.StartTime.ToUniversalTime().Ticks -ne ([DateTime]$record.OwnerStartUtc).ToUniversalTime().Ticks) { throw 'The phone relay process ended.' } }
    finally { $owner.Dispose() }
}
Assert-RelayOwner
Set-AdapterStartupStage 'ARCHITECTURE_AND_ADMIN_CHECK'
if (-not [Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'This staged candidate requires 64-bit Windows on AMD64.' }
$principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Start this adapter candidate from an administrator PowerShell window.' }
$bin = (Resolve-Path -LiteralPath $BinaryDirectory).Path
Set-AdapterStartupStage 'BINARY_HASH_CHECK'
$manifest = Get-Content -LiteralPath (Join-Path $bin 'verified-assets.json') -Raw | ConvertFrom-Json
foreach ($file in @('tun2socks.exe','wintun.dll')) {
    $path = Join-Path $bin $file
    $expected = $manifest.Files.PSObject.Properties[$file].Value
    if (-not $expected -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $expected) { throw "Binary verification failed: $file" }
}
Set-AdapterStartupStage 'DRIVER_SIGNATURE_CHECK'
if ((Get-AuthenticodeSignature -LiteralPath (Join-Path $bin 'wintun.dll')).Status -ne 'Valid') { throw 'The official Wintun DLL signature did not validate.' }
Set-AdapterStartupStage 'SOURCE_COMPILE'
Add-Type -Path (Join-Path $PSScriptRoot 'DnsRelay.cs')
Add-Type -Path (Join-Path $PSScriptRoot 'JobGuard.cs')
if ([string]::IsNullOrEmpty($StateDirectory)) { $StateDirectory = Join-Path $env:LOCALAPPDATA 'USBCellLink\adapter' }
New-Item -ItemType Directory -Path $stateDirectory -Force | Out-Null
$name = 'USBCellLink-' + [Guid]::NewGuid().ToString('N').Substring(0,8)
$journalPath = Join-Path $stateDirectory ($name + '.json')
$supervisorMutex = [Threading.Mutex]::new($false,'Local\USBCellLinkAdapterSupervisor')
Set-AdapterStartupStage 'SUPERVISOR_MUTEX'
$mutexOwned = $false
try { $mutexOwned = $supervisorMutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $mutexOwned = $true }
if (-not $mutexOwned) { $supervisorMutex.Dispose(); throw 'A USB Cell Link adapter is already running.' }
$process = $null; $adapter = $null; $dns = $null; $journal = $null; $job = $null
$address = '198.18.0.2'
$prefixes = @('0.0.0.0/0','0.0.0.0/1','128.0.0.0/1')
function Assert-Relay {
    Assert-RelayOwner
    $current = Get-Content -LiteralPath $RelayRecord -Raw | ConvertFrom-Json
    # Connecting here competes with browser traffic for admission and can time
    # out while the relay is healthy but busy. Inspect its owned listeners.
    for ($attempt=0; $attempt -lt 3; $attempt++) {
        Assert-RelayOwner
        try {
            $listeners = @(Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object {
                $_.OwningProcess -eq [int]$current.OwnerPid -and $_.LocalAddress -eq '127.0.0.1'
            })
            $ports = @($listeners | Select-Object -ExpandProperty LocalPort)
            if ($ports -contains $RelayPort -and $ports -contains $SocksPort) { return }
        } catch { }
        if ($attempt -lt 2) { Start-Sleep -Milliseconds 250 }
    }
    throw 'The phone app no longer owns its required relay listeners, or Windows could not inspect them. Reconnect USB Cell Link.'
}
function Write-Journal { $journal | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $journalPath -Encoding UTF8 }
try {
    Set-AdapterStartupStage 'RELAY_AND_ADDRESS_CHECK'
    Assert-Relay
    if (Get-NetIPAddress -AddressFamily IPv4 -IPAddress $address -ErrorAction SilentlyContinue) { throw 'The adapter candidate address is already in use; nothing was changed.' }
    $job = [UsbCellLink.JobGuard]::new()
    Set-AdapterStartupStage 'ENGINE_START'
    # Explicit user invocation is the activation boundary. No setup runs at import.
    $process = Start-Process -FilePath (Join-Path $bin 'tun2socks.exe') -WorkingDirectory $bin -WindowStyle Hidden -PassThru -ArgumentList @('-device',"tun://$name",'-proxy',"socks5://127.0.0.1:$SocksPort",'-mtu','1500','-loglevel','info') -RedirectStandardOutput (Join-Path $stateDirectory ($name+'.out.log')) -RedirectStandardError (Join-Path $stateDirectory ($name+'.error.log'))
    # The kernel closes this unnamed, non-inheritable job when the supervisor
    # exits, including abrupt console termination. Attach before configuring IP.
    try { $job.Attach($process) }
    catch { if (-not $process.HasExited) { $process.Kill() }; throw }
    $deadline = [DateTime]::UtcNow.AddSeconds(15)
    do {
        if ($process.HasExited) { throw 'The adapter engine exited before creating its network interface.' }
        $adapter = Get-NetAdapter -Name $name -ErrorAction SilentlyContinue
        if (-not $adapter) { Start-Sleep -Milliseconds 200 }
    } while (-not $adapter -and [DateTime]::UtcNow -lt $deadline)
    if (-not $adapter) { throw 'The network adapter was not created in time.' }
    Set-AdapterStartupStage 'ADAPTER_CREATED'
    $journal = @{ Name=$name; InterfaceGuid=[string]$adapter.InterfaceGuid; InterfaceIndex=[int]$adapter.ifIndex; Address=$address; Prefixes=$prefixes; ProcessId=$process.Id; ProcessStartUtc=$process.StartTime.ToUniversalTime().ToString('o'); Executable=(Join-Path $bin 'tun2socks.exe') }
    Write-Journal
    Assert-RelayOwner
    Set-AdapterStartupStage 'IP_CONFIGURATION'
    New-NetIPAddress -InterfaceIndex $adapter.ifIndex -IPAddress $address -PrefixLength 30 -AddressFamily IPv4 -PolicyStore ActiveStore | Out-Null
    $addressDeadline = [DateTime]::UtcNow.AddSeconds(5)
    do {
        $assigned = Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -IPAddress $address -ErrorAction SilentlyContinue
        if ($assigned.AddressState -eq 'Preferred') { break }
        if ($assigned.AddressState -eq 'Duplicate') { throw 'The candidate adapter address failed duplicate-address detection.' }
        Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $addressDeadline)
    if ($assigned.AddressState -ne 'Preferred') { throw 'The candidate adapter address did not become usable.' }
    Set-NetIPInterface -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -AutomaticMetric Disabled -InterfaceMetric 5 -PolicyStore ActiveStore
    $dns = [UsbCellLink.DnsRelay]::new($address,$RelayPort)
    Set-AdapterStartupStage 'DNS_AND_ROUTES'
    Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ServerAddresses $address
    foreach ($prefix in $prefixes) {
        $nextHop = if ($prefix -eq '0.0.0.0/0') { '198.18.0.1' } else { '0.0.0.0' }
        New-NetRoute -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -DestinationPrefix $prefix -NextHop $nextHop -RouteMetric 1 -PolicyStore ActiveStore | Out-Null
    }
    Write-Output "IPv4 TCP + UDP + DNS adapter active: $name. Press Ctrl+C to stop. Existing IPv6 settings are untouched."
    Set-AdapterStartupStage 'ADAPTER_ACTIVE'
    while (-not $process.HasExited) { Assert-Relay; Start-Sleep -Seconds 2 }
    throw 'The adapter engine stopped.'
} finally {
    $cleanupErrors = [Collections.Generic.List[string]]::new()
    if ($adapter) {
        $current = Get-NetAdapter -Name $name -ErrorAction SilentlyContinue
        if ($current -and [string]$current.InterfaceGuid -eq [string]$adapter.InterfaceGuid) {
            foreach ($prefix in $prefixes) {
                try {
                    $nextHop = if ($prefix -eq '0.0.0.0/0') { '198.18.0.1' } else { '0.0.0.0' }
                    Get-NetRoute -InterfaceIndex $adapter.ifIndex -DestinationPrefix $prefix -PolicyStore ActiveStore -ErrorAction SilentlyContinue | Where-Object NextHop -eq $nextHop | Remove-NetRoute -Confirm:$false -ErrorAction Stop
                } catch { $cleanupErrors.Add($_.Exception.Message) }
            }
            try { Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ResetServerAddresses } catch { $cleanupErrors.Add($_.Exception.Message) }
            try { Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -IPAddress $address -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false -ErrorAction Stop } catch { $cleanupErrors.Add($_.Exception.Message) }
        }
    }
    if ($dns) { try { $dns.Dispose() } catch { $cleanupErrors.Add($_.Exception.Message) } }
    if ($process -and -not $process.HasExited) { try { $process.Kill(); $process.WaitForExit(5000) | Out-Null } catch { $cleanupErrors.Add($_.Exception.Message) } }
    if ($job) { $job.Dispose() }
    if ($mutexOwned) { $supervisorMutex.ReleaseMutex(); $supervisorMutex.Dispose() }
    if ($cleanupErrors.Count -eq 0 -and $journal -and (Test-Path -LiteralPath $journalPath)) { Remove-Item -LiteralPath $journalPath }
    if ($cleanupErrors.Count) { Write-Warning ('Adapter cleanup needs attention; journal preserved: '+$journalPath+'. '+($cleanupErrors -join ' ')) }
}
} catch {
    $message = $_.Exception.GetBaseException().Message
    Write-AdapterStartupLog 'SUPERVISOR_ERROR' ('Stage=' + $script:startupStage + '; Line=' + $_.InvocationInfo.ScriptLineNumber + '; ' + $message)
    Write-Host ('Adapter startup/session failed: ' + $message) -ForegroundColor Red
    Write-Host ('Diagnostics: ' + $StartupLogPath)
    # A terminating error reports a failure exit code for scripted invocation.
    # The launcher's -NoExit keeps its interactive administrator console open.
    throw
}
