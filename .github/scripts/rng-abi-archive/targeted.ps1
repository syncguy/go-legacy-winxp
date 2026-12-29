$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
$repo=Join-Path $env:GITHUB_WORKSPACE 'candidate'
$baseSrc=Join-Path $env:GITHUB_WORKSPACE 'baseline-source'
$reports=Join-Path $env:RUNNER_TEMP 'archive-recovery/reports'
$inputDir=Join-Path $env:RUNNER_TEMP 'archive-recovery/input'
$root=Join-Path $env:RUNNER_TEMP 'archive-recovery/sdk/go-legacy-win7'
$go=Join-Path $root 'bin/go.exe'
$id=Get-Content "$inputDir/candidate-identity.json" -Raw | ConvertFrom-Json
$compiler=Get-Content "$inputDir/compiler.json" -Raw | ConvertFrom-Json
if ((Get-FileHash $go -Algorithm SHA256).Hash -ne $id.go_sha256 -or
    (Get-FileHash "$root/src/internal/syscall/windows/zsyscall_windows.go" -Algorithm SHA256).Hash -ne $id.wrapper_sha256) { throw 'SDK binary or wrapper identity mismatch' }
foreach ($pair in @(@('gcc.exe',$compiler.gcc_sha256),@('g++.exe',$compiler.gxx_sha256))) {
  if ((Get-FileHash (Join-Path $compiler.bin $pair[0]) -Algorithm SHA256).Hash -ne $pair[1]) { throw 'C/C++ compiler changed' }
}
$env:PATH=$compiler.bin+';'+$env:PATH
$env:CC='gcc'
$env:CXX='g++'
$env:GOROOT=$root
$env:GOCACHE=Join-Path $env:RUNNER_TEMP 'archive-candidate-cache'
$env:GOMAXPROCS='2'
$env:GO_TEST_TIMEOUT_SCALE='4'
Remove-Item Env:GOPROXY,Env:GOSUMDB,Env:GOEXE -ErrorAction SilentlyContinue
$defaults=(& $go env -json GOPROXY GOSUMDB GOEXE GOROOT GOVERSION) | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $defaults.GOPROXY -cne 'https://proxy.golang.org,direct' -or $defaults.GOSUMDB -cne 'sum.golang.org' -or $defaults.GOEXE -cne '.exe' -or $defaults.GOROOT -ne $root -or $defaults.GOVERSION -cne 'go1.27.5') { throw 'Repaired SDK defaults invalid' }
$defaults | ConvertTo-Json | Set-Content "$reports/defaults.json"
& $go version -m $go | Out-File "$reports/go-version-m.txt"
if ($LASTEXITCODE -ne 0) { throw 'go version -m failed' }
# Only a short extraction/defaults smoke, not a repeat of accepted ABI or crypto suites.
& $go env GOEXE
if ($LASTEXITCODE -ne 0) { throw 'Extracted SDK smoke failed' }
$profiles=@()
foreach ($tool in @('gcc','g++','swig','clang','patch','pkg-config')) {
  foreach ($cmd in @(Get-Command "$tool.exe" -All -ErrorAction SilentlyContinue | Sort-Object Source -Unique)) {
    $version=((& $cmd.Source --version 2>&1 | Out-String).Trim())
    $profiles += [pscustomobject]@{tool=$tool;path=$cmd.Source;version=$version}
  }
}
$profiles | ConvertTo-Json -Depth 5 | Set-Content "$reports/tool-versions.json"
# Prefer compatible Git patch already installed (no download).
$gitPatch='C:\Program Files\Git\usr\bin\patch.exe'
if (Test-Path $gitPatch) {
  $v=(& $gitPatch --version | Select-Object -First 1)
  if ($v -match 'GNU patch 2\.(7|[89]|\d{2,})') {
    $env:PATH=(Split-Path $gitPatch)+';'+$env:PATH
  }
}
# Candidate and baseline use actual same selected paths. Probe clang headers;
# incompatible installation must not suppress the cgo test's GCC fallback.
$clang=Get-Command clang.exe -ErrorAction SilentlyContinue
if ($clang) {
  $probe=Join-Path $env:RUNNER_TEMP 'rng-headers.c'
  @('#include <stdlib.h>','#include <errno.h>','#include <windows.h>','int main(void){return 0;}') | Set-Content $probe
  & $clang.Source -fsyntax-only $probe *> "$reports/clang-headers.txt"
  $clangExit=$LASTEXITCODE
  "clang=$($clang.Source) exit=$clangExit" | Set-Content "$reports/clang-profile.txt"
  if ($clangExit -ne 0) {
    $bad=Split-Path $clang.Source
    $env:PATH=(@($env:PATH -split ';' | Where-Object { $_.TrimEnd('\') -ne $bad.TrimEnd('\') }) -join ';')
    "Excluded incompatible clang directory from test PATH: $bad" | Add-Content "$reports/clang-profile.txt"
  }
}
$profiles=@()
foreach ($tool in @('gcc','g++','swig','clang','patch','pkg-config')) {
  $cmd=Get-Command "$tool.exe" -ErrorAction SilentlyContinue
  if ($cmd) {
    $profiles += [pscustomobject]@{tool=$tool;path=$cmd.Source;version=((& $cmd.Source --version 2>&1 | Out-String).Trim())}
  }
}
$profiles | ConvertTo-Json -Depth 5 | Set-Content "$reports/selected-tool-versions.json"
function Invoke-SelectedScripts($sdk,$package,$names,$label) {
  $exe=Join-Path $sdk 'bin/go.exe'
  $env:GOROOT=$sdk
  $env:GOEXE=(& $exe env GOEXE).Trim()
  if ($env:GOEXE -cne '.exe') { throw 'Unexpected native GOEXE' }
  $log=Join-Path $reports "$label.jsonl"
  $pattern='^TestScript$/^('+ (($names | ForEach-Object {[regex]::Escape($_)}) -join '|') +')$'
  Push-Location "$sdk/src"
  try {
    & $exe test -json -count=1 -p=2 -parallel=2 -timeout=40m "-run=$pattern" $package *> $log
    $code=$LASTEXITCODE
  } finally { Pop-Location }
  $events=@(Get-Content $log | ForEach-Object { try { $_ | ConvertFrom-Json -ErrorAction Stop } catch {} } | Where-Object { $_.Package -ceq $package -and $_.Action -in @('pass','fail','skip') })
  $rows=@(foreach ($name in $names) {
    $results=@($events | Where-Object Test -ceq "TestScript/$name")
    $status=if ($results.Count -eq 1) { $results[0].Action.ToUpperInvariant() } else { 'NOT_TESTED' }
    [pscustomobject]@{name=$name;status=$status}
  })
  $terminal=@($events | Where-Object { -not $_.Test })
  $summary=[ordered]@{package=$package;label=$label;exit=$code;terminal=@($terminal.Action);cases=$rows}
  $summary | ConvertTo-Json -Depth 8 | Set-Content "$reports/$label-summary.json"
  Write-Host ($summary | ConvertTo-Json -Depth 8 -Compress)
  return $summary
}
$cmdNames=@('cgo_path_space_quote','mod_tidy_diff','mod_tidy_compat','mod_tidy_compat_irrelevant','mod_tidy_compat_incompatible','mod_tidy_compat_implicit','mod_tidy_compat_deleted','mod_tidy_compat_ambiguous','mod_tidy_compat_added','list_swigcxx','install_goroot_targets','list_pkgconfig_error','get_non_pkg')
$longNames=@('mod_proxy_https','mod_insecure_issue63845','test_cache_inputs')
$cmd=Invoke-SelectedScripts $root 'cmd/go' $cmdNames 'candidate-cmd-go'
$long=Invoke-SelectedScripts $root 'cmd/go/internal/verylongtest' $longNames 'candidate-verylong'
# Exact prior baseline SDK and source fixtures for unresolved comparisons.
$baselineZip=Join-Path $env:RUNNER_TEMP 'baseline-sdk.zip'
Invoke-WebRequest -Uri 'https://github.com/thongtech/go-legacy-win7/releases/download/v1.27.5-1/go-legacy-win7-1.27.5-1.windows_amd64.zip' -OutFile $baselineZip -MaximumRetryCount 2
if ((Get-FileHash $baselineZip -Algorithm SHA256).Hash -ne '41fe4b3a2cb85512b78b074b66f40cac5712bc1fa3b37c0cb4c9d371b9416db2') { throw 'Wrong baseline SDK archive' }
Expand-Archive $baselineZip "$env:RUNNER_TEMP/archive-recovery/baseline"
$baseline=Join-Path $env:RUNNER_TEMP 'archive-recovery/baseline/go-legacy-win7'
if ((git -C $baseSrc rev-parse HEAD) -cne '35711dac55c85c308bece6f850dd822d48ba9a84') { throw 'Wrong baseline fixture revision' }
$fixture=(git -C $baseSrc rev-parse 'HEAD:src/cmd/go')
if ($fixture -cne (git -C $repo rev-parse 'HEAD:src/cmd/go')) { throw 'cmd/go fixture tree changed' }
# The release archive need not contain test-only fixtures. Restore tracked exact baseline tests.
Copy-Item "$baseSrc/src/cmd/go/*" "$baseline/src/cmd/go/" -Recurse -Force
$env:GOROOT=$baseline
$env:GOCACHE=Join-Path $env:RUNNER_TEMP 'archive-baseline-cache'
$baseGo=Join-Path $baseline 'bin/go.exe'
if ((& $baseGo version).Trim() -cne 'go version go1.27.5 windows/amd64') { throw 'Wrong baseline toolchain version' }
@("baseline=35711dac55c85c308bece6f850dd822d48ba9a84","fixture=$fixture","go_sha256=$((Get-FileHash $baseGo -Algorithm SHA256).Hash)") | Set-Content "$reports/baseline-identity.txt"
# Explicitly demonstrate the original harness issue without a fabricated suffix.
Remove-Item Env:GOEXE -ErrorAction SilentlyContinue
Push-Location "$baseline/src"
try {
  & $baseGo test -json -count=1 -p=2 -parallel=2 -timeout=20m '-run=^TestScript$/^test_cache_inputs$' cmd/go/internal/verylongtest *> "$reports/baseline-no-goexe.jsonl"
  $baseNoSuffix=$LASTEXITCODE
} finally { Pop-Location }
"exit=$baseNoSuffix" | Set-Content "$reports/baseline-no-goexe-exit.txt"
$cmdUnresolved=@($cmd.cases | Where-Object status -ne 'PASS' | ForEach-Object name)
$longUnresolved=@($long.cases | Where-Object status -ne 'PASS' | ForEach-Object name)
if ($cmdUnresolved.Count) { $null=Invoke-SelectedScripts $baseline 'cmd/go' $cmdUnresolved 'baseline-cmd-go' }
if ($longUnresolved.Count) { $null=Invoke-SelectedScripts $baseline 'cmd/go/internal/verylongtest' $longUnresolved 'baseline-verylong' }
# A trace and strict status for each chosen test. Prior SWIG baseline failure remains unresolved.
$all=@($cmd.cases)+@($long.cases)
$all | Export-Csv -NoTypeInformation "$reports/targeted-status.csv"
if (@($all | Where-Object status -ne 'PASS').Count -or $cmd.exit -ne 0 -or $long.exit -ne 0) { throw 'Targeted package gates not fully passed; see exact baseline/candidate evidence' }
exit 0
