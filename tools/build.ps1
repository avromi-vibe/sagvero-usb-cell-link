param(
    [switch]$DirectUsbCheck,
    [switch]$InternetSharing,
    [string]$SdkPath,
    [string]$JavaHome = $env:JAVA_HOME,
    [string]$SigningKey,
    [string]$SigningAlias = 'usbcell'
)
$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot -Parent
$workspace = $project
if (-not $DirectUsbCheck) { $InternetSharing = $true }
if (-not $SdkPath) { $SdkPath = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { Join-Path $workspace 'work\android-sdk' } }
$sdk = [IO.Path]::GetFullPath($SdkPath)
if ($DirectUsbCheck -and $InternetSharing) { throw 'Choose one Android app to build.' }
$build = Join-Path $workspace $(if ($InternetSharing) { 'work\usb-cell-internet-build' } elseif ($DirectUsbCheck) { 'work\usb-cell-direct-build' } else { 'work\usb-cell-build' })
$sourceRoot = if ($InternetSharing) { "$project\direct-usb\sharing-android" } elseif ($DirectUsbCheck) { "$project\direct-usb\android" } else { "$project\android" }
$apk = if ($InternetSharing) { "$project\USB-Cell-Link-Internet.apk" } elseif ($DirectUsbCheck) { "$project\USB-Cell-Link-USB-Check.apk" } else { "$project\USB-Cell-Link.apk" }
$version = if ($InternetSharing) { '0.6.0' } elseif ($DirectUsbCheck) { '0.2.0-usb-check' } else { '0.1.0' }
$versionCode = if ($InternetSharing) { '6' } else { '1' }
$tools = Join-Path $sdk 'build-tools\35.0.0'
if (-not $JavaHome) { $javac = Get-Command javac.exe -ErrorAction SilentlyContinue; if ($javac) { $JavaHome = Split-Path (Split-Path $javac.Source -Parent) -Parent } }
if (-not $JavaHome -or -not (Test-Path (Join-Path $JavaHome 'bin\javac.exe'))) { throw 'Set JAVA_HOME or pass -JavaHome pointing to JDK 17 or later.' }
$java = Join-Path $JavaHome 'bin'
$env:JAVA_HOME = Split-Path $java -Parent
$env:Path = "$java;$env:Path"
$platform = Join-Path $sdk 'platforms\android-35\android.jar'
if (-not (Test-Path -LiteralPath $platform)) { throw 'Run tools/get_android_tools.py first.' }
# Each build gets fresh compiler output, while the private signing key stays local.
$compile = Join-Path $build ([Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path "$compile\classes", "$compile\dex" | Out-Null
function Run([string] $Exe, [string[]] $Arguments) {
    & $Exe @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Exe failed with exit code $LASTEXITCODE" }
}
$sources = @(Get-ChildItem -LiteralPath "$sourceRoot\src" -Recurse -Filter '*.java' | ForEach-Object FullName)
if ($InternetSharing) { $sources += @("$project\android\src\app\usbcell\link\ProxyServer.java", "$project\android\src\app\usbcell\link\DatagramTunnel.java", "$project\temporary\android\src\app\usbcell\link\temporary\AddressRacer.java") }
Run "$java\javac.exe" (@('-encoding', 'UTF-8', '--release', '8', '-classpath', $platform, '-d', "$compile\classes") + $sources)
Run "$java\jar.exe" @('cf', "$compile\classes.jar", '-C', "$compile\classes", '.')
Run "$tools\d8.bat" @('--min-api', '26', '--lib', $platform, '--output', "$compile\dex", "$compile\classes.jar")
$linkArguments = @('link', '-o', "$compile\unsigned.apk", '--manifest', "$sourceRoot\AndroidManifest.xml", '-I', $platform, '--version-code', $versionCode, '--version-name', $version)
if (Test-Path -LiteralPath "$sourceRoot\res") {
    Run "$tools\aapt2.exe" @('compile', '--dir', "$sourceRoot\res", '-o', "$compile\resources.zip")
    $linkArguments += "$compile\resources.zip"
}
Run "$tools\aapt2.exe" $linkArguments
Copy-Item -LiteralPath "$compile\dex\classes.dex" -Destination "$compile\classes.dex" -Force
Push-Location $compile
try { Run "$java\jar.exe" @('uf', "$compile\unsigned.apk", 'classes.dex') } finally { Pop-Location }
Run "$tools\zipalign.exe" @('-f', '-p', '4', "$compile\unsigned.apk", "$compile\aligned.apk")
$key = if ($SigningKey) { [IO.Path]::GetFullPath($SigningKey) } else { "$build\development-signing.p12" }
if ($SigningKey -and -not (Test-Path -LiteralPath $key)) { throw 'The specified signing key does not exist.' }
# Never copy a release key into the repository. An external key requires an environment password.
if ($SigningKey -and -not $env:USB_CELL_LINK_KEYSTORE_PASSWORD) { throw 'Set USB_CELL_LINK_KEYSTORE_PASSWORD for the external signing key.' }
$generatedDevelopmentKey = -not $SigningKey
$previousPassword = $env:USB_CELL_LINK_KEYSTORE_PASSWORD
if ($generatedDevelopmentKey) { $env:USB_CELL_LINK_KEYSTORE_PASSWORD = 'android' }
try {
if (-not (Test-Path -LiteralPath $key)) {
    Run "$java\keytool.exe" @('-genkeypair', '-keystore', $key, '-storetype', 'PKCS12', '-storepass:env', 'USB_CELL_LINK_KEYSTORE_PASSWORD', '-keypass:env', 'USB_CELL_LINK_KEYSTORE_PASSWORD', '-alias', $SigningAlias, '-keyalg', 'RSA', '-keysize', '3072', '-validity', '3650', '-dname', 'CN=USB Cell Link Local Development')
}
Run "$tools\apksigner.bat" @('sign', '--ks', $key, '--ks-pass', 'env:USB_CELL_LINK_KEYSTORE_PASSWORD', '--ks-key-alias', $SigningAlias, '--out', $apk, "$compile\aligned.apk")
Run "$tools\apksigner.bat" @('verify', '--verbose', $apk)
Write-Output "Built: $apk"

} finally { $env:USB_CELL_LINK_KEYSTORE_PASSWORD = $previousPassword }
