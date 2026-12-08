param([string]$Base='D:\Business ERP\Desktop-Development\BusinessERP-Desktop\artifacts\BusinessERP-Desktop-0.4.30-Installer-Download-Retry-20261205',[string]$Label='Import-Workspace-20261208')
$ErrorActionPreference='Stop'
$repo=(Resolve-Path "$PSScriptRoot\..").Path
$version=(Get-Content "$repo\package.json" -Raw|ConvertFrom-Json).version
$output=Join-Path $repo "artifacts\BusinessERP-Desktop-$version-$Label"
if(Test-Path -LiteralPath $output){throw 'Retain previous artifacts; choose a fresh output name'}
$frontend='D:\GitHub\bizerp.gnj.fe\frontend';$backend='D:\GitHub\bizerp.gnj\backend'
if(!(Test-Path "$frontend\.next-desktop\standalone\server.js")){throw 'Build the desktop frontend first'}
if(!(Test-Path "$backend\dist\main.js")){throw 'Build the shared backend first'}
function Copy-Tree($from,$to,$extra=@()){
 New-Item -ItemType Directory -Force -Path $to|Out-Null
 & robocopy $from $to /E /MT:8 /NFL /NDL /NJH /NJS /NP /R:1 /W:1 @extra|Out-Null
 if($LASTEXITCODE -gt 7){throw "Copy failed: $from"}
}
function Mirror-Tree($from,$to,$extra=@()){
 New-Item -ItemType Directory -Force -Path $to|Out-Null
 & robocopy $from $to /MIR /MT:8 /NFL /NDL /NJH /NJS /NP /R:1 /W:1 @extra|Out-Null
 if($LASTEXITCODE -gt 7){throw "Mirror failed: $from"}
}
Copy-Tree $Base $output @('/XF','.env*','*.pem','*.key')
$app="$output\resources\app";$runtime="$output\resources\runtime"
$previous=Get-Content "$runtime\manifest.json" -Raw|ConvertFrom-Json
Mirror-Tree "$repo\src" "$app\src";Mirror-Tree "$repo\ui" "$app\ui";Copy-Item "$repo\package.json" "$app\package.json" -Force
Mirror-Tree "$repo\src\service" "$runtime\desktop"
Copy-Item "$repo\src\cloud-local.cjs","$repo\src\cloud-guard.cjs","$repo\src\license-contract.cjs" "$runtime\desktop" -Force
# Unlike the UI-only stages, the bulk-import workspace needs the routes that validate and
# commit import jobs, so the shared backend and its migration files travel with this release.
Mirror-Tree "$backend\dist" "$runtime\backend\dist" @('/XF','.env*')
Mirror-Tree "$backend\sql" "$runtime\backend\sql"
Mirror-Tree "$frontend\.next-desktop\standalone" "$runtime\frontend" @('/XF','.env*')
Mirror-Tree "$frontend\.next-desktop\static" "$runtime\frontend\.next-desktop\static"
Mirror-Tree "$frontend\public" "$runtime\frontend\public"
if(-not (Get-ChildItem "$runtime\frontend\.next-desktop\server\app\dashboard" -Filter 'imports' -ErrorAction SilentlyContinue)){throw 'The staged frontend is missing the import workspace page'}
$utf8=[Text.UTF8Encoding]::new($false)
# Migrations the reviewed base schema does not yet contain. Every one is guarded, so replaying
# them on an existing database is harmless; they are needed so a fresh install has the tables
# the packaged backend queries (import jobs, variations, trade cash sessions, free-tier reset).
$numbers=@(150..160)+@(165)
$parts=@();$names=@()
foreach($number in $numbers){
 $file=Get-ChildItem "$backend\sql" -Filter "${number}_*.sql" -File|Select-Object -First 1
 if(-not $file){throw "Missing shared backend migration $number"}
 $parts+=[IO.File]::ReadAllText($file.FullName);$names+=$file.Name
}
$delta=$parts -join "`n`n"
$schemaPath="$runtime\schema.sql"
if(-not ([IO.File]::ReadAllText($schemaPath)).Contains('import_jobs')){[IO.File]::AppendAllText($schemaPath,"`n`n"+$delta,$utf8)}
$manifest=Get-Content "$runtime\manifest.json" -Raw|ConvertFrom-Json
$manifest.version=$version
$manifest.schemaHash=(Get-FileHash $schemaPath -Algorithm SHA256).Hash.ToLowerInvariant()
$manifest.sharedBackendHash=(Get-FileHash "$runtime\backend\dist\main.js" -Algorithm SHA256).Hash.ToLowerInvariant()
$manifest.builtAt=[DateTime]::UtcNow.ToString('o')
# Existing stores upgrade from their reviewed schema through one shipped route, so each route
# file carries the same additive delta and is re-hashed after the append.
foreach($route in $manifest.upgrades){
 $file=Join-Path $runtime $route.file
 $text=[IO.File]::ReadAllText($file)
 if(-not $text.Contains('import_jobs')){[IO.File]::AppendAllText($file,"`n`n"+$delta,$utf8)}
 $route.toHash=$manifest.schemaHash
 $route.migrationHash=(Get-FileHash $file -Algorithm SHA256).Hash.ToLowerInvariant()
}
$deltaFile='migrations/165_import_jobs.sql'
[IO.File]::WriteAllText((Join-Path $runtime $deltaFile),$delta,$utf8)
if($manifest.schemaHash -ne $previous.schemaHash){
 if($manifest.upgrades|Where-Object{$_.fromHash -eq $previous.schemaHash}){
  Write-Output "Schema changed; upgrade route from $($previous.version) is already declared"
 }else{
  $manifest.upgrades+=@{recordSyncExpansion='desktop-record-sync-v1';fromVersion=$previous.version;fromHash=$previous.schemaHash;toHash=$manifest.schemaHash;file=$deltaFile;migrationHash=(Get-FileHash (Join-Path $runtime $deltaFile) -Algorithm SHA256).Hash.ToLowerInvariant()}
 }
}else{
 Write-Output 'Schema unchanged from the previous stage; no upgrade route added'
}
[IO.File]::WriteAllText("$runtime\manifest.json",($manifest|ConvertTo-Json -Depth 30),$utf8)
# Never hand a stage to make-installer.ps1 until its hashes describe the files it ships.
& node (Join-Path $repo 'scripts\verify-runtime-package.cjs') $output --previous (Resolve-Path $Base).Path
if($LASTEXITCODE -ne 0){throw 'Staged package failed the runtime shipping gate; fix the stage before building an installer from it'}
Write-Output "Staged $output"
