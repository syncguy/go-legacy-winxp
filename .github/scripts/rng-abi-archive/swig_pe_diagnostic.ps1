$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
$work=Join-Path $env:RUNNER_TEMP 'swig-pe'
$reports=(New-Item -ItemType Directory -Path "$work/reports" -Force).FullName
$inputDir=Join-Path $work 'input'
$repo=Join-Path $env:GITHUB_WORKSPACE 'candidate'
$baselineSrc=Join-Path $env:GITHUB_WORKSPACE 'baseline-source'
$id=Get-Content "$inputDir/candidate-identity.json" -Raw | ConvertFrom-Json
$proof=Get-Content "$inputDir/archive-repair.json" -Raw | ConvertFrom-Json
$compiler=Get-Content "$inputDir/compiler.json" -Raw | ConvertFrom-Json
$zip="$inputDir/go-legacy-win7-rng-abi.windows_amd64.zip"
if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne '1699136be6092cdceec10d5dbe9c519169e3287abf7fd43123c456b38cfe4ad9' -or $proof.source_build -cne '047f46270eae4fcb27368ec9e45466c5f1045910') { throw 'Wrong repaired candidate' }
if ((git -C $repo rev-parse HEAD:src) -cne '13d8d9905acc485962964bbc2d66b11a50f8d017' -or (git -C $baselineSrc rev-parse HEAD) -cne '35711dac55c85c308bece6f850dd822d48ba9a84') { throw 'Source revision mismatch' }
foreach ($kind in @($repo,$baselineSrc)) {
  if ((git -C $kind rev-parse HEAD:src/cmd/cgo/internal/swig/swig_test.go) -cne '9d5ea0051ac62cb16e5621ab4f0c78323178af84' -or (git -C $kind rev-parse HEAD:src/cmd/cgo/internal/swig/testdata) -cne '2440ec92fe4416ac01ef324ad96e13ad147c2ae6') { throw 'SWIG fixture changed' }
}
Expand-Archive $zip "$work/candidate-sdk"
$baseZip="$work/baseline.zip"
Invoke-WebRequest -Uri 'https://github.com/thongtech/go-legacy-win7/releases/download/v1.27.5-1/go-legacy-win7-1.27.5-1.windows_amd64.zip' -OutFile $baseZip -MaximumRetryCount 2
if ((Get-FileHash $baseZip -Algorithm SHA256).Hash -ne '41fe4b3a2cb85512b78b074b66f40cac5712bc1fa3b37c0cb4c9d371b9416db2') { throw 'Wrong baseline ZIP' }
Expand-Archive $baseZip "$work/baseline-sdk"
$candidate="$work/candidate-sdk/go-legacy-win7"
$baseline="$work/baseline-sdk/go-legacy-win7"
if ((Get-FileHash "$candidate/bin/go.exe" -Algorithm SHA256).Hash -ne $id.go_sha256) { throw 'Wrong candidate exe' }
if ((Get-FileHash "$($compiler.bin)/gcc.exe" -Algorithm SHA256).Hash -ne $compiler.gcc_sha256 -or (Get-FileHash "$($compiler.bin)/g++.exe" -Algorithm SHA256).Hash -ne $compiler.gxx_sha256) { throw 'Compiler changed' }
$env:PATH=$compiler.bin+';'+$env:PATH
$env:CC='gcc';$env:CXX='g++'
$gxx=Join-Path $compiler.bin 'g++.exe'
$objdump=Join-Path $compiler.bin 'objdump.exe'
if (-not (Test-Path $objdump)) { throw 'Matched objdump not installed' }
$swig=Get-Command swig.exe
$swigVersion=(& $swig.Source -version | Out-String)
if ($swigVersion -notmatch 'SWIG Version 4\.4\.1') { throw 'SWIG version changed' }
@($compiler | ConvertTo-Json; & $gxx --version; & $gxx -dumpmachine; & $gxx -print-prog-name=ld; & "$($compiler.bin)/ld.exe" --version; $swigVersion; "SWIG_PATH=$($swig.Source)"; "SWIG_SHA256=$((Get-FileHash $swig.Source -Algorithm SHA256).Hash)") | Set-Content "$reports/tools.txt"
$rows=@()
function Inspect-PE($exe,$label,$go) {
  & $objdump -f -h -p $exe *> "$reports/$label-objdump.txt"
  "objdump_exit=$LASTEXITCODE" | Set-Content "$reports/$label-inspection.txt"
  if ($go) {
    & $go tool nm $exe *> "$reports/$label-go-nm.txt"
    "go_nm_exit=$LASTEXITCODE" | Add-Content "$reports/$label-inspection.txt"
  }
  $raw=[IO.File]::ReadAllBytes($exe)
  $offset=[BitConverter]::ToInt32($raw,0x3c)
  [ordered]@{sha256=(Get-FileHash $exe -Algorithm SHA256).Hash;size=$raw.Length;signature=[BitConverter]::ToUInt32($raw,$offset);machine=[BitConverter]::ToUInt16($raw,$offset+4);sections=[BitConverter]::ToUInt16($raw,$offset+6);optional_magic=[BitConverter]::ToUInt16($raw,$offset+24);entrypoint=[BitConverter]::ToUInt32($raw,$offset+24+16);os_major=[BitConverter]::ToUInt16($raw,$offset+24+40);os_minor=[BitConverter]::ToUInt16($raw,$offset+24+42);subsystem_major=[BitConverter]::ToUInt16($raw,$offset+24+48);subsystem_minor=[BitConverter]::ToUInt16($raw,$offset+24+50);subsystem=[BitConverter]::ToUInt16($raw,$offset+24+68)} | ConvertTo-Json | Set-Content "$reports/$label-pe.json"
}
function Run-Image($exe,$arg,$label) {
  $p=[Diagnostics.Process]::new()
  $p.StartInfo=[Diagnostics.ProcessStartInfo]::new($exe)
  $p.StartInfo.UseShellExecute=$false
  $p.StartInfo.RedirectStandardOutput=$true
  $p.StartInfo.RedirectStandardError=$true
  if ($arg) { $p.StartInfo.ArgumentList.Add($arg) }
  $loaded=$false;$native=$null;$exit=$null;$out='';$err=''
  try {
    $loaded=$p.Start()
    $o=$p.StandardOutput.ReadToEndAsync();$e=$p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(30000)) { $p.Kill();throw 'Process timeout' }
    $exit=$p.ExitCode;$out=$o.Result;$err=$e.Result
  } catch {
    $ex=$_.Exception
    $err=$ex.ToString()
    while ($ex) {
      if ($ex -is [ComponentModel.Win32Exception]) { $native=$ex.NativeErrorCode;break }
      $ex=$ex.InnerException
    }
  } finally { $p.Dispose() }
  $row=[pscustomobject]@{label=$label;argument=$arg;loaded=$loaded;native_error=$native;exit=$exit;stdout=$out;stderr=$err}
  $row | ConvertTo-Json | Set-Content "$reports/$label-$arg-run.json"
  return $row
}
$flags='-flto -Wno-lto-type-mismatch -Wno-unknown-warning-option'
foreach ($kind in @('baseline','candidate')) {
  $root=if ($kind -eq 'candidate') { $candidate } else { $baseline }
  $src=if ($kind -eq 'candidate') { $repo } else { $baselineSrc }
  $env:GOROOT=$root
  $env:GOCACHE=Join-Path $work "$kind-cache"
  $go=Join-Path $root 'bin/go.exe'
  if ((& $go version).Trim() -cne 'go version go1.27.5 windows/amd64') { throw 'Go version mismatch' }
  # Exact tracked fixtures; for baseline and candidate the four files have identical blobs.
  $fixture=Join-Path $root 'src/cmd/cgo/internal/swig/testdata/callback'
  New-Item -ItemType Directory -Force -Path $fixture | Out-Null
  Copy-Item "$src/src/cmd/cgo/internal/swig/testdata/callback/*" $fixture -Force
  foreach ($mode in @('normal','lto')) {
    $label="$kind-$mode"
    Remove-Item Env:CGO_CFLAGS,Env:CGO_CXXFLAGS,Env:CGO_LDFLAGS -ErrorAction SilentlyContinue
    if ($mode -eq 'lto') { $env:CGO_CFLAGS=$flags;$env:CGO_CXXFLAGS=$flags;$env:CGO_LDFLAGS=$flags }
    $exe=Join-Path $reports "$label.exe"
    Push-Location $fixture
    try {
      & $go build -x -work -o $exe . *> "$reports/$label-build.txt"
      $code=$LASTEXITCODE
    } finally { Pop-Location }
    "build_exit=$code" | Set-Content "$reports/$label-build-status.txt"
    if ($code -eq 0 -and (Test-Path $exe)) {
      Inspect-PE $exe $label $go
      foreach ($arg in @('Call','Callback')) { $rows+=Run-Image $exe $arg $label }
    } else {
      $rows+=[pscustomobject]@{label=$label;argument='build';loaded=$false;native_error=$null;exit=$code;stdout='';stderr='Build failed; see build log'}
    }
  }
}
Remove-Item Env:CGO_CFLAGS,Env:CGO_CXXFLAGS,Env:CGO_LDFLAGS -ErrorAction SilentlyContinue
$cc=Join-Path $work 'native-control.cc'
@('#include <iostream>','int call(int (*cb)(int),int i) { return cb(i); }','int plus(int x){return x+1;}','int main(){ if(call(plus,41)!=42)return 1; std::cout<<"OK\n"; }') | Set-Content $cc -Encoding ascii
foreach ($mode in @('normal','lto')) {
  $label="native-cpp-$mode"
  $exe=Join-Path $reports "$label.exe"
  $cxxFlags=if ($mode -eq 'lto') { @($flags -split ' ') } else { @() }
  & $gxx @cxxFlags -v $cc -o $exe *> "$reports/$label-build.txt"
  $code=$LASTEXITCODE
  "build_exit=$code" | Set-Content "$reports/$label-build-status.txt"
  if ($code -eq 0 -and (Test-Path $exe)) { Inspect-PE $exe $label $null;$rows+=Run-Image $exe '' $label }
  else { $rows+=[pscustomobject]@{label=$label;argument='build';loaded=$false;native_error=$null;exit=$code;stdout='';stderr='Build failed; see build log'} }
}
$rows | ConvertTo-Json -Depth 4 | Tee-Object "$reports/image-results.json"
exit 0
