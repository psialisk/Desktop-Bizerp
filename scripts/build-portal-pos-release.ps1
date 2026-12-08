param([string]$Base='D:\Business ERP\Desktop-Development\BusinessERP-Desktop\artifacts\BusinessERP-Desktop-0.4.28-Restock-Alerts-20261129',[string]$Label='Parts-POS-20261204')
$ErrorActionPreference='Stop'
$repo=(Resolve-Path "$PSScriptRoot\..").Path
$version=(Get-Content "$repo\package.json" -Raw|ConvertFrom-Json).version
$output=Join-Path $repo "artifacts\BusinessERP-Desktop-$version-$Label"
if(Test-Path -LiteralPath $output){throw 'Retain previous artifacts; choose a fresh output name'}
$frontend='D:\GitHub\bizerp.gnj.fe\frontend';$backend='D:\GitHub\bizerp.gnj\backend'
if(!(Test-Path "$frontend\.next-desktop\standalone\server.js")){throw 'Build the desktop frontend first'}
if(!(Test-Path "$backend\dist\modules\retail\retail.service.js")){throw 'Build the shared backend first'}
# The whole point of this release: the parts register must exist inside the workspace.
if(!(Get-ChildItem "$frontend\.next-desktop\server\app\dashboard" -Filter 'parts-pos*' -ErrorAction SilentlyContinue)){throw 'The desktop frontend build does not contain the in-portal parts POS page'}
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
Copy-Tree $Base $output @('/XF','.env*','*.pem','*.key','/XD',"$Base\resources\runtime\frontend")
$app="$output\resources\app";$runtime="$output\resources\runtime"
Mirror-Tree "$repo\src" "$app\src";Mirror-Tree "$repo\ui" "$app\ui";Copy-Item "$repo\package.json" "$app\package.json" -Force
Mirror-Tree "$repo\src\service" "$runtime\desktop"
Copy-Item "$repo\src\cloud-local.cjs","$repo\src\cloud-guard.cjs","$repo\src\license-contract.cjs" "$runtime\desktop" -Force
# UI-only release: the reviewed backend in the base artifact is kept so sharedBackendHash and
# every upgrade route still point at the hash the previous release was verified against.
Mirror-Tree "$frontend\.next-desktop\standalone" "$runtime\frontend" @('/XF','.env*')
Mirror-Tree "$frontend\.next-desktop\static" "$runtime\frontend\.next-desktop\static"
Mirror-Tree "$frontend\public" "$runtime\frontend\public"
if(-not (Get-ChildItem "$runtime\frontend\.next-desktop\server\app\dashboard" -Filter 'parts-pos*' -ErrorAction SilentlyContinue)){throw 'The staged frontend is missing the in-portal parts POS page'}
$utf8=[Text.UTF8Encoding]::new($false)
$manifest=Get-Content "$runtime\manifest.json" -Raw|ConvertFrom-Json
$manifest.version=$version
$manifest.schemaHash=(Get-FileHash "$runtime\schema.sql" -Algorithm SHA256).Hash.ToLowerInvariant()
$manifest.sharedBackendHash=(Get-FileHash "$runtime\backend\dist\main.js" -Algorithm SHA256).Hash.ToLowerInvariant()
$manifest.builtAt=[DateTime]::UtcNow.ToString('o')
[IO.File]::WriteAllText("$runtime\manifest.json",($manifest|ConvertTo-Json -Depth 30),$utf8)
& node "$repo\scripts\verify-runtime-package.cjs" $output
if($LASTEXITCODE -ne 0){throw 'Runtime shipping verification failed'}
Write-Output "Staged $output"
