$ErrorActionPreference = 'Stop'
foreach ($name in @('Launch-Adapter.ps1','Start-Adapter.ps1','Stage-Assets.ps1')) {
    $errors = $null
    [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot $name),[ref]$null,[ref]$errors)
    if ($errors.Count) { throw ($errors | Out-String) }
}
Add-Type -Path (Join-Path $PSScriptRoot 'DnsRelay.cs')
Add-Type -Path (Join-Path $PSScriptRoot 'JobGuard.cs')
Write-Output 'PASS adapter scripts parse and DNS relay compiles; no adapter, download or network changes were invoked.'
