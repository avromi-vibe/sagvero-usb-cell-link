$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$gui = Join-Path $PSScriptRoot '..\windows\USB Cell Link Installed.ps1'
$tokens=$null; $parseErrors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Resolve-Path $gui),[ref]$tokens,[ref]$parseErrors)
if($parseErrors.Count){throw 'GUI parse failed.'}
$names=@('Start-InstalledConnection','Stop-InstalledConnectionIntent','Schedule-InstalledReconnect','Handle-InstalledConnectionFailure','Set-InstalledConnectionActive','Invoke-InstalledReconnectTick','Invoke-InstalledConnectionTick','Stop-InstalledRelay','Update-InstalledInternetHealth')
foreach($name in $names){
 $node=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
 if(-not $node){throw ('Missing '+$name)}
 . ([ScriptBlock]::Create($node.Extent.Text))
}
$realStart=(Get-Item Function:Start-InstalledConnection).ScriptBlock
$realStop=(Get-Item Function:Stop-InstalledRelay).ScriptBlock
$connect=[pscustomobject]@{Enabled=$true}; $disconnect=[pscustomobject]@{Enabled=$false}; $status=[pscustomobject]@{Text='';ForeColor=$null}
$script:logs=[Collections.Generic.List[string]]::new()
function Write-InstalledLog($Stage,$Message){$script:logs.Add($Stage+' '+$Message)}
function Write-InstalledBridgeSummary($Stage){}
function Assert($condition,$message){if(-not $condition){throw $message}}
function Reset-State {
 $script:wantConnection=$true;$script:retryArmed=$false;$script:closing=$false;$script:busy=$false
 $script:retryAt=[DateTime]::MinValue;$script:retryDelaySeconds=15;$script:retryFailure='';$script:retryAttempts=0
 $script:bridge=$null;$script:adapterReady=$false;$script:brokerRequested=$false;$script:startCalls=0;$script:stopCalls=0
 $script:recordRemoved=$false;$script:recordPort=0;$script:internetHealth=$null;$script:healthRevision=-1L
}
function Stop-InstalledRelay {$script:stopCalls++;$script:bridge=$null;$script:adapterReady=$false;$connect.Enabled=$true;$disconnect.Enabled=$false}
function Start-InstalledConnection {$script:startCalls++}
function New-InstalledInternetHealthMonitor($RelayPort){return [pscustomobject]@{}}
Reset-State
Handle-InstalledConnectionFailure 'initial configuration failure'
Assert ($script:retryAt -eq [DateTime]::MinValue -and -not $script:wantConnection) 'Initial setup failure should not arm endless retries.'
Reset-State
Set-InstalledConnectionActive
Assert $script:retryArmed 'Only an active adapter should arm automatic recovery.'
Handle-InstalledConnectionFailure 'USB acknowledgement timed out.'
Assert ($script:stopCalls -eq 1 -and $script:retryAt -gt [DateTime]::UtcNow) 'Drop should clean up and schedule future recovery.'
Assert ($status.Text.Contains('USB acknowledgement timed out.') -and $status.Text.Contains('15 seconds')) 'Status must retain original cause and delay.'
Assert ($disconnect.Enabled -and -not $connect.Enabled) 'Disconnect must remain available while retrying.'
Invoke-InstalledReconnectTick
Assert ($script:startCalls -eq 0) 'Retry must not run before due time.'
$script:retryAt=[DateTime]::UtcNow.AddSeconds(-1)
Invoke-InstalledReconnectTick
Assert ($script:startCalls -eq 1 -and $script:retryAt -eq [DateTime]::MinValue) 'Due retry should run once.'
Invoke-InstalledReconnectTick
Assert ($script:startCalls -eq 1) 'Due retry should not repeat before a new failure schedules it.'
foreach($delay in @(30,60,60)){
 Handle-InstalledConnectionFailure 'service still stopping'
 Assert ($status.Text.Contains("$delay seconds")) 'Backoff must grow to, and remain capped at, 60 seconds.'
}
Set-InstalledConnectionActive
Assert ($script:retryAt -eq [DateTime]::MinValue -and $script:retryDelaySeconds -eq 15 -and $script:retryAttempts -eq 0) 'Successful recovery must clear pending attempt/backoff.'
Assert (@($script:logs | Where-Object {$_ -like 'RECONNECT_RECOVERED*'}).Count -gt 0) 'Recovery must be logged.'
# Execute the real button and close event handlers, with harmless UI/cleanup mocks.
$disconnectEvent=$ast.Find({param($n) $n -is [Management.Automation.Language.InvokeMemberExpressionAst] -and $n.Expression.Extent.Text -eq '$disconnect' -and $n.Member.Value -eq 'Add_Click'},$true)
$closeEvent=$ast.Find({param($n) $n -is [Management.Automation.Language.InvokeMemberExpressionAst] -and $n.Expression.Extent.Text -eq '$form' -and $n.Member.Value -eq 'Add_FormClosing'},$true)
Handle-InstalledConnectionFailure 'another drop'
. ($disconnectEvent.Arguments[0].ScriptBlock.GetScriptBlock())
$script:retryAt=[DateTime]::UtcNow.AddSeconds(-1);Invoke-InstalledReconnectTick
Assert (-not $script:wantConnection -and -not $script:retryArmed -and $script:startCalls -eq 1) 'Manual Disconnect must prevent all further retry attempts.'
Reset-State;Set-InstalledConnectionActive;Handle-InstalledConnectionFailure 'drop before close'
$timer=[pscustomobject]@{};$timer | Add-Member ScriptMethod Stop {}
. ($closeEvent.Arguments[0].ScriptBlock.GetScriptBlock())
$script:retryAt=[DateTime]::UtcNow.AddSeconds(-1);Invoke-InstalledReconnectTick
Assert ($script:closing -and -not $script:wantConnection -and $script:startCalls -eq 0) 'Closing must disable retries before cleanup.'
# Verify real start failures use recovery only after previous success.
Set-Item Function:Start-InstalledConnection $realStart
function Open-InstalledDebugInterface {throw 'USB temporarily unavailable'}
$form=[pscustomobject]@{};$form | Add-Member ScriptMethod Refresh {}
Reset-State;Start-InstalledConnection
Assert (-not $script:retryArmed -and $script:retryAt -eq [DateTime]::MinValue -and -not $script:busy) 'First Connect failure must stop safely.'
Reset-State;$script:retryArmed=$true;Start-InstalledConnection
Assert ($script:retryAt -gt [DateTime]::UtcNow -and -not $script:busy) 'An armed failed retry must schedule another attempt.'
# STATUS failures (including broker BUSY/STOPPING) follow the same armed recovery path.
foreach($brokerFailure in @('The Windows connection stopped.','Another connection is still using the Sagvero service.')) {
 Reset-State;$script:retryArmed=$true;$script:brokerRequested=$true
 $script:bridge=[pscustomobject]@{IsConnected=$true}
 $script:fakeBrokerError=$brokerFailure
 function Invoke-BrokerCommand($command){throw $script:fakeBrokerError}
 Invoke-InstalledConnectionTick
 Assert ($script:retryAt -gt [DateTime]::UtcNow -and $status.Text.Contains($brokerFailure)) 'A broker failure after a working connection must preserve its reason and schedule recovery.'
}
# Cleanup must still dispose every resource and remove its record if STOP fails.
Set-Item Function:Stop-InstalledRelay $realStop
function Invoke-BrokerCommand($command){throw 'service stopping'}
function Remove-InstalledRelayRecord {$script:recordRemoved=$true}
Reset-State;$script:brokerRequested=$true;$script:disposed=[Collections.Generic.List[string]]::new()
foreach($name in @('internetHealth','socks','bridge','phoneStream','client','identity','link')){
 $r=[pscustomobject]@{Name=$name};$r | Add-Member ScriptMethod Dispose {$script:disposed.Add($this.Name)}
 Set-Variable -Name $name -Scope Script -Value $r
}
$failed=$false;try{Stop-InstalledRelay}catch{$failed=$true}
Assert ($failed -and $script:recordRemoved -and $script:disposed.Count -eq 7) 'STOP failure must not skip record removal or any resource disposal.'
'PASS: initial failure, due retry, backoff, original error, successful recovery, manual disconnect, close cancellation and cleanup under STOP failure.'
