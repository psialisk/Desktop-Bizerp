param(
 [string]$PortableApp='D:\Business ERP\Desktop-Development\BusinessERP-Desktop\artifacts\BusinessERP-Desktop-0.4.2-Offline-Camera-20261111',
 [string]$InstallerDirectory='installers-retail-pos-staple-20261113',
 [string]$BuilderVersion='26.0.12',
 [ValidateSet('store','normal','maximum')][string]$Compression='normal'
)
$ErrorActionPreference='Stop'
$repo=(Resolve-Path "$PSScriptRoot\..").Path
if($InstallerDirectory -notmatch '^installers(?:-[a-zA-Z0-9.-]+)?$'){throw 'Invalid installer artifact directory'}
$portable=(Resolve-Path $PortableApp).Path
$required=@('Business ERP Desktop.exe','icudtl.dat','resources.pak','chrome_100_percent.pak','locales\en-US.pak','resources\app\package.json','resources\runtime\manifest.json','resources\runtime\node\node.exe')
foreach($relative in $required){if(-not(Test-Path (Join-Path $portable $relative))){throw "Portable desktop package is incomplete; missing $relative"}}
# Last gate before anything ships: the packaged runtime must carry the 120-133 delta and
# upgrade routes whose recorded hashes still match the migration files inside the package.
& node (Join-Path $PSScriptRoot 'verify-runtime-package.cjs') $portable
if($LASTEXITCODE -ne 0){throw 'Portable desktop package failed the runtime shipping gate; refusing to build an installer from it'}
$out=Join-Path $repo ('artifacts\'+$InstallerDirectory)
if(Test-Path $out){$existing=Get-ChildItem $out -File -ErrorAction SilentlyContinue;if($existing){throw "Installer output already exists at $out; retain it and choose a new output directory before rebuilding."}}
Push-Location $repo
try{
 # Per-machine NSIS install: the setup must target the same machine-wide location as an
 # existing /allusers install. A per-user setup aimed at a machine-wide install waits
 # forever on the old machine-wide uninstaller, so both settings are pinned here as well
 # as in electron-builder.yml, and the app must not relaunch during a silent update.
 & npx --yes "electron-builder@$BuilderVersion" --projectDir $repo --prepackaged $portable --win nsis --publish never --config (Join-Path $repo 'electron-builder.yml') --config.directories.output=$out --config.compression=$Compression --config.nsis.perMachine=true --config.nsis.runAfterFinish=false
 if($LASTEXITCODE -ne 0){throw "electron-builder failed with exit code $LASTEXITCODE"}
 $version=(Get-Content (Join-Path $repo 'package.json') -Raw | ConvertFrom-Json).version
 $installer=Join-Path $out ('BusinessERP-Desktop-'+$version+'-Setup.exe')
 if(-not(Test-Path $installer)){throw 'electron-builder completed without creating the expected setup installer'}
 Get-Item $installer | Select-Object FullName,Length,LastWriteTime
 Get-FileHash $installer -Algorithm SHA256 | Select-Object Algorithm,Hash
}finally{Pop-Location}
