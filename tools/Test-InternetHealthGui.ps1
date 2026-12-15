$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Drawing
$source=Join-Path $PSScriptRoot '..\windows\USB Cell Link Installed.ps1'
$t=$null;$e=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Resolve-Path $source),[ref]$t,[ref]$e)
if($e.Count){throw 'GUI parse failed.'}
foreach($name in @('Set-InstalledConnectionActive','Update-InstalledInternetHealth','Stop-InstalledRelay')){
 $fn=$ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
 . ([ScriptBlock]::Create($fn.Extent.Text))
}
function Assert($condition,$reason){if(-not $condition){throw $reason}}
$status=[pscustomobject]@{Text='';ForeColor=$null};$connect=[pscustomobject]@{Enabled=$false};$disconnect=[pscustomobject]@{Enabled=$true}
$script:logs=[Collections.Generic.List[string]]::new();$script:disposed=[Collections.Generic.List[string]]::new()
$script:factoryCalls=0;$script:stopCalls=0;$script:removed=$false
function Write-InstalledLog($stage,$message){$script:logs.Add($stage+' '+$message)}
function Write-InstalledBridgeSummary($stage){}
function Invoke-BrokerCommand($command){$script:stopCalls++;return 'STOPPED'}
function Remove-InstalledRelayRecord {$script:removed=$true}
function New-InstalledInternetHealthMonitor($RelayPort){
 $script:factoryCalls++
 $monitor=[pscustomobject]@{Name='internetHealth'}
 $monitor | Add-Member ScriptMethod GetSnapshot {return $script:snapshot}
 $monitor | Add-Member ScriptMethod Dispose {$script:disposed.Add($this.Name)}
 return $monitor
}
$script:bridge=[pscustomobject]@{Port=12345;IsConnected=$true;Name='bridge'}
$script:bridge | Add-Member ScriptMethod Dispose {$script:disposed.Add($this.Name)}
$script:socks=[pscustomobject]@{Name='socks'};$script:socks | Add-Member ScriptMethod Dispose {$script:disposed.Add($this.Name)}
$script:phoneStream=$null;$script:client=$null;$script:identity=$null;$script:link=$null
$script:wantConnection=$true;$script:busy=$false;$script:closing=$false;$script:adapterReady=$false;$script:brokerRequested=$true
$script:retryAt=[DateTime]::MinValue;$script:retryArmed=$false;$script:retryAttempts=0;$script:internetHealth=$null;$script:healthRevision=-1L
$script:snapshot=[pscustomobject]@{State='Checking';LastError='';Revision=0L}
Set-InstalledConnectionActive
Assert ($script:factoryCalls -eq 1 -and $status.Text.Contains('Checking internet')) 'Active adapter must create one monitor and show Checking.'
Update-InstalledInternetHealth
Assert ($script:factoryCalls -eq 1 -and $script:logs.Count -eq 1) 'Unchanged revision must not create another monitor or repeat logs.'
$script:snapshot=[pscustomobject]@{State='Unavailable';LastError='The phone could not resolve the destination.';Revision=1L}
Update-InstalledInternetHealth
Assert ($status.Text.Contains('internet check failed') -and $status.Text.Contains('Checking again automatically')) 'Failed check must show distinct truthful USB connected status.'
Assert ($script:stopCalls -eq 0 -and $script:bridge.IsConnected -and $script:retryAt -eq [DateTime]::MinValue) 'A failed check must not disconnect or schedule retries.'
$last=$status.Text;Update-InstalledInternetHealth
Assert ($script:logs.Count -eq 2 -and $status.Text -eq $last) 'Failed snapshot revision must be rendered/logged only once.'
$script:snapshot=[pscustomobject]@{State='Online';LastError='';Revision=2L}
Update-InstalledInternetHealth
Assert ($status.Text.StartsWith('Connected. IPv4') -and $script:logs.Count -eq 3 -and $status.ForeColor.ToArgb() -eq [Drawing.Color]::FromArgb(245,241,234).ToArgb()) 'Recovery must restore standard connected label.'
$script:adapterReady=$false;$status.Text='Starting connection...';$script:snapshot.Revision=3L
Update-InstalledInternetHealth
Assert ($status.Text -eq 'Starting connection...') 'Health must not overwrite startup status.'
$script:adapterReady=$true;$script:retryAt=[DateTime]::UtcNow.AddSeconds(15);$status.Text='Connection interrupted. Retrying...'
Update-InstalledInternetHealth
Assert ($status.Text -eq 'Connection interrupted. Retrying...') 'Health must not overwrite retry errors.'
$script:retryAt=[DateTime]::MinValue;$script:closing=$true;$status.Text='Stopping connection...'
Update-InstalledInternetHealth
Assert ($status.Text -eq 'Stopping connection...') 'Health must not overwrite stopping status.'
$script:closing=$false;Stop-InstalledRelay
Assert ($script:disposed.Count -eq 3 -and $script:disposed[0] -eq 'internetHealth' -and $script:disposed[1] -eq 'socks' -and $script:disposed[2] -eq 'bridge') 'Monitor must stop before SOCKS/bridge disposal.'
Assert ($script:internetHealth -eq $null -and $script:healthRevision -eq -1 -and -not $script:adapterReady -and $script:removed) 'Stop must clear monitor and its revision/session state.'
# A new active relay receives exactly one new monitor and fresh Checking state.
$script:bridge=[pscustomobject]@{Port=23456;IsConnected=$true};$script:wantConnection=$true
$script:snapshot=[pscustomobject]@{State='Checking';LastError='';Revision=0L}
Set-InstalledConnectionActive
Assert ($script:factoryCalls -eq 2 -and $status.Text.Contains('Checking internet')) 'Reconnect must create fresh bounded monitor lifetime.'
Set-InstalledConnectionActive
Assert ($script:factoryCalls -eq 2) 'Repeated active notification must not duplicate monitor.'
'PASS: Checking, failed/restored check, revision deduplication, no network teardown, startup/retry/stop guards and one monitor per active session.'
