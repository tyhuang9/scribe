[CmdletBinding()]
param(
    [string]$CargoTargetDirectory,
    [switch]$CmakeRetryDiagnosticsOnly
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

& (Join-Path $PSScriptRoot 'test-windows-msvc-payload-profiles.ps1')
& (Join-Path $PSScriptRoot 'test-windows-application-manifests.ps1')

function Invoke-NativeProcess(
    [string]$Executable,
    [string[]]$Arguments,
    [switch]$AllowFailure
) {
    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $Executable
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    foreach ($argument in $Arguments) {
        $startInfo.ArgumentList.Add($argument)
    }
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) {
            throw "Could not start $Executable."
        }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $result = [pscustomobject]@{
            ExitCode = $process.ExitCode
            Stdout = $stdout.GetAwaiter().GetResult()
            Stderr = $stderr.GetAwaiter().GetResult()
        }
        if (-not $AllowFailure -and $result.ExitCode -ne 0) {
            throw "$Executable failed with exit code $($result.ExitCode): $($result.Stderr.Trim())"
        }
        return $result
    }
    finally {
        $process.Dispose()
    }
}

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) {
        throw $Message
    }
}

function Assert-ScribeFixtureCmakeRetryAssessmentJson([string]$Json) {
    $assessment = $Json | ConvertFrom-Json
    $rootProperties = @(
        'schema_version', 'assessment_status', 'failure_kind', 'exit_code',
        'capture_overflow', 'retry_eligible', 'diagnostic_order', 'stdout',
        'stderr', 'combined', 'topology_rejection_stage'
    ) | Sort-Object
    Assert-True ((@($assessment.PSObject.Properties.Name | Sort-Object) -join ',') -ceq ($rootProperties -join ',')) 'Fixture retry assessment JSON root schema changed.'
    Assert-True ($assessment.schema_version -is [long] -and $assessment.schema_version -eq 1) 'Fixture retry assessment schema version is not a bounded integer.'
    Assert-True ($assessment.assessment_status -cin @('evaluated', 'not_evaluated', 'unavailable')) 'Fixture retry assessment status is not an allowlisted enum.'
    Assert-True ($assessment.failure_kind -cin @('native_process_failure', 'native_process_capture_overflow', 'not_native_process_failure', 'not_evaluated')) 'Fixture retry assessment failure kind is not an allowlisted enum.'
    Assert-True ($null -eq $assessment.exit_code -or ($assessment.exit_code -is [long] -and $assessment.exit_code -ge [int]::MinValue -and $assessment.exit_code -le [int]::MaxValue)) 'Fixture retry assessment exit code is not a bounded integer or null.'
    Assert-True ($null -eq $assessment.capture_overflow -or $assessment.capture_overflow -is [bool]) 'Fixture retry assessment capture overflow is not a Boolean or null.'
    Assert-True ($assessment.retry_eligible -is [bool]) 'Fixture retry assessment retry eligibility is not a Boolean.'
    Assert-True ($assessment.diagnostic_order -cin @('stdout_then_stderr', 'not_evaluated')) 'Fixture retry assessment diagnostic order is not an allowlisted enum.'
    Assert-True ($assessment.topology_rejection_stage -cin @('accepted', 'not_required', 'not_evaluated', 'invalid_input', 'cargo_target_not_physical', 'build_environment_not_physical', 'out_directory_not_physical', 'out_directory_mismatch', 'tcs_root_not_physical', 'tcs_root_mismatch', 'tcs_entry_count_invalid', 'tcs_entry_not_junction', 'tcs_leaf_invalid', 'junction_target_not_physical', 'junction_target_mismatch', 'observer_failure')) 'Fixture retry assessment topology stage is not an allowlisted enum.'
    $markerProperties = @('line_count')
    foreach ($marker in @('crate', 'command', 'os_error', 'copy_failure', 'junction', 'warning_source', 'object_path', 'successful_object_path', 'link', 'successful_link')) {
        $markerProperties += @("${marker}_count", "${marker}_first", "${marker}_last")
    }
    foreach ($streamName in @('stdout', 'stderr', 'combined')) {
        $stream = $assessment.$streamName
        if ($null -eq $stream) { continue }
        Assert-True ((@($stream.PSObject.Properties.Name | Sort-Object) -join ',') -ceq (@($markerProperties | Sort-Object) -join ',')) "Fixture retry assessment $streamName schema changed."
        foreach ($property in $markerProperties) {
            $value = $stream.$property
            if ($property -eq 'line_count' -or $property.EndsWith('_count')) {
                Assert-True ($value -is [long] -and $value -ge 0 -and $value -le 2048) "Fixture retry assessment $streamName $property is not a bounded count."
            }
            else {
                Assert-True ($null -eq $value -or ($value -is [long] -and $value -ge 1 -and $value -le 2048)) "Fixture retry assessment $streamName $property is not a bounded position or null."
            }
        }
    }
}

function Assert-ScribeFixtureCmakeRetryAssessmentDoesNotContain([string]$Json, [string[]]$SensitiveValues) {
    foreach ($sensitiveValue in $SensitiveValues) {
        if ([string]::IsNullOrEmpty($sensitiveValue)) { continue }
        $jsonEscaped = ($sensitiveValue | ConvertTo-Json -Compress).Trim('"')
        Assert-True (-not $Json.Contains($sensitiveValue)) 'Fixture retry assessment JSON exposed a raw sensitive value.'
        Assert-True (-not $Json.Contains($jsonEscaped)) 'Fixture retry assessment JSON exposed a JSON-escaped sensitive value.'
    }
}

function Copy-ScribeFixtureCmakeRetryAssessmentForTest([object]$Assessment) {
    $copy = [ordered]@{}
    foreach ($property in $Assessment.PSObject.Properties) {
        $value = $property.Value
        if ($property.Name -cin @('stdout', 'stderr', 'combined') -and $null -ne $value) {
            $streamCopy = [ordered]@{}
            foreach ($streamProperty in $value.PSObject.Properties) {
                $streamCopy[$streamProperty.Name] = $streamProperty.Value
            }
            $value = [pscustomobject]$streamCopy
        }
        $copy[$property.Name] = $value
    }
    return [pscustomobject]$copy
}

function Assert-ScribeFixtureCmakeRetryAssessmentUnavailable([object]$Assessment, [string[]]$SensitiveValues) {
    $expected = '{"schema_version":1,"assessment_status":"unavailable","failure_kind":"not_evaluated","exit_code":null,"capture_overflow":null,"retry_eligible":false,"diagnostic_order":"not_evaluated","stdout":null,"stderr":null,"combined":null,"topology_rejection_stage":"not_evaluated"}'
    $json = ConvertTo-ScribeGpuWorkerFixtureCmakeRetryAssessmentJson $Assessment
    Assert-True ($json -ceq $expected) 'Malformed fixture retry assessment did not fail closed to the canonical unavailable document.'
    Assert-True ($json.Length -le 16384) 'Canonical unavailable fixture retry assessment exceeded its size bound.'
    Assert-ScribeFixtureCmakeRetryAssessmentJson $json
    Assert-ScribeFixtureCmakeRetryAssessmentDoesNotContain $json $SensitiveValues
}

function New-FixturePayload([string]$Root) {
    $bin = Join-Path $Root 'bin'
    New-Item -ItemType Directory -Path $bin | Out-Null
    [System.IO.File]::WriteAllBytes(
        (Join-Path $bin 'scribe-inference-worker.exe'),
        [System.Text.Encoding]::UTF8.GetBytes('deterministic fixture worker')
    )
}

if ($env:OS -ne 'Windows_NT') {
    throw 'Windows worker-pack tooling tests require Windows.'
}

$repositoryRoot = [System.IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
$buildScript = Join-Path $PSScriptRoot 'build-windows-gpu-worker-pack.ps1'
$cmakeBootstrapScript = Join-Path $PSScriptRoot 'windows-gpu-worker-cmake-bootstrap.ps1'
$cpuBaselineScript = Join-Path $PSScriptRoot 'windows-cpu-worker-native-baseline.ps1'
$prepareScript = Join-Path $PSScriptRoot 'prepare-windows-gpu-worker-packs.ps1'
$cudaInventoryScript = Join-Path $PSScriptRoot 'windows-cuda-sdk-inventory.ps1'
$cudaPackInputsTestScript = Join-Path $PSScriptRoot 'test-windows-cuda-pack-inputs.ps1'
$vulkanPackHelperScript = Join-Path $PSScriptRoot 'windows-vulkan-policy-pack.ps1'
$autoQualificationReportScript = Join-Path $PSScriptRoot 'report-windows-gpu-auto-qualification.ps1'
foreach ($script in @(
    $buildScript,
    $cmakeBootstrapScript,
    $prepareScript,
    $cudaInventoryScript,
    $cudaPackInputsTestScript,
    $vulkanPackHelperScript,
    (Join-Path $PSScriptRoot 'report-windows-worker-pack-sizes.ps1'),
    $autoQualificationReportScript
)) {
    $parseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile(
        $script,
        [ref]$null,
        [ref]$parseErrors
    ) | Out-Null
    Assert-True ($parseErrors.Count -eq 0) "GPU worker-pack script has PowerShell parse errors: $script"
}
. $cmakeBootstrapScript
. $cpuBaselineScript
function New-TestCanonicalCargoTargetFailure(
    [string]$CargoTarget,
    [string]$CrateHash = '0123456789abcdef',
    [string]$TryCompileLeaf = 'TryCompile-Ab12Cd',
    [string]$Configuration = 'release'
) {
    $source = Join-Path $CargoTarget "$Configuration\build\transcribe-cpp-sys-$CrateHash\out\build\e\src\vulkan-shaders-gen-build\CMakeFiles\CMakeScratch\$TryCompileLeaf\CMakeLists.txt"
    return @(
        'error: failed to run custom build command for `transcribe-cpp-sys v0.1.3`',
        "CMake Warning in $($source.Replace('\', '/')):",
        '  characters (see CMAKE_OBJECT_PATH_MAX). Object file',
        "LINK : fatal error LNK1104: cannot open file 'CMakeFiles\cmTC_1a2B3c.dir/intermediate.manifest'"
    )
}

function New-TestCanonicalRetryTopology(
    [string]$CargoTarget,
    [string]$BuildEnvironment,
    [string]$CrateHash = '0123456789abcdef',
    [string]$ShortOutToken = ''
) {
    if ([string]::IsNullOrEmpty($ShortOutToken)) { $ShortOutToken = $CrateHash }
    $out = Join-Path $CargoTarget "release\build\transcribe-cpp-sys-$CrateHash\out"
    $tcs = Join-Path $BuildEnvironment 'tcs'
    New-Item -ItemType Directory -Path $out -Force | Out-Null
    New-Item -ItemType Directory -Path $tcs -Force | Out-Null
    $link = Join-Path $tcs $ShortOutToken
    New-Item -ItemType Junction -Path $link -Target $out | Out-Null
    return [pscustomobject]@{
        Out = (Get-Item -LiteralPath $out -Force).FullName
        Link = (Get-Item -LiteralPath $link -Force).FullName
        Tcs = (Get-Item -LiteralPath $tcs -Force).FullName
    }
}

$legacyOsError267CmakeBootstrapFailure = @(
    'error: failed to run custom build command for `transcribe-cpp-sys v0.1.3`',
    '  Error: failed to execute command: cmake -S C:\safe\source',
    '  The directory name is invalid. (os error 267)'
)
$legacyCopyCmakeBootstrapFailure = @(
    'error: failed to run custom build command for `transcribe-cpp-sys v0.1.3`',
    '  Error: Could not open file for write in copy operation'
)
foreach ($diagnostic in @(
    ($legacyOsError267CmakeBootstrapFailure -join "`r`n"),
    ($legacyOsError267CmakeBootstrapFailure -join "`n"),
    ($legacyCopyCmakeBootstrapFailure -join "`r`n"),
    ($legacyCopyCmakeBootstrapFailure -join "`n")
)) {
    if (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure $diagnostic)) { throw 'Exact legacy CMake bootstrap signature regressed.' }
}
foreach ($malformedLegacyCmakeBootstrapFailure in @(
    @('error: failed to run custom build command for `transcribe-cpp-sys v0.1.4`', $legacyOsError267CmakeBootstrapFailure[1], $legacyOsError267CmakeBootstrapFailure[2]),
    @($legacyOsError267CmakeBootstrapFailure[1], $legacyOsError267CmakeBootstrapFailure[0], $legacyOsError267CmakeBootstrapFailure[2]),
    @($legacyOsError267CmakeBootstrapFailure[0], '  Error: failed to execute command:', $legacyOsError267CmakeBootstrapFailure[2]),
    @('unrelated transcribe-cpp-sys', 'The directory name is invalid. (os error 267)'),
    @($legacyCopyCmakeBootstrapFailure[0], '  Could not open file for write in copy operation unexpectedly')
)) {
    if (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure ($malformedLegacyCmakeBootstrapFailure -join "`r`n")) { throw 'Malformed legacy CMake bootstrap signature was classified.' }
}
$vulkanShortJunctionFailure = @(
    'transcribe-cpp-sys: could not create short build junction C:\safe\tcs; building in OUT_DIR (may exceed Windows MAX_PATH in deep checkouts)',
    'error: failed to run custom build command for `transcribe-cpp-sys v0.1.3`',
    'vulkan-shaders-gen: warning: object directory is near the configured limit',
    'CMAKE_OBJECT_PATH_MAX is in effect for this nested target',
    "LINK : fatal error LNK1104: cannot open file 'CMakeFiles\cmTC_1a2B3c.dir\intermediate.manifest'"
)
if (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure $vulkanShortJunctionFailure)) { throw 'Sanitized observed Vulkan short-junction CMake excerpt was not classified.' }
$capturedVulkanShortJunctionFailure = [System.Collections.Generic.List[object]]::new()
foreach ($index in 1..157) {
    $line = switch ($index) {
        4 { $vulkanShortJunctionFailure[0] }
        5 { $vulkanShortJunctionFailure[1] }
        62 { $vulkanShortJunctionFailure[2] }
        81 { $vulkanShortJunctionFailure[3] }
        129 { $vulkanShortJunctionFailure[4] }
        default { 'sanitized Cargo/CMake diagnostic output' }
    }
    $capturedVulkanShortJunctionFailure.Add($line)
}
if (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure $capturedVulkanShortJunctionFailure.ToArray())) { throw 'Sanitized 157-line observed Vulkan CMake ordering was not classified.' }
$wrappedProcessStartInfoVulkanFailure = [System.Collections.Generic.List[object]]::new()
foreach ($index in 1..153) {
    $line = switch ($index) {
        1 { $vulkanShortJunctionFailure[0] }
        2 { $vulkanShortJunctionFailure[1] }
        58 { $vulkanShortJunctionFailure[2] }
        77 { $vulkanShortJunctionFailure[3] }
        125 { $vulkanShortJunctionFailure[4] }
        default { 'sanitized ProcessStartInfo Cargo/CMake diagnostic output' }
    }
    $wrappedProcessStartInfoVulkanFailure.Add($line)
}
$wrappedProcessStartInfoVulkanFailure = $wrappedProcessStartInfoVulkanFailure -join "`r`n"
if (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure $wrappedProcessStartInfoVulkanFailure)) { throw 'Single-string 153-line ProcessStartInfo Vulkan CMake diagnostic was not classified.' }
$capturedVulkanShortJunctionCrlf = $capturedVulkanShortJunctionFailure -join "`r`n"
$capturedVulkanShortJunctionLf = $capturedVulkanShortJunctionFailure -join "`n"
if (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure $capturedVulkanShortJunctionCrlf) -or
    -not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure $capturedVulkanShortJunctionLf)) {
    throw 'Single-string CRLF/LF Vulkan CMake diagnostics were not classified.'
}
$reverseCapturedVulkanShortJunctionFailure = [System.Collections.Generic.List[object]]::new($capturedVulkanShortJunctionFailure)
$reverseCapturedVulkanShortJunctionFailure[3] = $vulkanShortJunctionFailure[1]
$reverseCapturedVulkanShortJunctionFailure[4] = $vulkanShortJunctionFailure[0]
if (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure ($reverseCapturedVulkanShortJunctionFailure -join "`r`n")) { throw 'Reverse observed Vulkan CMake ordering was classified.' }
$missingCapturedVulkanShortJunctionFailure = [System.Collections.Generic.List[object]]::new($capturedVulkanShortJunctionFailure)
$missingCapturedVulkanShortJunctionFailure[80] = 'sanitized Cargo/CMake diagnostic output'
if (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure ($missingCapturedVulkanShortJunctionFailure -join "`n")) { throw 'Missing observed Vulkan CMake marker was classified.' }
$interveningVulkanShortJunctionFailure = [System.Collections.Generic.List[object]]::new()
$interveningVulkanShortJunctionFailure.Add($vulkanShortJunctionFailure[0])
$interveningVulkanShortJunctionFailure.Add($vulkanShortJunctionFailure[1])
foreach ($unused in 1..600) { $interveningVulkanShortJunctionFailure.Add('realistic CMake compile output') }
$interveningVulkanShortJunctionFailure.Add($vulkanShortJunctionFailure[2])
foreach ($unused in 1..600) { $interveningVulkanShortJunctionFailure.Add('realistic nested CMake output') }
$interveningVulkanShortJunctionFailure.Add($vulkanShortJunctionFailure[3])
foreach ($unused in 1..600) { $interveningVulkanShortJunctionFailure.Add('realistic CMake try-compile output') }
$interveningVulkanShortJunctionFailure.Add($vulkanShortJunctionFailure[4])
if (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure $interveningVulkanShortJunctionFailure.ToArray())) { throw 'Bounded Vulkan CMake classifier lost ordered markers amid realistic output.' }
foreach ($malformedVulkanShortJunctionFailure in @(
    @($vulkanShortJunctionFailure | Select-Object -Skip 1),
    @($vulkanShortJunctionFailure[1], $vulkanShortJunctionFailure[0], $vulkanShortJunctionFailure[4], $vulkanShortJunctionFailure[2], $vulkanShortJunctionFailure[3]),
    @($vulkanShortJunctionFailure[0], 'error: failed to run custom build command for `transcribe-cpp-sys v0.1.3', $vulkanShortJunctionFailure[2], $vulkanShortJunctionFailure[3], $vulkanShortJunctionFailure[4]),
    @('transcribe-cpp-sys: could not create short build junction C:\safe\tcs; building in OUT_DIR (unexpected suffix)', $vulkanShortJunctionFailure[1], $vulkanShortJunctionFailure[2], $vulkanShortJunctionFailure[3], $vulkanShortJunctionFailure[4]),
    @($vulkanShortJunctionFailure[0], $vulkanShortJunctionFailure[1], $vulkanShortJunctionFailure[2], $vulkanShortJunctionFailure[3], 'LINK : fatal error LNK1104: cannot open file ''CMakeFiles\cmTC_xyz.dir\intermediate.manifest'''),
    @('unrelated LNK1104')
)) {
    if (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure $malformedVulkanShortJunctionFailure) { throw 'Malformed Vulkan CMake signature was classified.' }
}
$overlongVulkanShortJunctionFailure = [System.Collections.Generic.List[object]]::new()
foreach ($unused in 1..2048) { $overlongVulkanShortJunctionFailure.Add('noise') }
foreach ($line in $vulkanShortJunctionFailure) { $overlongVulkanShortJunctionFailure.Add($line) }
if (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure $overlongVulkanShortJunctionFailure.ToArray()) { throw 'Overlong Vulkan CMake output was classified outside the bounded window.' }
$unboundTcsSuccessfulJunctionFailure = @(
    'error: failed to run custom build command for `transcribe-cpp-sys v0.1.3`',
    'CMake Warning in C:/safe/env/tcs/0123456789abcdef/build/e/src/vulkan-shaders-gen-build/CMakeFiles/CMakeScratch/TryCompile-Ab12Cd/CMakeLists.txt:',
    '  characters (see CMAKE_OBJECT_PATH_MAX). Object file',
    "LINK : fatal error LNK1104: cannot open file 'CMakeFiles\cmTC_1a2B3c.dir/intermediate.manifest'"
)
foreach ($diagnostic in @(
    ($unboundTcsSuccessfulJunctionFailure -join "`r`n"),
    ($unboundTcsSuccessfulJunctionFailure -join "`n")
)) {
    if (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure $diagnostic) {
        throw 'A free-standing tcs warning source was classified without a Cargo target.'
    }
}
$canonicalFixtureRoot = Join-Path ([IO.Path]::GetTempPath()) "scribe-canonical-retry-$([guid]::NewGuid().ToString('N'))"
try {
    New-Item -ItemType Directory -Path $canonicalFixtureRoot | Out-Null
    $canonicalClassifierRoot = Join-Path $canonicalFixtureRoot 'valid-target'
    $canonicalBuildEnvironment = Join-Path $canonicalFixtureRoot 'valid-environment'
    $canonicalCrateHash = 'ea4e9b75a8d2a9db'
    $canonicalShortOutToken = 'a8206a5e1a40df03'
    $validTopology = New-TestCanonicalRetryTopology $canonicalClassifierRoot $canonicalBuildEnvironment $canonicalCrateHash $canonicalShortOutToken
    $canonicalCargoTargetFailure = @(New-TestCanonicalCargoTargetFailure $canonicalClassifierRoot $canonicalCrateHash)
    $ephemeralWarningSource = Join-Path $validTopology.Out 'build\e\src\vulkan-shaders-gen-build\CMakeFiles\CMakeScratch\TryCompile-Ab12Cd\CMakeLists.txt'
    Assert-True (-not (Test-Path -LiteralPath $ephemeralWarningSource)) 'Canonical retry fixture unexpectedly depends on an ephemeral CMakeLists file.'

    $otherCanonicalClassifierRoot = Join-Path $canonicalFixtureRoot 'other-target'
    $emptyBuildEnvironment = Join-Path $canonicalFixtureRoot 'empty-environment'
    New-Item -ItemType Directory -Path $otherCanonicalClassifierRoot | Out-Null
    New-Item -ItemType Directory -Path $emptyBuildEnvironment | Out-Null

    $sameTokenTarget = Join-Path $canonicalFixtureRoot 'same-token-target'
    $sameTokenEnvironment = Join-Path $canonicalFixtureRoot 'same-token-environment'
    $null = New-TestCanonicalRetryTopology $sameTokenTarget $sameTokenEnvironment
    $sameTokenFailure = @(New-TestCanonicalCargoTargetFailure $sameTokenTarget)

    $reparseCanonicalClassifierRoot = Join-Path $canonicalFixtureRoot 'reparse-target'
    $reparseCanonicalClassifierOutside = Join-Path $canonicalFixtureRoot 'reparse-outside'
    $reparseBuildEnvironment = Join-Path $canonicalFixtureRoot 'reparse-environment'
    New-Item -ItemType Directory -Path $reparseCanonicalClassifierRoot | Out-Null
    New-Item -ItemType Directory -Path $reparseCanonicalClassifierOutside | Out-Null
    New-Item -ItemType Junction -Path (Join-Path $reparseCanonicalClassifierRoot 'release') -Target $reparseCanonicalClassifierOutside | Out-Null
    $null = New-TestCanonicalRetryTopology $reparseCanonicalClassifierRoot $reparseBuildEnvironment

    $substitutionTarget = Join-Path $canonicalFixtureRoot 'substitution-target'
    $substitutionEnvironment = Join-Path $canonicalFixtureRoot 'substitution-environment'
    $substitutionTopology = New-TestCanonicalRetryTopology $substitutionTarget $substitutionEnvironment
    $substitutionOutside = Join-Path $canonicalFixtureRoot 'substitution-outside'
    New-Item -ItemType Directory -Path $substitutionOutside | Out-Null
    Remove-Item -LiteralPath $substitutionTopology.Link -Force
    New-Item -ItemType Junction -Path $substitutionTopology.Link -Target $substitutionOutside | Out-Null

    $multipleTarget = Join-Path $canonicalFixtureRoot 'multiple-target'
    $multipleEnvironment = Join-Path $canonicalFixtureRoot 'multiple-environment'
    $multipleTopology = New-TestCanonicalRetryTopology $multipleTarget $multipleEnvironment
    New-Item -ItemType Junction -Path (Join-Path $multipleTopology.Tcs 'aaaaaaaaaaaaaaaa') -Target $multipleTopology.Out | Out-Null

    $wrongTypeTarget = Join-Path $canonicalFixtureRoot 'wrong-type-target'
    $wrongTypeEnvironment = Join-Path $canonicalFixtureRoot 'wrong-type-environment'
    $wrongTypeOut = Join-Path $wrongTypeTarget 'release\build\transcribe-cpp-sys-0123456789abcdef\out'
    New-Item -ItemType Directory -Path $wrongTypeOut -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $wrongTypeEnvironment 'tcs\0123456789abcdef') -Force | Out-Null

    $noncanonicalLeafTarget = Join-Path $canonicalFixtureRoot 'noncanonical-leaf-target'
    $noncanonicalLeafEnvironment = Join-Path $canonicalFixtureRoot 'noncanonical-leaf-environment'
    $noncanonicalLeafOut = Join-Path $noncanonicalLeafTarget 'release\build\transcribe-cpp-sys-0123456789abcdef\out'
    New-Item -ItemType Directory -Path $noncanonicalLeafOut -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $noncanonicalLeafEnvironment 'tcs') -Force | Out-Null
    New-Item -ItemType Junction -Path (Join-Path $noncanonicalLeafEnvironment 'tcs\A8206A5E1A40DF03') -Target $noncanonicalLeafOut | Out-Null

    $shortLeafTarget = Join-Path $canonicalFixtureRoot 'short-leaf-target'
    $shortLeafEnvironment = Join-Path $canonicalFixtureRoot 'short-leaf-environment'
    $shortLeafOut = Join-Path $shortLeafTarget 'release\build\transcribe-cpp-sys-0123456789abcdef\out'
    New-Item -ItemType Directory -Path $shortLeafOut -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $shortLeafEnvironment 'tcs') -Force | Out-Null
    New-Item -ItemType Junction -Path (Join-Path $shortLeafEnvironment 'tcs\a8206a5e1a40df0') -Target $shortLeafOut | Out-Null

    $longLeafTarget = Join-Path $canonicalFixtureRoot 'long-leaf-target'
    $longLeafEnvironment = Join-Path $canonicalFixtureRoot 'long-leaf-environment'
    $longLeafOut = Join-Path $longLeafTarget 'release\build\transcribe-cpp-sys-0123456789abcdef\out'
    New-Item -ItemType Directory -Path $longLeafOut -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $longLeafEnvironment 'tcs') -Force | Out-Null
    New-Item -ItemType Junction -Path (Join-Path $longLeafEnvironment 'tcs\a8206a5e1a40df030') -Target $longLeafOut | Out-Null

    $wrongOutTarget = Join-Path $canonicalFixtureRoot 'wrong-out-target'
    $wrongOutEnvironment = Join-Path $canonicalFixtureRoot 'wrong-out-environment'
    $wrongExpectedOut = Join-Path $wrongOutTarget 'release\build\transcribe-cpp-sys-0123456789abcdef\out'
    $wrongActualOut = Join-Path $canonicalFixtureRoot 'wrong-actual-out'
    New-Item -ItemType Directory -Path $wrongExpectedOut -Force | Out-Null
    New-Item -ItemType Directory -Path $wrongActualOut | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $wrongOutEnvironment 'tcs') -Force | Out-Null
    New-Item -ItemType Junction -Path (Join-Path $wrongOutEnvironment 'tcs\0123456789abcdef') -Target $wrongActualOut | Out-Null

    $reparseTcsTarget = Join-Path $canonicalFixtureRoot 'reparse-tcs-target'
    $reparseTcsEnvironment = Join-Path $canonicalFixtureRoot 'reparse-tcs-environment'
    $reparseTcsOutside = Join-Path $canonicalFixtureRoot 'reparse-tcs-outside'
    $reparseTcsOut = Join-Path $reparseTcsTarget 'release\build\transcribe-cpp-sys-0123456789abcdef\out'
    New-Item -ItemType Directory -Path $reparseTcsOut -Force | Out-Null
    New-Item -ItemType Directory -Path $reparseTcsEnvironment | Out-Null
    New-Item -ItemType Directory -Path $reparseTcsOutside | Out-Null
    New-Item -ItemType Junction -Path (Join-Path $reparseTcsEnvironment 'tcs') -Target $reparseTcsOutside | Out-Null
    New-Item -ItemType Junction -Path (Join-Path $reparseTcsOutside '0123456789abcdef') -Target $reparseTcsOut | Out-Null

    $capturedCanonicalCargoTargetFailure = [Collections.Generic.List[object]]::new()
    foreach ($index in 1..157) {
        $line = switch ($index) {
            4 { $canonicalCargoTargetFailure[0] }
            62 { $canonicalCargoTargetFailure[1] }
            81 { $canonicalCargoTargetFailure[2] }
            129 { $canonicalCargoTargetFailure[3] }
            default { 'sanitized canonical-target Cargo/CMake diagnostic output' }
        }
        $capturedCanonicalCargoTargetFailure.Add($line)
    }
    foreach ($diagnostic in @(
        ($capturedCanonicalCargoTargetFailure -join "`r`n"),
        ($capturedCanonicalCargoTargetFailure -join "`n")
    )) {
        Assert-True (
            Test-ScribeGpuWorkerKnownCmakeBootstrapFailure `
                -Output $diagnostic `
                -CargoTarget $canonicalClassifierRoot `
                -BuildEnvironment $canonicalBuildEnvironment
        ) 'Full captured-order canonical Cargo-target CMake diagnostic was not classified.'
    }
    foreach ($diagnostic in @(
        ($sameTokenFailure -join "`r`n"),
        ($sameTokenFailure -join "`n")
    )) {
        Assert-True (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure `
            -Output $diagnostic `
            -CargoTarget $sameTokenTarget `
            -BuildEnvironment $sameTokenEnvironment) 'Same-token canonical Cargo-target CMake diagnostic was not classified.'
    }
    foreach ($topology in @(
        @($canonicalClassifierRoot, $canonicalBuildEnvironment),
        @($otherCanonicalClassifierRoot, $emptyBuildEnvironment)
    )) {
        Assert-True (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure `
            -Output $unboundTcsSuccessfulJunctionFailure `
            -CargoTarget $topology[0] `
            -BuildEnvironment $topology[1])) 'A free-standing tcs warning source was classified with unrelated active roots.'
    }

    $reorderedCanonicalCargoTargetFailure = [Collections.Generic.List[object]]::new($capturedCanonicalCargoTargetFailure)
    $reorderedCanonicalCargoTargetFailure[61] = $canonicalCargoTargetFailure[2]
    $reorderedCanonicalCargoTargetFailure[80] = $canonicalCargoTargetFailure[1]
    Assert-True (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure `
        -Output ($reorderedCanonicalCargoTargetFailure -join "`r`n") `
        -CargoTarget $canonicalClassifierRoot `
        -BuildEnvironment $canonicalBuildEnvironment)) 'Reordered canonical Cargo-target diagnostic was classified.'

    foreach ($missingIndex in @(0, 1, 2, 3)) {
        $missingStep = @($canonicalCargoTargetFailure | Where-Object { $_ -cne $canonicalCargoTargetFailure[$missingIndex] })
        Assert-True (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure `
            -Output ($missingStep -join "`n") `
            -CargoTarget $canonicalClassifierRoot `
            -BuildEnvironment $canonicalBuildEnvironment)) "Canonical Cargo-target diagnostic missing step $missingIndex was classified."
    }
    Assert-True (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure `
        -Output $canonicalCargoTargetFailure `
        -CargoTarget $otherCanonicalClassifierRoot `
        -BuildEnvironment $canonicalBuildEnvironment)) 'A canonical warning from a different Cargo target was classified.'
    Assert-True (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure `
        -Output $canonicalCargoTargetFailure `
        -CargoTarget $canonicalClassifierRoot `
        -BuildEnvironment $emptyBuildEnvironment)) 'A canonical warning with a missing tcs inventory was classified.'
    Assert-True (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure `
        -Output $canonicalCargoTargetFailure)) 'A canonical Cargo-target warning was classified without its target identity.'
    $traversalWarningSource = "$($canonicalClassifierRoot.Replace('\', '/'))/release/build/../build/transcribe-cpp-sys-0123456789abcdef/out/build/e/src/vulkan-shaders-gen-build/CMakeFiles/CMakeScratch/TryCompile-Ab12Cd/CMakeLists.txt"
    foreach ($malformedCanonicalCargoTargetFailure in @(
        @('error: failed to run custom build command for `transcribe-cpp-sys v0.1.4`', $canonicalCargoTargetFailure[1], $canonicalCargoTargetFailure[2], $canonicalCargoTargetFailure[3]),
        @(New-TestCanonicalCargoTargetFailure $canonicalClassifierRoot '0123456789abcde'),
        @(New-TestCanonicalCargoTargetFailure $canonicalClassifierRoot '0123456789abcdef' 'TryCompile-' ),
        @(New-TestCanonicalCargoTargetFailure $canonicalClassifierRoot '0123456789abcdef' ('TryCompile-' + ('a' * 65))),
        @(New-TestCanonicalCargoTargetFailure $canonicalClassifierRoot '0123456789abcdef' 'TryCompile-Ab12Cd' 'debug'),
        @($canonicalCargoTargetFailure[0], 'CMake Warning in release/build/transcribe-cpp-sys-0123456789abcdef/out/build/e/src/vulkan-shaders-gen-build/CMakeFiles/CMakeScratch/TryCompile-Ab12Cd/CMakeLists.txt:', $canonicalCargoTargetFailure[2], $canonicalCargoTargetFailure[3]),
        @($canonicalCargoTargetFailure[0], "CMake Warning in ${traversalWarningSource}:", $canonicalCargoTargetFailure[2], $canonicalCargoTargetFailure[3]),
        @($canonicalCargoTargetFailure[0], $canonicalCargoTargetFailure[1].Replace('transcribe-cpp-sys-', 'other-sys-'), $canonicalCargoTargetFailure[2], $canonicalCargoTargetFailure[3]),
        @($canonicalCargoTargetFailure[0], $canonicalCargoTargetFailure[1].Replace('vulkan-shaders-gen-build', 'cuda-shaders-gen-build'), $canonicalCargoTargetFailure[2], $canonicalCargoTargetFailure[3]),
        @($canonicalCargoTargetFailure[0], $canonicalCargoTargetFailure[1], '  characters (see CMAKE_NINJA_FORCE_RESPONSE_FILE). Object file', $canonicalCargoTargetFailure[3]),
        @($canonicalCargoTargetFailure[0], $canonicalCargoTargetFailure[1], 'unrelated note mentioning CMAKE_OBJECT_PATH_MAX', $canonicalCargoTargetFailure[3]),
        @($canonicalCargoTargetFailure[0], $canonicalCargoTargetFailure[1], $canonicalCargoTargetFailure[2], "LINK : fatal error LNK1104: cannot open file 'unrelated.manifest'"),
        @($canonicalCargoTargetFailure[0], $canonicalCargoTargetFailure[1], $canonicalCargoTargetFailure[2], "LINK : fatal error LNK1104: cannot open file 'CMakeFiles\cmTC_1a2B3c.dir/intermediate.pdb'"),
        @($canonicalCargoTargetFailure[0], $canonicalCargoTargetFailure[1], $canonicalCargoTargetFailure[2], "LINK : fatal error LNK1104: cannot open file 'CMakeFiles\cmTC_1a2B3c.dir\intermediate.manifest'"),
        @($canonicalCargoTargetFailure[0], $canonicalCargoTargetFailure[1], $canonicalCargoTargetFailure[2], "LINK : fatal error LNK1104: cannot open file 'CMakeFiles/cmTC_1a2B3c.dir/intermediate.manifest'"),
        @($canonicalCargoTargetFailure[0], $canonicalCargoTargetFailure[1], $canonicalCargoTargetFailure[2], "LINK : fatal error LNK1104: cannot open file 'CMakeFiles\cmTC_1a2B3c.dir/../intermediate.manifest'"),
        @($canonicalCargoTargetFailure[0], $canonicalCargoTargetFailure[1], $canonicalCargoTargetFailure[2], "LINK : fatal error LNK1104: cannot open file 'CMakeFiles\cmTC_$('a' * 65).dir/intermediate.manifest'"),
        @($canonicalCargoTargetFailure[0], $canonicalCargoTargetFailure[1], $canonicalCargoTargetFailure[2], "link : fatal error LNK1104: cannot open file 'CMakeFiles\cmTC_1a2B3c.dir/intermediate.manifest'"),
        @($canonicalCargoTargetFailure[0], $canonicalCargoTargetFailure[1], $canonicalCargoTargetFailure[2], "unexpected prefix LINK : fatal error LNK1104: cannot open file 'CMakeFiles\cmTC_1a2B3c.dir/intermediate.manifest'"),
        @($canonicalCargoTargetFailure[0], $vulkanShortJunctionFailure[0], $canonicalCargoTargetFailure[1], $canonicalCargoTargetFailure[2], $canonicalCargoTargetFailure[3])
    )) {
        Assert-True (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure `
            -Output ($malformedCanonicalCargoTargetFailure -join "`r`n") `
            -CargoTarget $canonicalClassifierRoot `
            -BuildEnvironment $canonicalBuildEnvironment)) 'Malformed canonical Cargo-target signature was classified.'
    }

    foreach ($invalidTopology in @(
        @($reparseCanonicalClassifierRoot, $reparseBuildEnvironment, 'reparse OUT_DIR'),
        @($substitutionTarget, $substitutionEnvironment, 'substituted junction target'),
        @($multipleTarget, $multipleEnvironment, 'multiple tcs inventory'),
        @($wrongTypeTarget, $wrongTypeEnvironment, 'wrong-type tcs entry'),
        @($noncanonicalLeafTarget, $noncanonicalLeafEnvironment, 'noncanonical tcs leaf'),
        @($shortLeafTarget, $shortLeafEnvironment, '15-character lowercase-hex tcs leaf'),
        @($longLeafTarget, $longLeafEnvironment, '17-character lowercase-hex tcs leaf'),
        @($wrongOutTarget, $wrongOutEnvironment, 'wrong OUT_DIR junction target'),
        @($reparseTcsTarget, $reparseTcsEnvironment, 'reparse tcs inventory')
    )) {
        $invalidTopologyDiagnostic = @(New-TestCanonicalCargoTargetFailure $invalidTopology[0])
        Assert-True (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure `
            -Output $invalidTopologyDiagnostic `
            -CargoTarget $invalidTopology[0] `
            -BuildEnvironment $invalidTopology[1])) "Canonical diagnostic with $($invalidTopology[2]) was classified."
    }

    $canonicalFailure = [ScribeGpuWorkerNativeProcessFailure]::new(
        'SENTINEL-EXCEPTION C:\assessment-secret\crate-token', 17,
        ($canonicalCargoTargetFailure -join "`n"), '', $false
    )
    $canonicalRetryEligible = Test-ScribeGpuWorkerKnownCmakeBootstrapFailure `
        -Output @(Get-ScribeGpuWorkerNativeProcessRetryDiagnostic $canonicalFailure) `
        -CargoTarget $canonicalClassifierRoot `
        -BuildEnvironment $canonicalBuildEnvironment
    $canonicalAssessment = Get-ScribeGpuWorkerCmakeRetryAssessment `
        $canonicalFailure $canonicalRetryEligible $canonicalClassifierRoot $canonicalBuildEnvironment
    $expectedAssessmentProperties = @(
        'schema_version', 'assessment_status', 'failure_kind', 'exit_code',
        'capture_overflow', 'retry_eligible', 'diagnostic_order', 'stdout',
        'stderr', 'combined', 'topology_rejection_stage'
    ) | Sort-Object
    Assert-True ((@($canonicalAssessment.PSObject.Properties.Name | Sort-Object) -join ',') -ceq ($expectedAssessmentProperties -join ',')) 'CMake retry assessment schema changed.'
    Assert-True ($canonicalAssessment.schema_version -eq 1 -and
        $canonicalAssessment.assessment_status -ceq 'evaluated' -and
        $canonicalAssessment.failure_kind -ceq 'native_process_failure' -and
        $canonicalAssessment.exit_code -eq 17 -and
        -not $canonicalAssessment.capture_overflow -and
        $canonicalAssessment.retry_eligible -and
        $canonicalAssessment.diagnostic_order -ceq 'stdout_then_stderr' -and
        $canonicalAssessment.topology_rejection_stage -ceq 'accepted') 'Accepted CMake retry assessment did not report the fixed diagnostic metadata.'
    Assert-True ($canonicalAssessment.stdout.line_count -eq 4 -and
        $canonicalAssessment.stderr.line_count -eq 0 -and
        $canonicalAssessment.combined.crate_count -eq 1 -and
        $canonicalAssessment.combined.crate_first -eq 1 -and
        $canonicalAssessment.combined.successful_link_last -eq 4) 'CMake retry assessment lost bounded marker positions.'
    $assessmentJson = ConvertTo-ScribeGpuWorkerFixtureCmakeRetryAssessmentJson $canonicalAssessment
    Assert-True ($assessmentJson.Length -le 16384) 'CMake retry assessment JSON exceeded its maximum size.'
    Assert-ScribeFixtureCmakeRetryAssessmentJson $assessmentJson
    Assert-ScribeFixtureCmakeRetryAssessmentDoesNotContain $assessmentJson @(
        'SENTINEL-EXCEPTION C:\assessment-secret\crate-token',
        $canonicalClassifierRoot,
        $canonicalClassifierRoot.Replace('\', '/'),
        $canonicalCrateHash,
        $canonicalShortOutToken,
        'C:', '\', '/', 'CMake Warning in'
    )

    $malformedAssessmentSentinels = @(
        'SENTINEL-MALFORMED-ASSESSMENT',
        'C:\malformed-assessment\private',
        '0123456789abcdef',
        'fedcba9876543210',
        'C:', '\', '/'
    )
    $malformedAssessments = [System.Collections.Generic.List[object]]::new()
    $malformedAssessments.Add('SENTINEL-MALFORMED-ASSESSMENT C:\malformed-assessment\private')
    $malformed = Copy-ScribeFixtureCmakeRetryAssessmentForTest $canonicalAssessment
    $malformed.PSObject.Properties.Remove('schema_version')
    $malformedAssessments.Add($malformed)
    foreach ($schemaVersion in @('1', [long]1, 2)) {
        $malformed = Copy-ScribeFixtureCmakeRetryAssessmentForTest $canonicalAssessment
        $malformed.schema_version = $schemaVersion
        $malformedAssessments.Add($malformed)
    }
    $malformed = Copy-ScribeFixtureCmakeRetryAssessmentForTest $canonicalAssessment
    $malformed.retry_eligible = 'true'
    $malformedAssessments.Add($malformed)
    $malformed = Copy-ScribeFixtureCmakeRetryAssessmentForTest $canonicalAssessment
    $malformed | Add-Member -NotePropertyName unexpected_root -NotePropertyValue 'SENTINEL-MALFORMED-ASSESSMENT C:\malformed-assessment\private'
    $malformedAssessments.Add($malformed)
    $malformed = Copy-ScribeFixtureCmakeRetryAssessmentForTest $canonicalAssessment
    $malformed.stdout = 'SENTINEL-MALFORMED-ASSESSMENT C:\malformed-assessment\private'
    $malformedAssessments.Add($malformed)
    $malformed = Copy-ScribeFixtureCmakeRetryAssessmentForTest $canonicalAssessment
    $malformed.stdout | Add-Member -NotePropertyName unexpected_stream -NotePropertyValue 'SENTINEL-MALFORMED-ASSESSMENT C:\malformed-assessment\private'
    $malformedAssessments.Add($malformed)
    foreach ($countValue in @([long]0, -1, 2049)) {
        $malformed = Copy-ScribeFixtureCmakeRetryAssessmentForTest $canonicalAssessment
        $malformed.stdout.line_count = $countValue
        $malformedAssessments.Add($malformed)
    }
    $malformed = Copy-ScribeFixtureCmakeRetryAssessmentForTest $canonicalAssessment
    $malformed.stdout.crate_count = [long]1
    $malformedAssessments.Add($malformed)
    foreach ($positionValue in @([long]1, 0, 2049)) {
        $malformed = Copy-ScribeFixtureCmakeRetryAssessmentForTest $canonicalAssessment
        $malformed.stdout.crate_first = $positionValue
        $malformedAssessments.Add($malformed)
    }
    foreach ($malformedAssessment in $malformedAssessments) {
        Assert-ScribeFixtureCmakeRetryAssessmentUnavailable $malformedAssessment $malformedAssessmentSentinels
    }

    $nonNativeAssessment = Get-ScribeGpuWorkerCmakeRetryAssessment ([InvalidOperationException]::new('SENTINEL-NON-NATIVE')) $false $canonicalClassifierRoot $canonicalBuildEnvironment
    $overflowAssessment = Get-ScribeGpuWorkerCmakeRetryAssessment ([ScribeGpuWorkerNativeProcessFailure]::new('SENTINEL-OVERFLOW', 23, 'SENTINEL', '', $true)) $false $canonicalClassifierRoot $canonicalBuildEnvironment
    $overlongAssessment = Get-ScribeGpuWorkerCmakeRetryAssessment ([ScribeGpuWorkerNativeProcessFailure]::new('SENTINEL-OVERLONG', 29, ('x' * 1025), '', $false)) $false $canonicalClassifierRoot $canonicalBuildEnvironment
    Assert-True ($nonNativeAssessment.assessment_status -ceq 'not_evaluated' -and
        $nonNativeAssessment.failure_kind -ceq 'not_native_process_failure' -and
        $overflowAssessment.assessment_status -ceq 'not_evaluated' -and
        $overflowAssessment.failure_kind -ceq 'native_process_capture_overflow' -and
        $overlongAssessment.assessment_status -ceq 'not_evaluated') 'Invalid, overflow, or overlong retry evidence was assessed.'
    foreach ($json in @(
        (ConvertTo-ScribeGpuWorkerFixtureCmakeRetryAssessmentJson $nonNativeAssessment),
        (ConvertTo-ScribeGpuWorkerFixtureCmakeRetryAssessmentJson $overflowAssessment),
        (ConvertTo-ScribeGpuWorkerFixtureCmakeRetryAssessmentJson $overlongAssessment)
    )) {
        Assert-ScribeFixtureCmakeRetryAssessmentJson $json
        Assert-ScribeFixtureCmakeRetryAssessmentDoesNotContain $json @('SENTINEL', 'C:', '\', '/')
    }

    $splitAssessmentCases = @(
        [pscustomobject]@{ Stdout = ($legacyOsError267CmakeBootstrapFailure -join "`n"); Stderr = ''; Expected = $true },
        [pscustomobject]@{ Stdout = ''; Stderr = ($legacyOsError267CmakeBootstrapFailure -join "`n"); Expected = $true },
        [pscustomobject]@{ Stdout = ($vulkanShortJunctionFailure[0..1] -join "`n"); Stderr = ($vulkanShortJunctionFailure[2..4] -join "`n"); Expected = $true },
        [pscustomobject]@{ Stdout = ($vulkanShortJunctionFailure[2..4] -join "`n"); Stderr = ($vulkanShortJunctionFailure[0..1] -join "`n"); Expected = $false }
    )
    foreach ($case in $splitAssessmentCases) {
        $failure = [ScribeGpuWorkerNativeProcessFailure]::new('SENTINEL-SPLIT', 17, $case.Stdout, $case.Stderr, $false)
        $eligible = Test-ScribeGpuWorkerKnownCmakeBootstrapFailure @(Get-ScribeGpuWorkerNativeProcessRetryDiagnostic $failure)
        $assessment = Get-ScribeGpuWorkerCmakeRetryAssessment $failure $eligible $canonicalClassifierRoot $canonicalBuildEnvironment
        Assert-True ($eligible -eq $case.Expected -and $assessment.retry_eligible -eq $eligible -and
            $assessment.diagnostic_order -ceq 'stdout_then_stderr') 'CMake retry assessment did not preserve deterministic stream ordering.'
    }

    $topologyStages = @(
        @('relative-cargo-target', $canonicalBuildEnvironment, $canonicalCrateHash, 'invalid_input'),
        @((Join-Path $canonicalFixtureRoot 'missing-cargo-target'), $canonicalBuildEnvironment, $canonicalCrateHash, 'cargo_target_not_physical'),
        @($canonicalClassifierRoot, (Join-Path $canonicalFixtureRoot 'missing-build-environment'), $canonicalCrateHash, 'build_environment_not_physical'),
        @($canonicalClassifierRoot, $canonicalBuildEnvironment, $canonicalCrateHash, 'accepted'),
        @($otherCanonicalClassifierRoot, $canonicalBuildEnvironment, $canonicalCrateHash, 'out_directory_not_physical'),
        @($canonicalClassifierRoot, $emptyBuildEnvironment, $canonicalCrateHash, 'tcs_root_not_physical'),
        @($reparseCanonicalClassifierRoot, $reparseBuildEnvironment, '0123456789abcdef', 'out_directory_not_physical'),
        @($substitutionTarget, $substitutionEnvironment, '0123456789abcdef', 'junction_target_mismatch'),
        @($multipleTarget, $multipleEnvironment, '0123456789abcdef', 'tcs_entry_count_invalid'),
        @($wrongTypeTarget, $wrongTypeEnvironment, '0123456789abcdef', 'tcs_entry_not_junction'),
        @($noncanonicalLeafTarget, $noncanonicalLeafEnvironment, '0123456789abcdef', 'tcs_leaf_invalid'),
        @($shortLeafTarget, $shortLeafEnvironment, '0123456789abcdef', 'tcs_leaf_invalid'),
        @($longLeafTarget, $longLeafEnvironment, '0123456789abcdef', 'tcs_leaf_invalid'),
        @($wrongOutTarget, $wrongOutEnvironment, '0123456789abcdef', 'junction_target_mismatch'),
        @($reparseTcsTarget, $reparseTcsEnvironment, '0123456789abcdef', 'tcs_root_not_physical')
    )
    foreach ($topologyStage in $topologyStages) {
        $observedTopologyStage = Get-ScribeGpuWorkerCmakeRetryTopologyObservation $topologyStage[0] $topologyStage[1] $topologyStage[2]
        Assert-True ($observedTopologyStage -ceq $topologyStage[3]) "CMake retry topology observer stage changed: expected $($topologyStage[3]), observed $observedTopologyStage."
    }
    function Invoke-TestTopologyObserverFailure([string]$CargoTarget, [string]$BuildEnvironment, [string]$CrateHash) {
        function Get-ChildItem { throw 'synthetic observer failure' }
        return Get-ScribeGpuWorkerCmakeRetryTopologyObservation $CargoTarget $BuildEnvironment $CrateHash
    }
    Assert-True ((Invoke-TestTopologyObserverFailure $canonicalClassifierRoot $canonicalBuildEnvironment $canonicalCrateHash) -ceq 'observer_failure') 'CMake retry topology observer did not fail closed.'
    $originalGetPhysicalDirectory = ${function:Get-ScribeGpuWorkerPhysicalDirectory}
    function Invoke-TestTopologyPhysicalDirectoryStage(
        [ValidateSet('out_directory_mismatch', 'tcs_root_mismatch', 'junction_target_not_physical')]
        [string]$ExpectedStage,
        [string]$CargoTarget,
        [string]$BuildEnvironment,
        [string]$CrateHash,
        [string]$MismatchFullName,
        [scriptblock]$OriginalGetPhysicalDirectory
    ) {
        function Get-ScribeGpuWorkerPhysicalDirectory([string]$Path, [string]$Label) {
            if ($ExpectedStage -ceq 'out_directory_mismatch' -and $Label -ceq 'Retry assessment transcribe-cpp OUT_DIR') {
                return [pscustomobject]@{ FullName = $MismatchFullName }
            }
            if ($ExpectedStage -ceq 'tcs_root_mismatch' -and $Label -ceq 'Retry assessment tcs inventory') {
                return [pscustomobject]@{ FullName = $MismatchFullName }
            }
            if ($ExpectedStage -ceq 'junction_target_not_physical' -and $Label -ceq 'Retry assessment junction target') {
                throw 'synthetic non-physical junction target'
            }
            return & $OriginalGetPhysicalDirectory $Path $Label
        }
        return Get-ScribeGpuWorkerCmakeRetryTopologyObservation $CargoTarget $BuildEnvironment $CrateHash
    }
    foreach ($mockedTopologyStage in @(
        @('out_directory_mismatch', (Join-Path $canonicalFixtureRoot 'observer-out-mismatch')),
        @('tcs_root_mismatch', (Join-Path $canonicalFixtureRoot 'observer-tcs-mismatch')),
        @('junction_target_not_physical', '')
    )) {
        $observedTopologyStage = Invoke-TestTopologyPhysicalDirectoryStage `
            $mockedTopologyStage[0] $canonicalClassifierRoot $canonicalBuildEnvironment $canonicalCrateHash `
            $mockedTopologyStage[1] $originalGetPhysicalDirectory
        Assert-True ($observedTopologyStage -ceq $mockedTopologyStage[0]) "CMake retry topology observer stage changed: expected $($mockedTopologyStage[0]), observed $observedTopologyStage."
    }
    Assert-True (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure `
        -Output $canonicalCargoTargetFailure `
        -CargoTarget $canonicalClassifierRoot `
        -BuildEnvironment $canonicalBuildEnvironment) 'Diagnostic-only topology stage tests changed authoritative retry classification.'

    $overlongCanonicalCargoTargetFailure = [Collections.Generic.List[object]]::new()
    foreach ($unused in 1..2048) { $overlongCanonicalCargoTargetFailure.Add('noise') }
    foreach ($line in $canonicalCargoTargetFailure) { $overlongCanonicalCargoTargetFailure.Add($line) }
    Assert-True (-not (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure `
        -Output $overlongCanonicalCargoTargetFailure.ToArray() `
        -CargoTarget $canonicalClassifierRoot `
        -BuildEnvironment $canonicalBuildEnvironment)) 'Overlong canonical Cargo-target output was classified.'
}
finally {
    Remove-Item -LiteralPath $canonicalFixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
}
$builderTokens = $null
$builderParseErrors = $null
$builderAst = [System.Management.Automation.Language.Parser]::ParseFile(
    $buildScript,
    [ref]$builderTokens,
    [ref]$builderParseErrors
)
Assert-True ($builderParseErrors.Count -eq 0) 'Builder source could not be parsed for native-process retry diagnostics.'
$nativeProcessFunction = $builderAst.Find({
    param($Ast)
    $Ast -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
    $Ast.Name -ceq 'Invoke-NativeProcess'
}, $true)
$retryDiagnosticFunction = $builderAst.Find({
    param($Ast)
    $Ast -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
    $Ast.Name -ceq 'Get-NativeProcessRetryDiagnostic'
}, $true)
$nativeBaselineTopologyFunction = $builderAst.Find({
    param($Ast)
    $Ast -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
    $Ast.Name -ceq 'Get-ValidatedGpuWorkerNativeBuildEvidenceRoot'
}, $true)
$environmentStateFunction = $builderAst.Find({
    param($Ast)
    $Ast -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
    $Ast.Name -ceq 'Get-ProcessEnvironmentState'
}, $true)
$restoreEnvironmentFunction = $builderAst.Find({
    param($Ast)
    $Ast -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
    $Ast.Name -ceq 'Restore-ProcessEnvironment'
}, $true)
$normalizedFullPathFunction = $builderAst.Find({
    param($Ast)
    $Ast -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
    $Ast.Name -ceq 'Get-NormalizedFullPath'
}, $true)
$removeStagingFunction = $builderAst.Find({
    param($Ast)
    $Ast -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
    $Ast.Name -ceq 'Remove-GpuWorkerPackStaging'
}, $true)
Assert-True (
    $null -ne $nativeProcessFunction -and $null -ne $retryDiagnosticFunction -and
    $null -ne $nativeBaselineTopologyFunction -and $null -ne $environmentStateFunction -and
    $null -ne $restoreEnvironmentFunction -and $null -ne $normalizedFullPathFunction -and
    $null -ne $removeStagingFunction
) 'Builder lost the CPU baseline topology or environment-restoration helpers.'
. ([scriptblock]::Create($nativeBaselineTopologyFunction.Extent.Text))
. ([scriptblock]::Create($environmentStateFunction.Extent.Text))
. ([scriptblock]::Create($restoreEnvironmentFunction.Extent.Text))
. ([scriptblock]::Create($normalizedFullPathFunction.Extent.Text))
. ([scriptblock]::Create($removeStagingFunction.Extent.Text))
$nativeProcessParameterNames = @($nativeProcessFunction.Parameters | ForEach-Object {
    $_.Name.VariablePath.UserPath
})
Assert-True ($nativeProcessParameterNames -contains 'WorkingDirectory') 'Builder native-process wrapper lost its optional working-directory parameter.'
$builderCargoCalls = @($builderAst.FindAll({
    param($Ast)
    if ($Ast -isnot [System.Management.Automation.Language.CommandAst] -or
        $Ast.GetCommandName() -cne 'Invoke-NativeProcess') {
        return $false
    }
    return @($Ast.CommandElements | Where-Object {
        $_.Extent.Text -ceq '$cargo'
    }).Count -eq 1
}, $true))
Assert-True ($builderCargoCalls.Count -eq 3) 'Builder no longer has exactly the three source-bound Cargo invocations.'
foreach ($builderCargoCall in $builderCargoCalls) {
    Assert-True (
        $builderCargoCall.Extent.Text.Contains('-WorkingDirectory $repositoryRoot')
    ) 'A GPU worker Cargo invocation is not bound to the verified repository root.'
}
$captureOverflowOptIn = 'AllowDiagnosticCaptureOverflowOnSuccessWithUnusedOutput'
$captureOverflowOptInCalls = @($builderAst.FindAll({
    param($Ast)
    if ($Ast -isnot [System.Management.Automation.Language.CommandAst] -or
        $Ast.GetCommandName() -cne 'Invoke-NativeProcess') {
        return $false
    }
    return @($Ast.CommandElements | Where-Object {
        $_ -is [System.Management.Automation.Language.CommandParameterAst] -and
        $_.ParameterName -ceq $captureOverflowOptIn
    }).Count -eq 1
}, $true))
Assert-True ($captureOverflowOptInCalls.Count -eq 1) 'Diagnostic capture overflow opt-in must annotate exactly one native-process invocation.'
Assert-True (
    $captureOverflowOptInCalls[0].Extent.Text.Contains("'--bin', 'scribe-worker-pack-tool'") -and
    $captureOverflowOptInCalls[0].Extent.Text.Contains("'Worker-pack authoring tool build failed.'")
) 'Diagnostic capture overflow opt-in escaped the unused-output worker-pack authoring-tool cargo build.'
$workerBuildRetryStatements = @($builderAst.FindAll({
    param($Ast)
    $Ast -is [System.Management.Automation.Language.TryStatementAst] -and
    $Ast.Extent.Text.Contains('Test-ScribeGpuWorkerKnownCmakeBootstrapFailure') -and
    $Ast.Extent.Text.Contains('Enable-ValidatedCmakeBuildJunction')
}, $true) | Sort-Object { $_.Extent.Text.Length })
Assert-True ($workerBuildRetryStatements.Count -ge 1) 'Builder lost the validated worker-build retry wrapper.'
$workerBuildRetryStatement = $workerBuildRetryStatements[0]
Assert-True ($workerBuildRetryStatement.Extent.Text -cnotmatch 'while\s*\(') 'Worker-build retry wrapper became an unbounded retry loop.'
Assert-True (-not $workerBuildRetryStatement.Extent.Text.Contains($captureOverflowOptIn)) 'Worker-build retry path gained diagnostic capture overflow tolerance.'

function Write-TestGpuNativeBaselineEvidence([string]$NativeRoot, [string]$GeneratedFlags = "C_FLAGS =`r`nCXX_FLAGS =`r`n") {
    $cache = @(
        'TRANSCRIBE_X86_CONSERVATIVE:BOOL=ON',
        'TRANSCRIBE_GGML_BACKEND_DL:BOOL=OFF',
        'GGML_NATIVE:BOOL=OFF',
        'GGML_BACKEND_DL:BOOL=OFF',
        'GGML_OPENMP:BOOL=OFF',
        'GGML_CPU_ALL_VARIANTS:BOOL=OFF',
        'GGML_SSE42:BOOL=OFF',
        'GGML_AVX:BOOL=OFF',
        'GGML_AVX_VNNI:BOOL=OFF',
        'GGML_AVX2:BOOL=OFF',
        'GGML_BMI2:BOOL=OFF',
        'GGML_FMA:BOOL=OFF',
        'GGML_F16C:BOOL=OFF',
        'GGML_AVX512:BOOL=OFF',
        'GGML_AVX512_VBMI:BOOL=OFF',
        'GGML_AVX512_VNNI:BOOL=OFF',
        'GGML_AVX512_BF16:BOOL=OFF',
        'CMAKE_C_FLAGS:STRING=',
        'CMAKE_CXX_FLAGS:STRING=',
        'CMAKE_C_FLAGS_RELEASE:STRING=',
        'CMAKE_CXX_FLAGS_RELEASE:STRING=',
        'CMAKE_GENERATOR:INTERNAL=NMake Makefiles'
    ) -join "`r`n"
    [IO.File]::WriteAllText(
        (Join-Path $NativeRoot 'CMakeCache.txt'),
        $cache + "`r`n",
        [Text.UTF8Encoding]::new($false)
    )
    $flagsPath = Join-Path $NativeRoot 'ggml\src\CMakeFiles\ggml-cpu.dir\flags.make'
    New-Item -ItemType Directory -Path (Split-Path -Parent $flagsPath) -Force | Out-Null
    [IO.File]::WriteAllText($flagsPath, $GeneratedFlags, [Text.UTF8Encoding]::new($false))
}

$nativeBaselineFixtureRoot = Join-Path ([IO.Path]::GetTempPath()) "scribe-gpu-native-baseline-$([guid]::NewGuid().ToString('N'))"
try {
    $physicalCargoTarget = Join-Path $nativeBaselineFixtureRoot 'cargo'
    $physicalEnvironment = Join-Path $nativeBaselineFixtureRoot 'environment'
    $physicalNativeRoot = Join-Path $physicalCargoTarget 'release\build\transcribe-cpp-sys-0123456789abcdef\out\build'
    $scriptOnlyCrate = Join-Path $physicalCargoTarget 'release\build\transcribe-cpp-sys-fedcba9876543210'
    New-Item -ItemType Directory -Path $physicalNativeRoot -Force | Out-Null
    New-Item -ItemType Directory -Path $scriptOnlyCrate -Force | Out-Null
    New-Item -ItemType Directory -Path $physicalEnvironment | Out-Null
    Write-TestGpuNativeBaselineEvidence $physicalNativeRoot
    $observedPhysicalRoot = Get-ValidatedGpuWorkerNativeBuildEvidenceRoot $physicalEnvironment $physicalCargoTarget
    Assert-True ($observedPhysicalRoot -ceq (Get-Item -LiteralPath $physicalNativeRoot -Force).FullName) 'GPU CPU baseline adapter did not bind the physical native root.'
    Assert-WindowsCpuWorkerBaselineNativeBuildEvidence $observedPhysicalRoot

    Remove-Item -LiteralPath (Join-Path $physicalNativeRoot 'CMakeCache.txt') -Force
    $missingCacheRejected = $false
    try { Assert-WindowsCpuWorkerBaselineNativeBuildEvidence $observedPhysicalRoot } catch { $missingCacheRejected = $true }
    Assert-True $missingCacheRejected 'GPU CPU baseline accepted missing CMake evidence before pack authoring.'
    Write-TestGpuNativeBaselineEvidence $physicalNativeRoot
    Add-Content -LiteralPath (Join-Path $physicalNativeRoot 'CMakeCache.txt') -Value 'GGML_NATIVE:BOOL=OFF' -NoNewline
    $duplicateCacheRejected = $false
    try { Assert-WindowsCpuWorkerBaselineNativeBuildEvidence $observedPhysicalRoot } catch { $duplicateCacheRejected = $true }
    Assert-True $duplicateCacheRejected 'GPU CPU baseline accepted ambiguous CMake evidence before pack authoring.'
    Write-TestGpuNativeBaselineEvidence $physicalNativeRoot
    $cachePath = Join-Path $physicalNativeRoot 'CMakeCache.txt'
    $unsafeCache = [IO.File]::ReadAllText($cachePath, [Text.UTF8Encoding]::new($false, $true)).Replace(
        'CMAKE_C_FLAGS:STRING=',
        'CMAKE_C_FLAGS:STRING=/arch:AVX10.1'
    )
    [IO.File]::WriteAllText($cachePath, $unsafeCache, [Text.UTF8Encoding]::new($false))
    $unsafeCacheRejected = $false
    try { Assert-WindowsCpuWorkerBaselineNativeBuildEvidence $observedPhysicalRoot } catch { $unsafeCacheRejected = $true }
    Assert-True $unsafeCacheRejected 'GPU CPU baseline accepted higher-ISA CMake cache flags before pack authoring.'
    Write-TestGpuNativeBaselineEvidence $physicalNativeRoot

    $fakeRunOutput = Join-Path $physicalCargoTarget 'release\build\transcribe-cpp-sys-2222222222222222\out'
    New-Item -ItemType Directory -Path $fakeRunOutput -Force | Out-Null
    $ambiguousRunOutputRejected = $false
    try { $null = Get-ValidatedGpuWorkerNativeBuildEvidenceRoot $physicalEnvironment $physicalCargoTarget } catch { $ambiguousRunOutputRejected = $true }
    Assert-True $ambiguousRunOutputRejected 'GPU CPU baseline adapter accepted two transcribe-cpp-sys run-output directories.'
    Remove-Item -LiteralPath (Split-Path -Parent $fakeRunOutput) -Recurse -Force

    $missingRunCargoTarget = Join-Path $nativeBaselineFixtureRoot 'missing-run-cargo'
    New-Item -ItemType Directory -Path (Join-Path $missingRunCargoTarget 'release\build\transcribe-cpp-sys-3333333333333333') -Force | Out-Null
    $missingRunOutputRejected = $false
    try { $null = Get-ValidatedGpuWorkerNativeBuildEvidenceRoot $physicalEnvironment $missingRunCargoTarget } catch { $missingRunOutputRejected = $true }
    Assert-True $missingRunOutputRejected 'GPU CPU baseline adapter accepted only a script-artifact Cargo directory.'

    $duplicateCrate = Join-Path $physicalCargoTarget 'release\build\transcribe-cpp-sys-1111111111111111'
    New-Item -ItemType Junction -Path $duplicateCrate -Target (Split-Path -Parent (Split-Path -Parent $physicalNativeRoot)) | Out-Null
    $ambiguousCrateRejected = $false
    try { $null = Get-ValidatedGpuWorkerNativeBuildEvidenceRoot $physicalEnvironment $physicalCargoTarget } catch { $ambiguousCrateRejected = $true }
    Assert-True $ambiguousCrateRejected 'GPU CPU baseline adapter accepted a reparse-point transcribe-cpp-sys duplicate.'
    Remove-Item -LiteralPath $duplicateCrate -Force

    $retryCargoTarget = Join-Path $nativeBaselineFixtureRoot 'retry-cargo'
    $retryEnvironment = Join-Path $nativeBaselineFixtureRoot 'retry-environment'
    $retryOut = Join-Path $retryCargoTarget 'release\build\transcribe-cpp-sys-fedcba9876543210\out'
    $retryNativeRoot = Join-Path $retryEnvironment 'native'
    $retryScriptOnlyCrate = Join-Path $retryCargoTarget 'release\build\transcribe-cpp-sys-0123456789abcdef'
    New-Item -ItemType Directory -Path $retryOut -Force | Out-Null
    New-Item -ItemType Directory -Path $retryScriptOnlyCrate -Force | Out-Null
    New-Item -ItemType Directory -Path $retryNativeRoot -Force | Out-Null
    Write-TestGpuNativeBaselineEvidence $retryNativeRoot
    New-Item -ItemType Junction -Path (Join-Path $retryOut 'build') -Target $retryNativeRoot | Out-Null
    $retryTcs = Join-Path $retryEnvironment 'tcs'
    New-Item -ItemType Directory -Path $retryTcs | Out-Null
    New-Item -ItemType Junction -Path (Join-Path $retryTcs 'fedcba9876543210') -Target $retryOut | Out-Null
    $observedRetryRoot = Get-ValidatedGpuWorkerNativeBuildEvidenceRoot $retryEnvironment $retryCargoTarget
    Assert-True ($observedRetryRoot -ceq (Get-Item -LiteralPath $retryNativeRoot -Force).FullName) 'GPU CPU baseline adapter did not bind the validated retry junction target.'
    Assert-WindowsCpuWorkerBaselineNativeBuildEvidence $observedRetryRoot

    $malformedRetryCargoTarget = Join-Path $nativeBaselineFixtureRoot 'malformed-retry-cargo'
    $malformedRetryEnvironment = Join-Path $nativeBaselineFixtureRoot 'malformed-retry-environment'
    $malformedRetryOut = Join-Path $malformedRetryCargoTarget 'release\build\transcribe-cpp-sys-aaaaaaaaaaaaaaaa\out'
    $malformedRetryNative = Join-Path $malformedRetryEnvironment 'native'
    $malformedRetryOutside = Join-Path $nativeBaselineFixtureRoot 'malformed-retry-outside'
    $malformedRetryScriptOnlyCrate = Join-Path $malformedRetryCargoTarget 'release\build\transcribe-cpp-sys-bbbbbbbbbbbbbbbb'
    New-Item -ItemType Directory -Path $malformedRetryOut -Force | Out-Null
    New-Item -ItemType Directory -Path $malformedRetryScriptOnlyCrate -Force | Out-Null
    New-Item -ItemType Directory -Path $malformedRetryNative -Force | Out-Null
    New-Item -ItemType Directory -Path $malformedRetryOutside | Out-Null
    Write-TestGpuNativeBaselineEvidence $malformedRetryNative
    New-Item -ItemType Junction -Path (Join-Path $malformedRetryOut 'build') -Target $malformedRetryNative | Out-Null
    $malformedRetryTcs = Join-Path $malformedRetryEnvironment 'tcs'
    New-Item -ItemType Directory -Path $malformedRetryTcs | Out-Null
    New-Item -ItemType Junction -Path (Join-Path $malformedRetryTcs 'aaaaaaaaaaaaaaaa') -Target $malformedRetryOutside | Out-Null
    $malformedRetryRejected = $false
    try { $null = Get-ValidatedGpuWorkerNativeBuildEvidenceRoot $malformedRetryEnvironment $malformedRetryCargoTarget } catch { $malformedRetryRejected = $true }
    Assert-True $malformedRetryRejected 'GPU CPU baseline adapter accepted a retry junction with a mismatched OUT_DIR target.'

    $runOnlyCargoTarget = Join-Path $nativeBaselineFixtureRoot 'run-only-cargo'
    $runOnlyEnvironment = Join-Path $nativeBaselineFixtureRoot 'run-only-environment'
    $runOnlyNativeRoot = Join-Path $runOnlyCargoTarget 'release\build\transcribe-cpp-sys-4444444444444444\out\build'
    New-Item -ItemType Directory -Path $runOnlyNativeRoot -Force | Out-Null
    New-Item -ItemType Directory -Path $runOnlyEnvironment | Out-Null
    Write-TestGpuNativeBaselineEvidence $runOnlyNativeRoot
    $runOnlyRejected = $false
    try { $null = Get-ValidatedGpuWorkerNativeBuildEvidenceRoot $runOnlyEnvironment $runOnlyCargoTarget } catch { $runOnlyRejected = $true }
    Assert-True $runOnlyRejected 'GPU CPU baseline adapter accepted a run-output directory without its script artifact.'

    $extraScriptOnlyCrate = Join-Path $physicalCargoTarget 'release\build\transcribe-cpp-sys-5555555555555555'
    New-Item -ItemType Directory -Path $extraScriptOnlyCrate -Force | Out-Null
    $extraScriptRejected = $false
    try { $null = Get-ValidatedGpuWorkerNativeBuildEvidenceRoot $physicalEnvironment $physicalCargoTarget } catch { $extraScriptRejected = $true }
    Assert-True $extraScriptRejected 'GPU CPU baseline adapter accepted more than one script artifact directory.'
    Remove-Item -LiteralPath $extraScriptOnlyCrate -Recurse -Force

    Write-TestGpuNativeBaselineEvidence $physicalNativeRoot "C_FLAGS = /arch:AVX10.1`r`nCXX_FLAGS = -msse4.2`r`n"
    $unsafeFlagsRejected = $false
    try { Assert-WindowsCpuWorkerBaselineNativeBuildEvidence $physicalNativeRoot } catch { $unsafeFlagsRejected = $true }
    Assert-True $unsafeFlagsRejected 'GPU CPU baseline accepted generated higher-ISA flags before pack authoring.'
    Write-TestGpuNativeBaselineEvidence $physicalNativeRoot "C_FLAGS = /D `"__AVX2__=0`"`r`nCXX_FLAGS = /FIhidden.h`r`n"
    $unsafeMacroOrHeaderRejected = $false
    try { Assert-WindowsCpuWorkerBaselineNativeBuildEvidence $physicalNativeRoot } catch { $unsafeMacroOrHeaderRejected = $true }
    Assert-True $unsafeMacroOrHeaderRejected 'GPU CPU baseline accepted generated builtin ISA macros or forced headers before pack authoring.'
    Write-TestGpuNativeBaselineEvidence $physicalNativeRoot

    $visualStudioNativeRoot = Join-Path $nativeBaselineFixtureRoot 'visual-studio-native'
    New-Item -ItemType Directory -Path $visualStudioNativeRoot | Out-Null
    Write-TestGpuNativeBaselineEvidence $visualStudioNativeRoot
    $vsCachePath = Join-Path $visualStudioNativeRoot 'CMakeCache.txt'
    $vsCache = [IO.File]::ReadAllText($vsCachePath, [Text.UTF8Encoding]::new($false, $true)).Replace(
        'CMAKE_GENERATOR:INTERNAL=NMake Makefiles',
        'CMAKE_GENERATOR:INTERNAL=Visual Studio 17 2022'
    )
    [IO.File]::WriteAllText($vsCachePath, $vsCache, [Text.UTF8Encoding]::new($false))
    $projectPath = Join-Path $visualStudioNativeRoot 'ggml\src\ggml-cpu.vcxproj'
    [IO.File]::WriteAllText(
        $projectPath,
        '<Project><ItemDefinitionGroup><ClCompile><EnableEnhancedInstructionSet>NotSet</EnableEnhancedInstructionSet><AdditionalOptions>%(AdditionalOptions)</AdditionalOptions></ClCompile></ItemDefinitionGroup></Project>',
        [Text.UTF8Encoding]::new($false)
    )
    $tlogPath = Join-Path $visualStudioNativeRoot 'ggml\src\ggml-cpu.dir\Release\ggml-cpu.tlog\CL.command.1.tlog'
    New-Item -ItemType Directory -Path (Split-Path -Parent $tlogPath) -Force | Out-Null
    [IO.File]::WriteAllText($tlogPath, "^C:\fixture\ggml-cpu.c`r`n/c /D__SSE2__`r`n", [Text.UnicodeEncoding]::new($false, $true))
    Assert-WindowsCpuWorkerBaselineNativeBuildEvidence $visualStudioNativeRoot
    [IO.File]::WriteAllText($tlogPath, "^C:\fixture\ggml-cpu.c`r`n/c /D `"__AVX512F__=1`"`r`n", [Text.UnicodeEncoding]::new($false, $true))
    $unsafeVsMacroRejected = $false
    try { Assert-WindowsCpuWorkerBaselineNativeBuildEvidence $visualStudioNativeRoot } catch { $unsafeVsMacroRejected = $true }
    Assert-True $unsafeVsMacroRejected 'GPU CPU baseline accepted a higher-ISA macro from the evaluated Visual Studio command log.'
    [IO.File]::WriteAllText($tlogPath, "^C:\fixture\ggml-cpu.c`r`n/c -imacros hidden.h`r`n", [Text.UnicodeEncoding]::new($false, $true))
    $unsafeVsHeaderRejected = $false
    try { Assert-WindowsCpuWorkerBaselineNativeBuildEvidence $visualStudioNativeRoot } catch { $unsafeVsHeaderRejected = $true }
    Assert-True $unsafeVsHeaderRejected 'GPU CPU baseline accepted a forced header from the evaluated Visual Studio command log.'
}
finally {
    if (Test-Path -LiteralPath $nativeBaselineFixtureRoot) {
        Remove-Item -LiteralPath $nativeBaselineFixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$baselineEnvironmentNames = @(
    'SCRIBE_GPU_BASELINE_ABSENT', 'SCRIBE_GPU_BASELINE_EMPTY', 'SCRIBE_GPU_BASELINE_VALUE'
)
$baselineEnvironmentBefore = Get-ProcessEnvironmentState $baselineEnvironmentNames
try {
    Remove-Item -LiteralPath 'Env:SCRIBE_GPU_BASELINE_ABSENT' -ErrorAction SilentlyContinue
    [Environment]::SetEnvironmentVariable('SCRIBE_GPU_BASELINE_EMPTY', '', 'Process')
    [Environment]::SetEnvironmentVariable('SCRIBE_GPU_BASELINE_VALUE', 'original', 'Process')
    $baselineEnvironmentSnapshot = Get-ProcessEnvironmentState $baselineEnvironmentNames
    [Environment]::SetEnvironmentVariable('SCRIBE_GPU_BASELINE_ABSENT', 'changed', 'Process')
    [Environment]::SetEnvironmentVariable('SCRIBE_GPU_BASELINE_EMPTY', 'changed', 'Process')
    [Environment]::SetEnvironmentVariable('SCRIBE_GPU_BASELINE_VALUE', 'changed', 'Process')
    Restore-ProcessEnvironment $baselineEnvironmentSnapshot
    Assert-True (-not (Test-Path -LiteralPath 'Env:SCRIBE_GPU_BASELINE_ABSENT')) 'GPU CPU baseline environment restoration created an absent value.'
    Assert-True ((Get-Item -LiteralPath 'Env:SCRIBE_GPU_BASELINE_EMPTY').Value -ceq '') 'GPU CPU baseline environment restoration changed an empty value.'
    Assert-True ((Get-Item -LiteralPath 'Env:SCRIBE_GPU_BASELINE_VALUE').Value -ceq 'original') 'GPU CPU baseline environment restoration changed a populated value.'
    Restore-ProcessEnvironment $baselineEnvironmentSnapshot
    Assert-True (-not (Test-Path -LiteralPath 'Env:SCRIBE_GPU_BASELINE_ABSENT')) 'GPU CPU baseline environment restoration was not idempotent.'
    [Environment]::SetEnvironmentVariable('SCRIBE_GPU_BASELINE_VALUE', 'mutated-after-invalid-entry', 'Process')
    $aggregateFailure = $false
    try {
        Restore-ProcessEnvironment @(
            [pscustomobject]@{ Name = ''; Exists = $true; Value = 'invalid' },
            [pscustomobject]@{ Name = 'SCRIBE_GPU_BASELINE_VALUE'; Exists = $true; Value = 'restored-after-invalid-entry' }
        )
    }
    catch { $aggregateFailure = $_.Exception.Message -ceq 'Could not restore one or more process environment variables.' }
    Assert-True $aggregateFailure 'GPU environment restoration did not aggregate an invalid entry failure.'
    Assert-True ((Get-Item -LiteralPath 'Env:SCRIBE_GPU_BASELINE_VALUE').Value -ceq 'restored-after-invalid-entry') 'GPU environment restoration stopped before a later valid entry.'
    Restore-ProcessEnvironment $baselineEnvironmentSnapshot
}
finally {
    Restore-ProcessEnvironment $baselineEnvironmentBefore
}

$ambientEnvironmentNames = @(
    'CARGO_BUILD_RUSTFLAGS', 'CARGO_ENCODED_RUSTFLAGS', 'HOST_CFLAGS', 'TARGET_CXXFLAGS',
    'CC_x86_64_pc_windows_msvc', 'CC_x86_64-pc-windows-msvc',
    'CXX_x86_64_pc_windows_msvc', 'CXX_x86_64-pc-windows-msvc', 'HOST_CC'
)
$ambientRustFlagsBefore = Get-ProcessEnvironmentState $ambientEnvironmentNames
try {
    foreach ($ambientName in $ambientEnvironmentNames) {
        $ambientValue = if ($ambientName -ceq 'CARGO_ENCODED_RUSTFLAGS') { '' } else { '-C target-cpu=native' }
        [Environment]::SetEnvironmentVariable($ambientName, $ambientValue, 'Process')
        $ambientRejected = $false
        try { Assert-WindowsCpuWorkerBaselineAmbientEnvironment }
        catch {
            $ambientRejected = $_.Exception.Message.IndexOf(
                "compiler flags: $ambientName",
                [System.StringComparison]::OrdinalIgnoreCase
            ) -ge 0
        }
        Assert-True $ambientRejected "GPU CPU baseline accepted ambient compiler override $ambientName."
        if (Test-Path -LiteralPath "Env:$ambientName") {
            Remove-Item -LiteralPath "Env:$ambientName" -ErrorAction Stop
        }
    }
}
finally {
    Restore-ProcessEnvironment $ambientRustFlagsBefore
}

$cpuBaselineBuildSource = Get-Content -LiteralPath $buildScript -Raw
$workerEvidenceAt = $cpuBaselineBuildSource.IndexOf('Assert-WindowsCpuWorkerBaselineNativeBuildEvidence $nativeBuildEvidenceRoot')
$firstWorkerCopyAt = $cpuBaselineBuildSource.IndexOf('Copy-Item -LiteralPath $worker -Destination $stagedWorker')
$authorAt = $cpuBaselineBuildSource.IndexOf("'GPU worker-pack authoring failed.'")
Assert-True (
    $workerEvidenceAt -ge 0 -and $workerEvidenceAt -lt $firstWorkerCopyAt -and $workerEvidenceAt -lt $authorAt
) 'GPU CPU baseline evidence no longer rejects unsafe native output before worker copy or pack authoring.'
$resultAt = $cpuBaselineBuildSource.LastIndexOf('$packResult = [pscustomobject]@{')
$restoreAt = $cpuBaselineBuildSource.LastIndexOf('Restore-ProcessEnvironment $buildEnvironmentState')
$moveAt = $cpuBaselineBuildSource.LastIndexOf('Move-Item -LiteralPath $stagingRoot -Destination $outputRoot')
Assert-True (
    $resultAt -ge 0 -and $resultAt -lt $restoreAt -and $restoreAt -lt $moveAt
) 'GPU worker-pack result publication or final move can occur before environment restoration.'
$builderFinalizationTries = @($builderAst.FindAll({
    param($Ast)
    $Ast -is [System.Management.Automation.Language.TryStatementAst] -and
    $null -ne $Ast.Finally -and
    $Ast.Finally.Extent.Text.Contains('Restore-ProcessEnvironment $buildEnvironmentState')
}, $true))
$builderPublicationTries = @($builderAst.FindAll({
    param($Ast)
    $Ast -is [System.Management.Automation.Language.TryStatementAst] -and
    $Ast.Extent.Text.Contains('Move-Item -LiteralPath $stagingRoot -Destination $outputRoot') -and
    $Ast.Extent.Text.Contains('Remove-GpuWorkerPackStaging $stagingRoot $outputRoot')
}, $true))
Assert-True ($builderFinalizationTries.Count -eq 1 -and $builderPublicationTries.Count -eq 1) `
    'Builder must retain one unique adjacent restoration and final-publication control flow.'
$builderFinalizationTry = $builderFinalizationTries[0]
$builderPublicationTry = $builderPublicationTries[0]
$betweenFinalizationAndPublication = $cpuBaselineBuildSource.Substring(
    $builderFinalizationTry.Extent.EndOffset,
    $builderPublicationTry.Extent.StartOffset - $builderFinalizationTry.Extent.EndOffset
)
Assert-True ($builderPublicationTry.Extent.StartOffset -ge $builderFinalizationTry.Extent.EndOffset -and
    [string]::IsNullOrWhiteSpace($betweenFinalizationAndPublication)) `
    'Builder restoration and final publication control flow must remain immediately adjacent.'
$finallyAt = $cpuBaselineBuildSource.LastIndexOf('finally', $builderFinalizationTry.Extent.EndOffset - 1, [System.StringComparison]::Ordinal)
Assert-True ($finallyAt -ge $builderFinalizationTry.Extent.StartOffset) 'Builder restoration try no longer has extractable finally control flow.'
$actualFinalizationSource = 'try { } ' + $cpuBaselineBuildSource.Substring(
    $finallyAt,
    $builderFinalizationTry.Extent.EndOffset - $finallyAt
) + [Environment]::NewLine + $builderPublicationTry.Extent.Text
$actualGpuPackFinalization = [scriptblock]::Create($actualFinalizationSource)

function Invoke-ExtractedGpuPackFinalization {
    & $actualGpuPackFinalization
}

$finalizationFixtureRoot = Join-Path ([IO.Path]::GetTempPath()) "scribe-gpu-finalization-$([guid]::NewGuid().ToString('N'))"
$finalizationEnvironmentName = 'SCRIBE_GPU_FINALIZATION_FIXTURE'
$finalizationEnvironmentBefore = Get-ProcessEnvironmentState @($finalizationEnvironmentName)
$workerManifestStream = $null
try {
    New-Item -ItemType Directory -Path $finalizationFixtureRoot | Out-Null

    $outputRoot = Join-Path $finalizationFixtureRoot 'restore-output'
    $stagingRoot = "$outputRoot.staging-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $stagingRoot | Out-Null
    $stagingCreated = $true
    $packResult = [pscustomobject]@{ PackRoot = $outputRoot; Case = 'restore-failure' }
    $heldWorker = Join-Path $stagingRoot 'worker.exe'
    [IO.File]::WriteAllBytes($heldWorker, [byte[]]@(1))
    $workerManifestStream = [IO.File]::Open($heldWorker, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    [Environment]::SetEnvironmentVariable($finalizationEnvironmentName, 'mutated', 'Process')
    $previousPinnedMsvcEnvironment = $null
    $buildEnvironmentState = @(
        [pscustomobject]@{ Name = ''; Exists = $true; Value = 'invalid-name' },
        [pscustomobject]@{ Name = $finalizationEnvironmentName; Exists = $true; Value = 'restored-after-failure' }
    )
    $restoreFailureOutput = [System.Collections.Generic.List[object]]::new()
    $restoreFailure = $null
    try {
        Invoke-ExtractedGpuPackFinalization | ForEach-Object { $restoreFailureOutput.Add($_) }
    }
    catch { $restoreFailure = $_.Exception }
    Assert-True ($null -ne $restoreFailure -and
        $restoreFailure.Message -ceq 'GPU worker-pack build could not restore its process environment.') `
        'Actual builder restoration failure did not fail closed with its generic restoration error.'
    Assert-True ($restoreFailureOutput.Count -eq 0 -and -not (Test-Path -LiteralPath $outputRoot) -and
        -not (Test-Path -LiteralPath $stagingRoot)) `
        'Actual builder restoration failure published output or retained its exact staging directory.'
    Assert-True ([Environment]::GetEnvironmentVariable($finalizationEnvironmentName, 'Process') -ceq 'restored-after-failure') `
        'Actual builder restoration failure did not continue to restore later environment entries.'
    Assert-True (-not $workerManifestStream.CanRead) 'Restoration failure retained the worker manifest lease.'

    $outputRoot = Join-Path $finalizationFixtureRoot 'move-output'
    [IO.File]::WriteAllText($outputRoot, 'must survive failed final move', [Text.UTF8Encoding]::new($false))
    $outsideSentinelBytes = [IO.File]::ReadAllBytes($outputRoot)
    $stagingRoot = "$outputRoot.staging-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $stagingRoot | Out-Null
    $stagingCreated = $true
    $packResult = [pscustomobject]@{ PackRoot = $outputRoot; Case = 'move-failure' }
    $heldWorker = Join-Path $stagingRoot 'worker.exe'
    [IO.File]::WriteAllBytes($heldWorker, [byte[]]@(1))
    $workerManifestStream = [IO.File]::Open($heldWorker, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $buildEnvironmentState = Get-ProcessEnvironmentState @($finalizationEnvironmentName)
    $moveFailureOutput = [System.Collections.Generic.List[object]]::new()
    $moveFailure = $null
    try {
        Invoke-ExtractedGpuPackFinalization | ForEach-Object { $moveFailureOutput.Add($_) }
    }
    catch { $moveFailure = $_.Exception }
    Assert-True ($null -ne $moveFailure) 'Actual builder final move failure did not surface a move failure.'
    Assert-True (-not $workerManifestStream.CanRead) 'Move failure retained the worker manifest lease.'
    Assert-True ($moveFailureOutput.Count -eq 0 -and -not (Test-Path -LiteralPath $stagingRoot) -and
        (Test-Path -LiteralPath $outputRoot -PathType Leaf) -and
        [System.Linq.Enumerable]::SequenceEqual([byte[]]$outsideSentinelBytes, [IO.File]::ReadAllBytes($outputRoot))) `
        'Actual builder final move failure did not clean exact staging or preserve the output sentinel file.'

    $outputRoot = Join-Path $finalizationFixtureRoot 'success-output'
    $stagingRoot = "$outputRoot.staging-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $stagingRoot | Out-Null
    $stagedMarker = Join-Path $stagingRoot 'marker'
    [IO.File]::WriteAllText($stagedMarker, 'success', [Text.UTF8Encoding]::new($false))
    $workerManifestStream = [IO.File]::Open($stagedMarker, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $stagingCreated = $true
    $packResult = [pscustomobject]@{ PackRoot = $outputRoot; Case = 'success' }
    $buildEnvironmentState = Get-ProcessEnvironmentState @($finalizationEnvironmentName)
    $successOutput = @(Invoke-ExtractedGpuPackFinalization)
    Assert-True (-not $workerManifestStream.CanRead) 'Successful finalization retained the worker manifest lease.'
    Assert-True ($successOutput.Count -eq 1 -and $successOutput[0].Case -ceq 'success' -and
        (Test-Path -LiteralPath (Join-Path $outputRoot 'marker')) -and -not (Test-Path -LiteralPath $stagingRoot)) `
        'Actual builder finalization success control did not move exactly one staged result.'
}
finally {
    if ($null -ne $workerManifestStream) { $workerManifestStream.Dispose() }
    Restore-ProcessEnvironment $finalizationEnvironmentBefore
    if (Test-Path -LiteralPath $finalizationFixtureRoot) {
        Microsoft.PowerShell.Management\Remove-Item -LiteralPath $finalizationFixtureRoot -Recurse -Force
    }
}

function Invoke-WorkerBuildRetryHarness(
    [string]$Diagnostic,
    [bool]$FailRetry,
    [string]$CargoTarget,
    [string]$BuildEnvironment,
    [string]$HarnessSigningMode = 'Production',
    [string]$RepositoryRoot = $CargoTarget
) {
    $state = [pscustomobject]@{
        NativeInvocations = 0
        JunctionInvocations = 0
        WorkingDirectories = [System.Collections.Generic.List[string]]::new()
        Warnings = [System.Collections.Generic.List[string]]::new()
    }
    function Invoke-NativeProcess(
        [string]$Executable,
        [string[]]$Arguments,
        [string]$FailureMessage,
        [string]$WorkingDirectory
    ) {
        $state.NativeInvocations += 1
        $state.WorkingDirectories.Add($WorkingDirectory)
        if ($state.NativeInvocations -eq 1) {
            throw [ScribeGpuWorkerNativeProcessFailure]::new(
                'synthetic initial worker build failure',
                17,
                $Diagnostic,
                '',
                $false
            )
        }
        if ($FailRetry) {
            throw [System.InvalidOperationException]::new('synthetic retry failure')
        }
        return [pscustomobject]@{ Stdout = ''; Stderr = '' }
    }
    function Get-NativeProcessRetryDiagnostic([System.Exception]$Failure) {
        return @(Get-ScribeGpuWorkerNativeProcessRetryDiagnostic $Failure)
    }
    function Enable-ValidatedCmakeBuildJunction([string]$BuildEnvironment, [string]$CargoTarget) {
        $state.JunctionInvocations += 1
    }
    function Write-Warning([string]$Message) {
        $state.Warnings.Add($Message)
    }

    $cargo = 'synthetic-cargo.exe'
    $workerBuildArguments = @('build')
    $Backend = 'Vulkan'
    $SigningMode = $HarnessSigningMode
    $shortBuild = [pscustomobject]@{ BuildEnvironment = $BuildEnvironment }
    $cargoTarget = $CargoTarget
    $repositoryRoot = $RepositoryRoot
    $failure = $null
    $previousWarningPreference = $WarningPreference
    try {
        $WarningPreference = 'SilentlyContinue'
        & ([scriptblock]::Create($workerBuildRetryStatement.Extent.Text))
    }
    catch {
        $failure = $_.Exception
    }
    finally {
        $WarningPreference = $previousWarningPreference
    }
    return [pscustomobject]@{
        NativeInvocations = $state.NativeInvocations
        JunctionInvocations = $state.JunctionInvocations
        WorkingDirectories = $state.WorkingDirectories.ToArray()
        Failure = $failure
        Warnings = $state.Warnings.ToArray()
    }
}

$builderRetryRoot = Join-Path ([IO.Path]::GetTempPath()) "scribe-builder-retry-$([guid]::NewGuid().ToString('N'))"
try {
    New-Item -ItemType Directory -Path $builderRetryRoot | Out-Null
    $builderRetryTarget = Join-Path $builderRetryRoot 'target'
    $builderRetryEnvironment = Join-Path $builderRetryRoot 'environment'
    $builderWrongRetryTarget = Join-Path $builderRetryRoot 'wrong-target'
    $builderWrongRetryEnvironment = Join-Path $builderRetryRoot 'wrong-environment'
    $builderRetryCrateHash = 'ea4e9b75a8d2a9db'
    $builderRetryShortOutToken = 'a8206a5e1a40df03'
    $null = New-TestCanonicalRetryTopology $builderRetryTarget $builderRetryEnvironment $builderRetryCrateHash $builderRetryShortOutToken
    New-Item -ItemType Directory -Path $builderWrongRetryTarget | Out-Null
    New-Item -ItemType Directory -Path $builderWrongRetryEnvironment | Out-Null
    $builderCanonicalFailure = @(New-TestCanonicalCargoTargetFailure $builderRetryTarget $builderRetryCrateHash)
    Assert-True (Test-ScribeGpuWorkerKnownCmakeBootstrapFailure `
        -Output $builderCanonicalFailure `
        -CargoTarget $builderRetryTarget `
        -BuildEnvironment $builderRetryEnvironment) 'Builder retry fixture no longer satisfies the unchanged classifier.'
    $acceptedRetrySuccess = Invoke-WorkerBuildRetryHarness ($builderCanonicalFailure -join "`r`n") $false $builderRetryTarget $builderRetryEnvironment
    Assert-True ($acceptedRetrySuccess.NativeInvocations -eq 2 -and
        $acceptedRetrySuccess.JunctionInvocations -eq 1 -and
        $null -eq $acceptedRetrySuccess.Failure) 'Accepted canonical Cargo-target signature did not invoke exactly one isolated retry.'
    Assert-True (
        $acceptedRetrySuccess.WorkingDirectories.Count -eq 2 -and
        @($acceptedRetrySuccess.WorkingDirectories | Where-Object { $_ -cne $builderRetryTarget }).Count -eq 0
    ) 'Initial or retry worker Cargo invocation lost its explicit source-root working directory.'
    Assert-True (@($acceptedRetrySuccess.Warnings | Where-Object { $_.StartsWith('ScribeFixtureCmakeRetryAssessmentV1 ', [StringComparison]::Ordinal) }).Count -eq 0) 'Production retry success emitted a fixture assessment warning.'
    $acceptedRetryFailure = Invoke-WorkerBuildRetryHarness ($builderCanonicalFailure -join "`n") $true $builderRetryTarget $builderRetryEnvironment
    Assert-True ($acceptedRetryFailure.NativeInvocations -eq 2 -and
        $acceptedRetryFailure.JunctionInvocations -eq 1 -and
        $null -ne $acceptedRetryFailure.Failure -and
        $acceptedRetryFailure.Failure.Message -ceq 'synthetic retry failure') 'A failed isolated canonical retry was retried again or lost its failure.'
    $rejectedRetry = Invoke-WorkerBuildRetryHarness ($builderCanonicalFailure -join "`r`n") $false $builderWrongRetryTarget $builderRetryEnvironment
    Assert-True ($rejectedRetry.NativeInvocations -eq 1 -and
        $rejectedRetry.JunctionInvocations -eq 0 -and
        $null -ne $rejectedRetry.Failure) 'A wrong-target canonical signature invoked the isolated retry.'
    Assert-True (-not $rejectedRetry.Failure.Data.Contains('ScribeFixtureCmakeRetryAssessmentV1')) 'Production retry rejection attached fixture-only diagnostic metadata.'
    Assert-True (@($rejectedRetry.Warnings | Where-Object { $_.StartsWith('ScribeFixtureCmakeRetryAssessmentV1 ', [StringComparison]::Ordinal) }).Count -eq 0) 'Production retry rejection emitted a fixture assessment warning.'
    $fixtureRejectedRetry = Invoke-WorkerBuildRetryHarness ($builderCanonicalFailure -join "`r`n") $false $builderWrongRetryTarget $builderRetryEnvironment 'Fixture'
    Assert-True ($fixtureRejectedRetry.NativeInvocations -eq 1 -and
        $fixtureRejectedRetry.JunctionInvocations -eq 0 -and
        $null -ne $fixtureRejectedRetry.Failure -and
        $fixtureRejectedRetry.Failure.Data.Contains('ScribeFixtureCmakeRetryAssessmentV1')) 'Fixture retry rejection did not attach its diagnostic-only metadata.'
    $fixtureRejectedRecord = [string]$fixtureRejectedRetry.Failure.Data['ScribeFixtureCmakeRetryAssessmentV1']
    Assert-True ($fixtureRejectedRecord.Length -le 16384) 'Fixture retry metadata exceeded its maximum size.'
    Assert-ScribeFixtureCmakeRetryAssessmentJson $fixtureRejectedRecord
    $fixtureRejectedAssessment = $fixtureRejectedRecord | ConvertFrom-Json
    Assert-True ($fixtureRejectedAssessment.retry_eligible -eq $false) 'Fixture retry metadata did not preserve the authoritative rejected retry state.'
    Assert-ScribeFixtureCmakeRetryAssessmentDoesNotContain $fixtureRejectedRecord @(
        $builderRetryTarget,
        $builderRetryTarget.Replace('\', '/'),
        $builderRetryCrateHash,
        $builderRetryShortOutToken,
        'C:', '\', '/', 'CMake Warning in'
    )
    Assert-True (@($fixtureRejectedRetry.Warnings | Where-Object { $_.StartsWith('ScribeFixtureCmakeRetryAssessmentV1 ', [StringComparison]::Ordinal) }).Count -eq 1) 'Fixture retry rejection did not emit exactly one fixture assessment warning.'
    $lowercaseFixtureRejectedRetry = Invoke-WorkerBuildRetryHarness ($builderCanonicalFailure -join "`r`n") $false $builderWrongRetryTarget $builderRetryEnvironment 'fixture'
    Assert-True ($lowercaseFixtureRejectedRetry.NativeInvocations -eq 1 -and
        $lowercaseFixtureRejectedRetry.JunctionInvocations -eq 0 -and
        $null -ne $lowercaseFixtureRejectedRetry.Failure -and
        $lowercaseFixtureRejectedRetry.Failure.Data.Contains('ScribeFixtureCmakeRetryAssessmentV1')) 'Lowercase fixture retry rejection did not attach fixture diagnostic metadata.'
    $lowercaseFixtureRecord = [string]$lowercaseFixtureRejectedRetry.Failure.Data['ScribeFixtureCmakeRetryAssessmentV1']
    Assert-ScribeFixtureCmakeRetryAssessmentJson $lowercaseFixtureRecord
    Assert-True (@($lowercaseFixtureRejectedRetry.Warnings | Where-Object { $_.StartsWith('ScribeFixtureCmakeRetryAssessmentV1 ', [StringComparison]::Ordinal) }).Count -eq 1) 'Lowercase fixture retry rejection did not emit exactly one fixture assessment warning.'
    foreach ($productionSigningMode in @('Production', 'production')) {
        $productionVariantRetry = Invoke-WorkerBuildRetryHarness ($builderCanonicalFailure -join "`r`n") $false $builderWrongRetryTarget $builderRetryEnvironment $productionSigningMode
        Assert-True ($productionVariantRetry.NativeInvocations -eq 1 -and
            $productionVariantRetry.JunctionInvocations -eq 0 -and
            $null -ne $productionVariantRetry.Failure -and
            -not $productionVariantRetry.Failure.Data.Contains('ScribeFixtureCmakeRetryAssessmentV1') -and
            @($productionVariantRetry.Warnings | Where-Object { $_.StartsWith('ScribeFixtureCmakeRetryAssessmentV1 ', [StringComparison]::Ordinal) }).Count -eq 0) "Production signing mode variant $productionSigningMode did not remain fixture-assessment isolated."
    }
    $wrongEnvironmentRetry = Invoke-WorkerBuildRetryHarness ($builderCanonicalFailure -join "`r`n") $false $builderRetryTarget $builderWrongRetryEnvironment
    Assert-True ($wrongEnvironmentRetry.NativeInvocations -eq 1 -and
        $wrongEnvironmentRetry.JunctionInvocations -eq 0 -and
        $null -ne $wrongEnvironmentRetry.Failure) 'A canonical signature with the wrong build environment invoked the isolated retry.'
    $unboundTcsRetry = Invoke-WorkerBuildRetryHarness ($unboundTcsSuccessfulJunctionFailure -join "`r`n") $false $builderRetryTarget $builderRetryEnvironment
    Assert-True ($unboundTcsRetry.NativeInvocations -eq 1 -and
        $unboundTcsRetry.JunctionInvocations -eq 0 -and
        $null -ne $unboundTcsRetry.Failure) 'A free-standing tcs warning source invoked the isolated retry.'
}
finally {
    Remove-Item -LiteralPath $builderRetryRoot -Recurse -Force -ErrorAction SilentlyContinue
}
$nativeProcessHarness = Join-Path ([System.IO.Path]::GetTempPath()) "scribe-native-process-retry-$([guid]::NewGuid().ToString('N')).ps1"
try {
    $nativeProcessHarnessTail = @'
$splitFixtureCommand = @"
[Console]::Out.WriteLine('transcribe-cpp-sys: could not create short build junction C:\safe\tcs; building in OUT_DIR (may exceed Windows MAX_PATH in deep checkouts)')
[Console]::Out.WriteLine('error: failed to run custom build command for ``transcribe-cpp-sys v0.1.3``')
[Console]::Error.WriteLine('vulkan-shaders-gen: warning: object directory is near the configured limit')
[Console]::Error.WriteLine('CMAKE_OBJECT_PATH_MAX is in effect for this nested target')
[Console]::Error.WriteLine("LINK : fatal error LNK1104: cannot open file 'CMakeFiles\cmTC_1a2B3c.dir\intermediate.manifest'")
exit 17
"@
$splitFailure = $null
try {
    $null = Invoke-NativeProcess (Join-Path $PSHOME 'pwsh.exe') @('-NoProfile', '-Command', $splitFixtureCommand) 'Split-stream fixture failed.'
}
catch {
    $splitFailure = $_.Exception
}
if ($null -eq $splitFailure) { throw 'Split-stream native process fixture unexpectedly succeeded.' }
$ordinaryResult = Invoke-NativeProcess (Join-Path $PSHOME 'pwsh.exe') @('-NoProfile', '-Command', "[Console]::Out.WriteLine('ordinary stdout'); [Console]::Error.WriteLine('ordinary stderr')") 'Ordinary fixture failed.'
$ordinaryFailureMessage = $null
try {
    $null = Invoke-NativeProcess (Join-Path $PSHOME 'pwsh.exe') @('-NoProfile', '-Command', "[Console]::Error.WriteLine('ordinary failure detail'); exit 19") 'Ordinary failure fixture failed.'
}
catch {
    $ordinaryFailureMessage = $_.Exception.Message
}
$oversizedFailure = $null
try {
    $null = Invoke-NativeProcess (Join-Path $PSHOME 'pwsh.exe') @('-NoProfile', '-Command', '1..1025 | ForEach-Object { [Console]::Out.WriteLine(''bounded diagnostic noise'') }; exit 23') 'Oversized fixture failed.'
}
catch {
    $oversizedFailure = $_.Exception
}
$unterminatedFailure = $null
try {
    $null = Invoke-NativeProcess (Join-Path $PSHOME 'pwsh.exe') @('-NoProfile', '-Command', '[Console]::Out.Write(''x'' * 1025); exit 29') 'Unterminated fixture failed.'
}
catch {
    $unterminatedFailure = $_.Exception
}
$characterBudgetFailure = $null
try {
    $null = Invoke-NativeProcess (Join-Path $PSHOME 'pwsh.exe') @('-NoProfile', '-Command', '$chunk = (''x'' * 1023) + [Environment]::NewLine; 1..1024 | ForEach-Object { [Console]::Out.Write($chunk) }; [Console]::Out.Write(''y''); exit 31') 'Character-budget fixture failed.'
}
catch {
    $characterBudgetFailure = $_.Exception
}
$highVolumeCommand = @"
[Console]::Out.WriteLine('transcribe-cpp-sys: could not create short build junction C:\safe\tcs; building in OUT_DIR (may exceed Windows MAX_PATH in deep checkouts)')
[Console]::Out.WriteLine('error: failed to run custom build command for ``transcribe-cpp-sys v0.1.3``')
1..900 | ForEach-Object { [Console]::Out.WriteLine('bounded stdout noise') }
[Console]::Error.WriteLine('vulkan-shaders-gen: warning: object directory is near the configured limit')
1..900 | ForEach-Object { [Console]::Error.WriteLine('bounded stderr noise') }
[Console]::Error.WriteLine('CMAKE_OBJECT_PATH_MAX is in effect for this nested target')
[Console]::Error.WriteLine("LINK : fatal error LNK1104: cannot open file 'CMakeFiles\cmTC_1a2B3c.dir\intermediate.manifest'")
exit 37
"@
$highVolumeFailure = $null
try {
    $null = Invoke-NativeProcess (Join-Path $PSHOME 'pwsh.exe') @('-NoProfile', '-Command', $highVolumeCommand) 'High-volume split-stream fixture failed.'
}
catch {
    $highVolumeFailure = $_.Exception
}
$earlyMarkersOverflowCommand = @"
[Console]::Out.WriteLine('transcribe-cpp-sys: could not create short build junction C:\safe\tcs; building in OUT_DIR (may exceed Windows MAX_PATH in deep checkouts)')
[Console]::Out.WriteLine('error: failed to run custom build command for ``transcribe-cpp-sys v0.1.3``')
[Console]::Error.WriteLine('vulkan-shaders-gen: warning: object directory is near the configured limit')
[Console]::Error.WriteLine('CMAKE_OBJECT_PATH_MAX is in effect for this nested target')
[Console]::Error.WriteLine("LINK : fatal error LNK1104: cannot open file 'CMakeFiles\cmTC_1a2B3c.dir\intermediate.manifest'")
[Console]::Error.Write('z' * 1025)
exit 41
"@
$earlyMarkersOverflowFailure = $null
try {
    $null = Invoke-NativeProcess (Join-Path $PSHOME 'pwsh.exe') @('-NoProfile', '-Command', $earlyMarkersOverflowCommand) 'Early-marker overflow fixture failed.'
}
catch {
    $earlyMarkersOverflowFailure = $_.Exception
}
$successfulOverflowCommand = "1..1025 | ForEach-Object { [Console]::Out.WriteLine('successful diagnostic noise') }; exit 0"
$defaultSuccessfulOverflowFailure = $null
try {
    $null = Invoke-NativeProcess (Join-Path $PSHOME 'pwsh.exe') @('-NoProfile', '-Command', $successfulOverflowCommand) 'Default successful-overflow fixture failed.'
}
catch {
    $defaultSuccessfulOverflowFailure = $_.Exception
}
$annotatedSuccessfulOverflow = Invoke-NativeProcess `
    (Join-Path $PSHOME 'pwsh.exe') `
    @('-NoProfile', '-Command', $successfulOverflowCommand) `
    'Annotated successful-overflow fixture failed.' `
    -AllowDiagnosticCaptureOverflowOnSuccessWithUnusedOutput
$annotatedFailedOverflow = $null
try {
    $null = Invoke-NativeProcess `
        (Join-Path $PSHOME 'pwsh.exe') `
        @('-NoProfile', '-Command', "1..1025 | ForEach-Object { [Console]::Error.WriteLine('sensitive failed diagnostic noise') }; exit 47") `
        'Annotated failed-overflow fixture failed.' `
        -AllowDiagnosticCaptureOverflowOnSuccessWithUnusedOutput
}
catch {
    $annotatedFailedOverflow = $_.Exception
}
[pscustomobject]@{
    SplitFailureType = $splitFailure.GetType().FullName
    SplitMessage = $splitFailure.Message
    SplitStdout = $splitFailure.Stdout
    SplitStderr = $splitFailure.Stderr
    SplitStdoutClassified = Test-ScribeGpuWorkerKnownCmakeBootstrapFailure @($splitFailure.Stdout)
    SplitStderrClassified = Test-ScribeGpuWorkerKnownCmakeBootstrapFailure @($splitFailure.Stderr)
    SplitCombinedClassified = Test-ScribeGpuWorkerKnownCmakeBootstrapFailure @(Get-NativeProcessRetryDiagnostic $splitFailure)
    OrdinaryStdout = $ordinaryResult.Stdout
    OrdinaryStderr = $ordinaryResult.Stderr
    OrdinaryFailureMessage = $ordinaryFailureMessage
    OversizedFailureMessage = $oversizedFailure.Message
    OversizedClassified = Test-ScribeGpuWorkerKnownCmakeBootstrapFailure @(Get-NativeProcessRetryDiagnostic $oversizedFailure)
    UnterminatedExceeded = $unterminatedFailure.CaptureExceeded
    UnterminatedClassified = Test-ScribeGpuWorkerKnownCmakeBootstrapFailure @(Get-NativeProcessRetryDiagnostic $unterminatedFailure)
    CharacterBudgetExceeded = $characterBudgetFailure.CaptureExceeded
    CharacterBudgetClassified = Test-ScribeGpuWorkerKnownCmakeBootstrapFailure @(Get-NativeProcessRetryDiagnostic $characterBudgetFailure)
    HighVolumeClassified = Test-ScribeGpuWorkerKnownCmakeBootstrapFailure @(Get-NativeProcessRetryDiagnostic $highVolumeFailure)
    EarlyMarkersOverflowExceeded = $earlyMarkersOverflowFailure.CaptureExceeded
    EarlyMarkersOverflowClassified = Test-ScribeGpuWorkerKnownCmakeBootstrapFailure @(Get-NativeProcessRetryDiagnostic $earlyMarkersOverflowFailure)
    DefaultSuccessfulOverflowExceeded = $defaultSuccessfulOverflowFailure.CaptureExceeded
    DefaultSuccessfulOverflowClassified = Test-ScribeGpuWorkerKnownCmakeBootstrapFailure @(Get-NativeProcessRetryDiagnostic $defaultSuccessfulOverflowFailure)
    AnnotatedSuccessfulOverflowReturned = $null -ne $annotatedSuccessfulOverflow
    AnnotatedSuccessfulOverflowStdout = $annotatedSuccessfulOverflow.Stdout
    AnnotatedSuccessfulOverflowStderr = $annotatedSuccessfulOverflow.Stderr
    AnnotatedFailedOverflowExceeded = $annotatedFailedOverflow.CaptureExceeded
    AnnotatedFailedOverflowExitCode = $annotatedFailedOverflow.ExitCode
    AnnotatedFailedOverflowMessage = $annotatedFailedOverflow.Message
    AnnotatedFailedOverflowClassified = Test-ScribeGpuWorkerKnownCmakeBootstrapFailure @(Get-NativeProcessRetryDiagnostic $annotatedFailedOverflow)
} | ConvertTo-Json -Compress
'@
    [System.IO.File]::WriteAllText(
        $nativeProcessHarness,
        @(
            (Get-Content -LiteralPath $cmakeBootstrapScript -Raw),
            $nativeProcessFunction.Extent.Text,
            $retryDiagnosticFunction.Extent.Text,
            $nativeProcessHarnessTail
        ) -join "`r`n`r`n",
        [System.Text.UTF8Encoding]::new($false)
    )
    $nativeProcessHarnessResult = Invoke-NativeProcess `
        (Join-Path $PSHOME 'pwsh.exe') `
        @('-NoProfile', '-File', $nativeProcessHarness)
    Assert-True ([string]::IsNullOrWhiteSpace($nativeProcessHarnessResult.Stderr)) "Native-process retry harness emitted stderr: $($nativeProcessHarnessResult.Stderr)"
    $nativeProcessResult = $nativeProcessHarnessResult.Stdout | ConvertFrom-Json
    Assert-True ($nativeProcessResult.SplitFailureType -ceq 'ScribeGpuWorkerNativeProcessFailure') 'Split-stream failure did not retain the structured native-process failure.'
    Assert-True ($nativeProcessResult.SplitMessage.Contains('Split-stream fixture failed. Exit code 17.')) 'Split-stream failure lost its clear sanitized message.'
    Assert-True ($nativeProcessResult.SplitStdout.Contains($vulkanShortJunctionFailure[0]) -and $nativeProcessResult.SplitStdout.Contains($vulkanShortJunctionFailure[1])) 'Split-stream failure did not retain the bounded raw stdout diagnostic.'
    Assert-True ($nativeProcessResult.SplitStderr.Contains($vulkanShortJunctionFailure[2]) -and $nativeProcessResult.SplitStderr.Contains($vulkanShortJunctionFailure[4])) 'Split-stream failure did not retain the bounded raw stderr diagnostic.'
    Assert-True (-not $nativeProcessResult.SplitStdoutClassified -and -not $nativeProcessResult.SplitStderrClassified -and $nativeProcessResult.SplitCombinedClassified) 'Split-stream Vulkan retry did not require the deterministic bounded stdout-then-stderr combination.'
    Assert-True ($nativeProcessResult.OrdinaryStdout -ceq 'ordinary stdout' -and $nativeProcessResult.OrdinaryStderr -ceq 'ordinary stderr') 'Ordinary Invoke-NativeProcess success callers lost separate stdout/stderr behavior.'
    Assert-True ($nativeProcessResult.OrdinaryFailureMessage.Contains('Ordinary failure fixture failed. Exit code 19. ordinary failure detail')) 'Ordinary Invoke-NativeProcess failure callers lost the expected failure detail.'
    Assert-True ($nativeProcessResult.OversizedFailureMessage.Contains('Child process output exceeded the bounded in-memory diagnostic capture')) 'Oversized native-process diagnostics were not rejected before retry classification.'
    Assert-True (-not $nativeProcessResult.OversizedClassified) 'Oversized native-process diagnostics were eligible for CMake bootstrap retry classification.'
    Assert-True ($nativeProcessResult.UnterminatedExceeded -and -not $nativeProcessResult.UnterminatedClassified) 'An overlong unterminated line was not a typed non-retryable overflow.'
    Assert-True ($nativeProcessResult.CharacterBudgetExceeded -and -not $nativeProcessResult.CharacterBudgetClassified) 'The per-stream character budget was not enforced as a non-retryable overflow.'
    Assert-True $nativeProcessResult.HighVolumeClassified 'High-volume split-stream output was not drained and classified deterministically.'
    Assert-True ($nativeProcessResult.EarlyMarkersOverflowExceeded -and -not $nativeProcessResult.EarlyMarkersOverflowClassified) 'Valid early markers remained retryable after a later capture overflow.'
    Assert-True ($nativeProcessResult.DefaultSuccessfulOverflowExceeded -and -not $nativeProcessResult.DefaultSuccessfulOverflowClassified) 'An ordinary successful child escaped fail-closed diagnostic capture overflow handling.'
    Assert-True ($nativeProcessResult.AnnotatedSuccessfulOverflowReturned -and
        [string]::IsNullOrEmpty($nativeProcessResult.AnnotatedSuccessfulOverflowStdout) -and
        [string]::IsNullOrEmpty($nativeProcessResult.AnnotatedSuccessfulOverflowStderr)) 'The annotated unused-output success did not tolerate overflow without exposing truncated output.'
    Assert-True ($nativeProcessResult.AnnotatedFailedOverflowExceeded -and
        $nativeProcessResult.AnnotatedFailedOverflowExitCode -eq 47 -and
        $nativeProcessResult.AnnotatedFailedOverflowMessage.Contains('Child process output exceeded the bounded in-memory diagnostic capture') -and
        $nativeProcessResult.AnnotatedFailedOverflowMessage.Length -le 256 -and
        -not $nativeProcessResult.AnnotatedFailedOverflowMessage.Contains('sensitive failed diagnostic noise') -and
        -not $nativeProcessResult.AnnotatedFailedOverflowClassified) 'Annotated nonzero overflow was not a bounded, sanitized, retry-ineligible failure.'
}
finally {
    Remove-Item -LiteralPath $nativeProcessHarness -Force -ErrorAction SilentlyContinue
}
if ($CmakeRetryDiagnosticsOnly) {
    Write-Output 'Windows GPU worker-pack CMake retry diagnostic tests passed.'
    return
}
$topologyRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("scribe-pack-cmake-topology-$([guid]::NewGuid().ToString('N'))")
try {
    $buildDirectory = Join-Path $topologyRoot 'cargo\release\build\transcribe-cpp-sys-0123456789abcdef\out\build'
    $outsideDirectory = Join-Path $topologyRoot 'outside'
    New-Item -ItemType Directory -Path $buildDirectory -Force | Out-Null
    New-Item -ItemType Directory -Path $outsideDirectory -Force | Out-Null
    $sentinel = Join-Path $outsideDirectory 'must-not-delete.txt'
    [System.IO.File]::WriteAllText($sentinel, 'sentinel')
    New-Item -ItemType Junction -Path (Join-Path $buildDirectory 'escaped') -Target $outsideDirectory | Out-Null
    $rejected = $false
    try { Assert-ScribeGpuWorkerNoReparseDescendants $buildDirectory } catch { $rejected = $true }
    Assert-True $rejected 'CMake bootstrap deletion topology accepted a descendant junction.'
    Assert-True (Test-Path -LiteralPath $sentinel -PathType Leaf) 'CMake bootstrap topology validation deleted outside-scope data.'
    $regularFileRejected = $false
    try { $null = Get-ScribeGpuWorkerPhysicalDirectory $sentinel 'test file' } catch { $regularFileRejected = $true }
    Assert-True $regularFileRejected 'CMake bootstrap topology accepted a regular file as a directory.'
}
finally {
    if (Test-Path -LiteralPath $topologyRoot) { Remove-Item -LiteralPath $topologyRoot -Recurse -Force }
}
$buildSource = Get-Content -LiteralPath $buildScript -Raw
$deletionGuardAt = $buildSource.IndexOf('Assert-ScribeGpuWorkerNoReparseDescendants $currentBuild.FullName')
$inventoryGuardAt = $buildSource.IndexOf('$currentEntries = @(Get-ChildItem -LiteralPath $currentTcs.FullName -Force)')
$deletionAt = $buildSource.IndexOf('Remove-Item -LiteralPath $buildDirectory -Recurse -Force')
Assert-True ($deletionGuardAt -ge 0 -and $deletionGuardAt -lt $deletionAt) 'Builder deletion is not guarded by descendant reparse validation.'
Assert-True ($inventoryGuardAt -ge 0 -and $inventoryGuardAt -lt $deletionAt) 'Builder deletion is not guarded by current OUT_DIR inventory validation.'
. $vulkanPackHelperScript
. $cudaInventoryScript
& $cudaPackInputsTestScript | Out-Null
$checkedInToolchainContract = Get-Content -LiteralPath `
    (Join-Path $repositoryRoot 'runtime-manifests\gpu-worker-toolchain-windows-x64.json') `
    -Raw | ConvertFrom-Json
$checkedInCudaInventory = @($checkedInToolchainContract.cuda.production_inventory)
Assert-True ($checkedInCudaInventory.Count -eq 1727) 'Checked-in CUDA production inventory must contain the supplier-bound 1,727 files.'
$checkedInRequiredCudaInputs = @(
    @($checkedInToolchainContract.cuda.required_files) +
    @($checkedInToolchainContract.cuda.packaged_runtime_imports | ForEach-Object { "bin/$_" }) +
    @(Get-ScribeCudaPackNoticeContract | ForEach-Object { $_.SourceRelativePath })
)
$null = ConvertTo-AuthenticatedCudaInventory `
    $checkedInCudaInventory `
    $checkedInRequiredCudaInputs
for ($cudaInventoryIndex = 1; $cudaInventoryIndex -lt $checkedInCudaInventory.Count; $cudaInventoryIndex++) {
    $previousCudaInventoryPath = [string]$checkedInCudaInventory[$cudaInventoryIndex - 1].path
    $currentCudaInventoryPath = [string]$checkedInCudaInventory[$cudaInventoryIndex].path
    Assert-True `
        ([System.StringComparer]::Ordinal.Compare($previousCudaInventoryPath, $currentCudaInventoryPath) -lt 0) `
        'Checked-in CUDA production inventory is not in strict ordinal path order.'
}
$checkedInCudaPins = @{
    'bin/cublas64_12.dll' = '9513540e4ec4c51ee9e7304138c2cc255c29a8c181f9e80c38efa25738becd99'
    'bin/cublasLt64_12.dll' = 'b199d1ff892a81b7fd3d57ba1781549609b41500b36008fef326038393ad46c7'
    'bin/cudart64_12.dll' = 'c2c9a9c22a9bcba90e261825968836787b331038047a26770cffb7a583c28344'
    'licenses/cuda_cudart/LICENSE' = 'e2c71babfd18a8e69542dd7e9ca018f9caa438094001a58e6bc4d8c999bf0d07'
    'licenses/libcublas/LICENSE' = 'e2c71babfd18a8e69542dd7e9ca018f9caa438094001a58e6bc4d8c999bf0d07'
}
foreach ($checkedInCudaPin in $checkedInCudaPins.GetEnumerator()) {
    $matchingCheckedInCudaPin = @($checkedInCudaInventory | Where-Object {
        [string]$_.path -ceq [string]$checkedInCudaPin.Key -and
        [string]$_.sha256 -ceq [string]$checkedInCudaPin.Value
    })
    Assert-True `
        ($matchingCheckedInCudaPin.Count -eq 1) `
        "Checked-in CUDA production inventory lost exact pin $($checkedInCudaPin.Key)."
}
$autoQualificationReport = Join-Path ([System.IO.Path]::GetTempPath()) "scribe-gpu-auto-qualification-$([guid]::NewGuid().ToString('N')).txt"
try {
    & $autoQualificationReportScript -OutputPath $autoQualificationReport | Out-Null
    $report = [System.IO.File]::ReadAllText($autoQualificationReport)
    Assert-True ($report.Contains('mode: default_deny')) 'GPU Auto qualification report lost default-deny mode.'
    Assert-True ($report.Contains('qualified_entries: 0')) 'Checked-in GPU Auto qualification manifest must contain zero production entries.'
    Assert-True ($report.Contains('no GPU backend is eligible for Auto')) 'GPU Auto qualification report lost CPU-safe default-deny evidence.'
}
finally {
    Remove-Item -LiteralPath $autoQualificationReport -Force -ErrorAction SilentlyContinue
}
$autoQualificationFixtureRoot = Join-Path ([System.IO.Path]::GetTempPath()) "scribe-gpu-auto-qualification-fixtures-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $autoQualificationFixtureRoot | Out-Null
$validAutoQualificationManifest = '{"schema_version":2,"mode":"default_deny","target_os":"windows","target_arch":"x86_64","entries":[{"pack":{"pack_id":"scribe-cuda-windows-x64","pack_version":"1.0.0","pack_digest":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","security_epoch":7,"runtime_abi":3},"model_digest":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","backend":"cuda","provider_id":"transcribe-cpp-ggml-cuda","vendor":"nvidia","device_class":"discrete_gpu","minimum_total_memory_bytes":8589934592,"minimum_available_memory_bytes":4294967296,"driver":{"kind":"exact","value":"windows-display:32.0.16.1088"},"evidence":{"id":"windows-nvidia-cuda-fixture-v1","cold_runs":5,"warm_runs":20,"gpu_p95_ms":110,"cpu_p95_ms":100,"correctness_verified":true,"reliability_verified":true,"cold_evidence_sha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc","warm_evidence_sha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc","transcript_parity_evidence_sha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"}}]}'
try {
    $fixtureManifest = Join-Path $autoQualificationFixtureRoot 'valid.json'
    [System.IO.File]::WriteAllText($fixtureManifest, $validAutoQualificationManifest, [System.Text.UTF8Encoding]::new($false))
    $validReport = Invoke-NativeProcess `
        (Join-Path $PSHOME 'pwsh.exe') `
        @('-NoProfile', '-File', $autoQualificationReportScript, '-ManifestPath', $fixtureManifest)
    Assert-True ($validReport.Stdout.Contains('qualified_entries: 1')) 'Valid GPU Auto qualification evidence was rejected by the CI reporter.'
    $repeatReport = Invoke-NativeProcess `
        (Join-Path $PSHOME 'pwsh.exe') `
        @('-NoProfile', '-File', $autoQualificationReportScript, '-ManifestPath', $fixtureManifest)
    Assert-True ($validReport.Stdout -ceq $repeatReport.Stdout) 'GPU Auto qualification report output is not deterministic.'

    $invalidAutoQualificationFixtures = [ordered]@{
        'unknown root field' = $validAutoQualificationManifest.Replace(',"entries":', ',"unexpected":true,"entries":')
        'string correctness boolean' = $validAutoQualificationManifest.Replace('"correctness_verified":true', '"correctness_verified":"false"')
        'string cold-run count' = $validAutoQualificationManifest.Replace('"cold_runs":5', '"cold_runs":"5"')
        'insufficient cold runs' = $validAutoQualificationManifest.Replace('"cold_runs":5', '"cold_runs":4')
        'insufficient warm runs' = $validAutoQualificationManifest.Replace('"warm_runs":20', '"warm_runs":19')
        'p95 slower than threshold' = $validAutoQualificationManifest.Replace('"gpu_p95_ms":110', '"gpu_p95_ms":111')
        'false correctness evidence' = $validAutoQualificationManifest.Replace('"correctness_verified":true', '"correctness_verified":false')
        'false reliability evidence' = $validAutoQualificationManifest.Replace('"reliability_verified":true', '"reliability_verified":false')
        'bad evidence digest' = $validAutoQualificationManifest.Replace(('"cold_evidence_sha256":"' + ('c' * 64) + '"'), ('"cold_evidence_sha256":"' + ('C' * 64) + '"'))
        'backend-provider mismatch' = $validAutoQualificationManifest.Replace('"provider_id":"transcribe-cpp-ggml-cuda"', '"provider_id":"transcribe-cpp-ggml-vulkan"')
        'CUDA-vendor mismatch' = $validAutoQualificationManifest.Replace('"vendor":"nvidia"', '"vendor":"amd"')
        'zero available-memory minimum' = $validAutoQualificationManifest.Replace('"minimum_available_memory_bytes":4294967296', '"minimum_available_memory_bytes":0')
        'available-memory minimum above total' = $validAutoQualificationManifest.Replace('"minimum_available_memory_bytes":4294967296', '"minimum_available_memory_bytes":8589934593')
        'noncanonical pack component' = $validAutoQualificationManifest.Replace('"pack_id":"scribe-cuda-windows-x64"', '"pack_id":"bad:pack"')
        'unsafe driver identity' = $validAutoQualificationManifest.Replace('windows-display:32.0.16.1088', 'windows-display:\override')
        'noncanonical document formatting' = (($validAutoQualificationManifest | ConvertFrom-Json -Depth 16) | ConvertTo-Json -Depth 16)
    }
    $acceptedInvalidFixtures = [System.Collections.Generic.List[string]]::new()
    foreach ($fixture in $invalidAutoQualificationFixtures.GetEnumerator()) {
        $invalidManifest = Join-Path $autoQualificationFixtureRoot (($fixture.Key -replace '[^A-Za-z0-9]', '-') + '.json')
        [System.IO.File]::WriteAllText($invalidManifest, [string]$fixture.Value, [System.Text.UTF8Encoding]::new($false))
        $invalidResult = Invoke-NativeProcess `
            (Join-Path $PSHOME 'pwsh.exe') `
            @('-NoProfile', '-File', $autoQualificationReportScript, '-ManifestPath', $invalidManifest) `
            -AllowFailure
        if ($invalidResult.ExitCode -eq 0) {
            $acceptedInvalidFixtures.Add([string]$fixture.Key)
        }
    }
    Assert-True `
        ($acceptedInvalidFixtures.Count -eq 0) `
        "GPU Auto qualification reporter accepted invalid fixtures: $($acceptedInvalidFixtures -join ', ')"
}
finally {
    Remove-Item -LiteralPath $autoQualificationFixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
}
$prepareSource = Get-Content -LiteralPath $prepareScript -Raw
Assert-True `
    (-not $prepareSource.Contains('-CargoTargetDirectory')) `
    'Production pack preparation must let each builder allocate its fresh isolated LocalApplicationData target.'
$buildSource = Get-Content -LiteralPath $buildScript -Raw
Assert-True `
    (-not $buildSource.Contains('visual_studio_installation_version')) `
    'GPU pack builds must pin compiler payloads instead of the mutable Visual Studio shell version.'
foreach ($requiredToolchainBinding in @(
    'preferred_component_id',
    'toolset_version',
    'windows_sdk_version',
    'Invoke-PinnedVcVarsEnvironment',
    'Resolve-PinnedMsvcPayloadProfile',
    'CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER',
    "CMAKE_GENERATOR'] = 'NMake Makefiles'"
)) {
    Assert-True `
        ($buildSource.Contains($requiredToolchainBinding)) `
        "GPU pack build lost exact toolchain binding: $requiredToolchainBinding"
}

$toolchainOutput = Join-Path ([System.IO.Path]::GetTempPath()) 'scribe-gpu-toolchain-check-unused'
$toolchainEnvironmentNames = @(
    'Path', 'INCLUDE', 'LIB', 'LIBPATH', 'VCINSTALLDIR',
    'VCToolsInstallDir', 'VCToolsVersion', 'VSINSTALLDIR',
    'WindowsSdkDir', 'WindowsSDKVersion', 'WindowsSdkBinPath',
    'WindowsSdkVerBinPath', 'UniversalCRTSdkDir', 'UCRTVersion',
    'Platform', 'VSCMD_ARG_HOST_ARCH', 'VSCMD_ARG_TGT_ARCH',
    'VSCMD_ARG_VCVARS_VER', 'VSCMD_ARG_winsdk', 'CC', 'CXX', 'AR',
    'CC_x86_64_pc_windows_msvc', 'CXX_x86_64_pc_windows_msvc',
    'AR_x86_64_pc_windows_msvc', 'CMAKE_C_COMPILER',
    'CMAKE_CXX_COMPILER', 'CMAKE_LINKER', 'CMAKE_AR',
    'CMAKE_MAKE_PROGRAM', 'CMAKE_GENERATOR',
    'CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER'
)
$toolchainEnvironmentBefore = @{}
foreach ($name in $toolchainEnvironmentNames) {
    $value = Get-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
    $toolchainEnvironmentBefore[$name] = [pscustomobject]@{
        Exists = $null -ne $value
        Value = if ($null -eq $value) { $null } else { [string]$value.Value }
    }
}
$exportedPinnedEnvironment = @(& $buildScript `
    -Backend Vulkan `
    -PackVersion '0.1.0-fixture' `
    -OutputDirectory $toolchainOutput `
    -SigningMode Fixture `
    -ToolchainCheckOnly `
    -ExportPinnedMsvcEnvironment)
$toolchainExportSucceeded = $?
Assert-True ($toolchainExportSucceeded -and $exportedPinnedEnvironment.Count -eq 1) 'Pinned MSVC environment export did not return one validated document.'
try {
    $exportedPinnedEnvironment = [string]$exportedPinnedEnvironment[0] | ConvertFrom-Json
}
catch {
    throw 'Pinned MSVC environment export was not canonical JSON.'
}
Assert-True ($exportedPinnedEnvironment.schema_version -eq 1) 'Pinned MSVC environment export has an unexpected schema.'
$exportedNames = @($exportedPinnedEnvironment.environment.PSObject.Properties.Name | Sort-Object)
$expectedExportedNames = @(
    'Path', 'INCLUDE', 'LIB', 'LIBPATH', 'VCINSTALLDIR',
    'VCToolsInstallDir', 'VCToolsVersion', 'VSINSTALLDIR',
    'WindowsSdkDir', 'WindowsSDKVersion', 'WindowsSdkBinPath',
    'WindowsSdkVerBinPath', 'UniversalCRTSdkDir', 'UCRTVersion',
    'Platform', 'VSCMD_ARG_HOST_ARCH', 'VSCMD_ARG_TGT_ARCH',
    'VSCMD_ARG_VCVARS_VER', 'VSCMD_ARG_winsdk', 'CC', 'CXX', 'AR',
    'CC_x86_64_pc_windows_msvc', 'CXX_x86_64_pc_windows_msvc',
    'AR_x86_64_pc_windows_msvc', 'CMAKE_C_COMPILER',
    'CMAKE_CXX_COMPILER', 'CMAKE_LINKER', 'CMAKE_AR',
    'CMAKE_MAKE_PROGRAM', 'CMAKE_GENERATOR',
    'CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER'
) | Sort-Object
Assert-True `
    ($exportedNames.Count -eq $expectedExportedNames.Count -and
    -not (Compare-Object -ReferenceObject $expectedExportedNames -DifferenceObject $exportedNames -CaseSensitive)) `
    'Pinned MSVC environment export has an unexpected field set.'
foreach ($name in $toolchainEnvironmentNames) {
    $before = $toolchainEnvironmentBefore[$name]
    $after = Get-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
    Assert-True (($null -ne $after) -eq $before.Exists) "Pinned MSVC export changed whether process environment variable $name exists."
    if ($before.Exists) { Assert-True ([string]$after.Value -ceq [string]$before.Value) "Pinned MSVC export changed process environment variable $name." }
}
& $buildScript `
    -Backend Vulkan `
    -PackVersion '0.1.0-fixture' `
    -OutputDirectory $toolchainOutput `
    -SigningMode Fixture `
    -ToolchainCheckOnly | Out-Null
foreach ($name in $toolchainEnvironmentNames) {
    $before = $toolchainEnvironmentBefore[$name]
    $after = Get-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
    Assert-True `
        (($null -ne $after) -eq $before.Exists) `
        "Toolchain-only validation changed whether process environment variable $name exists."
    if ($before.Exists) {
        Assert-True `
            ([string]$after.Value -ceq [string]$before.Value) `
            "Toolchain-only validation changed process environment variable $name."
    }
}

$toolchainManifest = Join-Path $repositoryRoot 'runtime-manifests\gpu-worker-toolchain-windows-x64.json'
$toolchainFixtureRoot = Join-Path `
    ([System.IO.Path]::GetTempPath()) `
    "scribe-toolchain-contract-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $toolchainFixtureRoot | Out-Null
try {
    $wrongHashContract = Get-Content -LiteralPath $toolchainManifest -Raw | ConvertFrom-Json
    foreach ($profile in @($wrongHashContract.msvc.payload_profiles)) {
        $profile.tools.cl.sha256 = '0' * 64
    }
    $wrongHashPath = Join-Path $toolchainFixtureRoot 'wrong-cl-hash.json'
    [System.IO.File]::WriteAllText(
        $wrongHashPath,
        ($wrongHashContract | ConvertTo-Json -Depth 16),
        [System.Text.UTF8Encoding]::new($false)
    )
    $wrongHashRejected = $false
    try {
        & $buildScript `
            -Backend Vulkan `
            -PackVersion '0.1.0-fixture' `
            -OutputDirectory $toolchainOutput `
            -SigningMode Fixture `
            -ToolchainManifestPath $wrongHashPath `
            -ToolchainCheckOnly | Out-Null
    }
    catch {
        $wrongHashRejected = $_.Exception.Message.Contains(
            'MSVC tool payload does not match exactly one approved profile'
        )
    }
    Assert-True $wrongHashRejected 'Wrong pinned compiler identity was not rejected.'

    $wrongComponentContract = Get-Content -LiteralPath $toolchainManifest -Raw | ConvertFrom-Json
    $wrongComponentContract.msvc.preferred_component_id = `
        'Microsoft.VisualStudio.Component.VC.14.43.17.13.x86.x64'
    $wrongComponentPath = Join-Path $toolchainFixtureRoot 'wrong-component.json'
    [System.IO.File]::WriteAllText(
        $wrongComponentPath,
        ($wrongComponentContract | ConvertTo-Json -Depth 16),
        [System.Text.UTF8Encoding]::new($false)
    )
    $wrongComponentRejected = $false
    try {
        & $buildScript `
            -Backend Vulkan `
            -PackVersion '0.1.0-fixture' `
            -OutputDirectory $toolchainOutput `
            -SigningMode Fixture `
            -ToolchainManifestPath $wrongComponentPath `
            -ToolchainCheckOnly | Out-Null
    }
    catch {
        $wrongComponentRejected = $_.Exception.Message.Contains(
            'violates the reviewed Windows x64 static-runtime contract'
        )
    }
    Assert-True $wrongComponentRejected 'Wrong MSVC compatibility component was not rejected.'
}
finally {
    Remove-Item -LiteralPath $toolchainFixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
}

$productionArgumentsFailedClosed = $false
try {
    & $buildScript `
        -Backend Vulkan `
        -PackVersion '0.1.0-production' `
        -OutputDirectory $toolchainOutput | Out-Null
}
catch {
    $productionArgumentsFailedClosed = $_.Exception.Message.Contains(
        'externally supplied PKCS#8 private key path and reviewed key ID'
    )
}
Assert-True $productionArgumentsFailedClosed 'Production pack build did not fail before compilation when signing authority was absent.'
Assert-True (-not (Test-Path -LiteralPath $toolchainOutput)) 'Failed production signing gate created a pack output.'

$longTargetRejected = $false
try {
    & $buildScript `
        -Backend Vulkan `
        -PackVersion '0.1.0-fixture' `
        -OutputDirectory $toolchainOutput `
        -SigningMode Fixture `
        -CargoTargetDirectory (Join-Path $repositoryRoot 'target-native-build-not-short') | Out-Null
}
catch {
    $longTargetRejected = $_.Exception.Message.Contains(
        'one direct child of the short LocalApplicationData build root'
    )
}
Assert-True $longTargetRejected 'Native GPU pack build accepted a repository-local Cargo target.'
Assert-True (-not (Test-Path -LiteralPath $toolchainOutput)) 'Rejected native build target created a pack output.'

$previousCudaPath = $env:CUDA_PATH
$emptyCudaContractRoot = Join-Path `
    ([System.IO.Path]::GetTempPath()) `
    "scribe-empty-cuda-contract-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $emptyCudaContractRoot | Out-Null
try {
    $emptyCudaContract = Get-Content -LiteralPath $toolchainManifest -Raw | ConvertFrom-Json
    $emptyCudaContract.cuda.production_inventory = @()
    $emptyCudaContractPath = Join-Path $emptyCudaContractRoot 'gpu-worker-toolchain-windows-x64.json'
    [System.IO.File]::WriteAllText(
        $emptyCudaContractPath,
        ($emptyCudaContract | ConvertTo-Json -Depth 16),
        [System.Text.UTF8Encoding]::new($false)
    )
    $productionCudaFailedClosed = $false
    try {
        & $buildScript `
            -Backend Cuda `
            -PackVersion '0.1.0-production-contract' `
            -OutputDirectory $toolchainOutput `
            -SigningMode Production `
            -ToolchainManifestPath $emptyCudaContractPath `
            -ToolchainCheckOnly | Out-Null
    }
    catch {
        $productionCudaFailedClosed = $_.Exception.Message.Contains(
            'Production CUDA inputs are unprovisioned'
        )
    }
    Assert-True $productionCudaFailedClosed 'Production CUDA accepted unauthenticated same-version toolkit inputs.'
    Assert-True (-not (Test-Path -LiteralPath $toolchainOutput)) 'Rejected unauthenticated CUDA contract created a pack output.'

    $env:CUDA_PATH = Join-Path ([System.IO.Path]::GetTempPath()) 'scribe-absent-cuda-v12.8'
    $cudaFailedClosed = $false
    try {
        & $buildScript `
            -Backend Cuda `
            -PackVersion '0.1.0-fixture' `
            -OutputDirectory $toolchainOutput `
            -SigningMode Fixture `
            -ToolchainCheckOnly | Out-Null
    }
    catch {
        $cudaFailedClosed = $_.Exception.Message.Contains('Pinned CUDA Toolkit 12.8 is missing')
    }
    Assert-True $cudaFailedClosed 'Missing pinned CUDA Toolkit did not fail with the expected clear gate.'
}
finally {
    $env:CUDA_PATH = $previousCudaPath
    $canonicalEmptyCudaContractRoot = [System.IO.Path]::GetFullPath($emptyCudaContractRoot)
    $expectedEmptyCudaContractPrefix = [System.IO.Path]::GetFullPath(
        (Join-Path ([System.IO.Path]::GetTempPath()) 'scribe-empty-cuda-contract-')
    )
    if (-not $canonicalEmptyCudaContractRoot.StartsWith(
        $expectedEmptyCudaContractPrefix,
        [System.StringComparison]::OrdinalIgnoreCase
    )) {
        throw 'Refusing to clean an empty CUDA contract fixture outside the dedicated temp prefix.'
    }
    Remove-Item -LiteralPath $canonicalEmptyCudaContractRoot -Recurse -Force -ErrorAction SilentlyContinue
}

$cudaInventoryTestRoot = Join-Path `
    ([System.IO.Path]::GetTempPath()) `
    "scribe-cuda-inventory-$([guid]::NewGuid().ToString('N'))"
$cudaSdkRoot = Join-Path $cudaInventoryTestRoot 'v12.8'
$cudaJunction = Join-Path $cudaSdkRoot 'junction'
New-Item -ItemType Directory -Path $cudaSdkRoot | Out-Null
try {
    $cudaInventoryPaths = @(
        'bin/nvcc.exe',
        'bin/cudafe++.exe',
        'include/cuda.h',
        'lib/x64/cudart_static.lib',
        'lib/x64/cublas.lib',
        'lib/x64/cublasLt.lib',
        'lib/x64/cuda.lib',
        'bin/cublas64_12.dll',
        'bin/cublasLt64_12.dll',
        'bin/cudart64_12.dll',
        'docs/license.txt'
    )
    foreach ($relative in $cudaInventoryPaths) {
        $path = Join-Path $cudaSdkRoot $relative.Replace('/', '\')
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force
        [System.IO.File]::WriteAllText(
            $path,
            "authenticated CUDA fixture: $relative",
            [System.Text.UTF8Encoding]::new($false)
        )
    }
    $cudaInventory = @($cudaInventoryPaths | ForEach-Object {
        $path = Join-Path $cudaSdkRoot $_.Replace('/', '\')
        [pscustomobject]@{
            path = $_
            sha256 = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    })
    $requiredCudaInventoryPaths = @(
        'bin/nvcc.exe',
        'include/cuda.h',
        'lib/x64/cudart_static.lib',
        'lib/x64/cublas.lib',
        'lib/x64/cublasLt.lib',
        'lib/x64/cuda.lib',
        'bin/cublas64_12.dll',
        'bin/cublaslt64_12.dll',
        'bin/cudart64_12.dll'
    )

    Assert-AuthenticatedCudaSdkInventory `
        $cudaSdkRoot `
        $cudaInventory `
        $requiredCudaInventoryPaths

    $missingRequiredCudaInventoryRejected = $false
    try {
        $null = ConvertTo-AuthenticatedCudaInventory `
            $cudaInventory `
            @($requiredCudaInventoryPaths + @('bin/curand64_10.dll'))
    }
    catch {
        $missingRequiredCudaInventoryRejected = $_.Exception.Message.Contains(
            'omitted required input: bin/curand64_10.dll'
        )
    }
    Assert-True $missingRequiredCudaInventoryRejected 'Production CUDA inventory accepted an omitted required path.'

    $wrongCaseCudaInventory = @($cudaInventory | ForEach-Object {
        [pscustomobject]@{
            path = if ($_.path -ceq 'bin/cublasLt64_12.dll') {
                'bin/cublaslt64_12.dll'
            } else {
                $_.path
            }
            sha256 = $_.sha256
        }
    })
    $wrongCudaCaseRejected = $false
    try {
        Assert-AuthenticatedCudaSdkInventory `
            $cudaSdkRoot `
            $wrongCaseCudaInventory `
            $requiredCudaInventoryPaths
    }
    catch {
        $wrongCudaCaseRejected = $_.Exception.Message.Contains(
            'unexpected, duplicate, or case-colliding file'
        )
    }
    Assert-True $wrongCudaCaseRejected 'Production CUDA inventory accepted a path whose case differs from the physical file.'

    $caseCollidingCudaInventory = @($cudaInventory) + @(
        [pscustomobject]@{
            path = 'bin/cublaslt64_12.dll'
            sha256 = ($cudaInventory | Where-Object {
                $_.path -ceq 'bin/cublasLt64_12.dll'
            }).sha256
        }
    )
    $caseCollidingCudaInventoryRejected = $false
    try {
        $null = ConvertTo-AuthenticatedCudaInventory `
            $caseCollidingCudaInventory `
            $requiredCudaInventoryPaths
    }
    catch {
        $caseCollidingCudaInventoryRejected = $_.Exception.Message.Contains(
            'duplicate, unsafe, or noncanonical entry'
        )
    }
    Assert-True $caseCollidingCudaInventoryRejected 'Production CUDA inventory accepted two case variants of one path.'

    $wrongHashInventory = @($cudaInventory | ForEach-Object {
        [pscustomobject]@{
            path = $_.path
            sha256 = if ($_.path -ceq 'include/cuda.h') { '0' * 64 } else { $_.sha256 }
        }
    })
    $wrongCudaHashRejected = $false
    try {
        Assert-AuthenticatedCudaSdkInventory `
            $cudaSdkRoot `
            $wrongHashInventory `
            $requiredCudaInventoryPaths
    }
    catch {
        $wrongCudaHashRejected = $_.Exception.Message.Contains('SHA-256 mismatch')
    }
    Assert-True $wrongCudaHashRejected 'Production CUDA inventory accepted an altered file hash.'

    $wrongCudafeHashInventory = @($cudaInventory | ForEach-Object {
        [pscustomobject]@{
            path = $_.path
            sha256 = if ($_.path -ceq 'bin/cudafe++.exe') { '0' * 64 } else { $_.sha256 }
        }
    })
    $wrongCudafeHashRejected = $false
    try {
        Assert-AuthenticatedCudaSdkInventory `
            $cudaSdkRoot `
            $wrongCudafeHashInventory `
            $requiredCudaInventoryPaths
    }
    catch {
        $wrongCudafeHashRejected = $_.Exception.Message.Contains('SHA-256 mismatch')
    }
    Assert-True $wrongCudafeHashRejected 'Production CUDA inventory accepted an altered cudafe++ hash.'

    foreach ($malformedPlusCudaPath in @(
        'bin/cudafe++.exe:stream',
        'bin/cudafe++?.exe',
        '/bin/cudafe++.exe',
        'bin//cudafe++.exe',
        'bin/cudafe++ .exe',
        'bin/cudafe++.exe ',
        "bin/cudafe++.exe`n",
        "bin/cudafe++.exe`r`n",
        'bin/./cudafe++.exe',
        'bin/../cudafe++.exe'
    )) {
        $malformedPlusCudaPathRejected = $false
        try {
            $null = ConvertTo-AuthenticatedCudaInventory `
                @([pscustomobject]@{
                    path = $malformedPlusCudaPath
                    sha256 = '0' * 64
                }) `
                @()
        }
        catch {
            $malformedPlusCudaPathRejected = $_.Exception.Message.Contains(
                'duplicate, unsafe, or noncanonical entry'
            )
        }
        Assert-True $malformedPlusCudaPathRejected `
            "Production CUDA inventory accepted malformed plus-bearing path: $malformedPlusCudaPath"
    }

    $caseCollidingPlusCudaInventory = @($cudaInventory) + @(
        [pscustomobject]@{
            path = 'bin/CUDAFE++.EXE'
            sha256 = ($cudaInventory | Where-Object {
                $_.path -ceq 'bin/cudafe++.exe'
            }).sha256
        }
    )
    $caseCollidingPlusCudaInventoryRejected = $false
    try {
        $null = ConvertTo-AuthenticatedCudaInventory `
            $caseCollidingPlusCudaInventory `
            @()
    }
    catch {
        $caseCollidingPlusCudaInventoryRejected = $_.Exception.Message.Contains(
            'duplicate, unsafe, or noncanonical entry'
        )
    }
    Assert-True $caseCollidingPlusCudaInventoryRejected `
        'Production CUDA inventory accepted case-colliding cudafe++ paths.'

    $missingCudaFile = Join-Path $cudaSdkRoot 'docs\license.txt'
    Remove-Item -LiteralPath $missingCudaFile -Force
    $missingCudaFileRejected = $false
    try {
        Assert-AuthenticatedCudaSdkInventory `
            $cudaSdkRoot `
            $cudaInventory `
            $requiredCudaInventoryPaths
    }
    catch {
        $missingCudaFileRejected = $_.Exception.Message.Contains(
            'omitted authenticated inventory entries'
        )
    }
    Assert-True $missingCudaFileRejected 'Production CUDA inventory accepted a missing file.'
    [System.IO.File]::WriteAllText(
        $missingCudaFile,
        'authenticated CUDA fixture: docs/license.txt',
        [System.Text.UTF8Encoding]::new($false)
    )

    $unexpectedCudaFile = Join-Path $cudaSdkRoot 'bin\unexpected.dll'
    [System.IO.File]::WriteAllBytes($unexpectedCudaFile, [byte[]](1, 2, 3))
    $unexpectedCudaFileRejected = $false
    try {
        Assert-AuthenticatedCudaSdkInventory `
            $cudaSdkRoot `
            $cudaInventory `
            $requiredCudaInventoryPaths
    }
    catch {
        $unexpectedCudaFileRejected = $_.Exception.Message.Contains(
            'unexpected, duplicate, or case-colliding file'
        )
    }
    Assert-True $unexpectedCudaFileRejected 'Production CUDA inventory accepted an unexpected file.'
    Remove-Item -LiteralPath $unexpectedCudaFile -Force

    $cudaJunctionTarget = Join-Path $cudaInventoryTestRoot 'junction-target'
    New-Item -ItemType Directory -Path $cudaJunctionTarget | Out-Null
    New-Item -ItemType Junction -Path $cudaJunction -Target $cudaJunctionTarget | Out-Null
    $cudaJunctionRejected = $false
    try {
        Assert-AuthenticatedCudaSdkInventory `
            $cudaSdkRoot `
            $cudaInventory `
            $requiredCudaInventoryPaths
    }
    catch {
        $cudaJunctionRejected = $_.Exception.Message.Contains('link or reparse point')
    }
    Assert-True $cudaJunctionRejected 'Production CUDA inventory accepted a reparse entry.'
    Remove-Item -LiteralPath $cudaJunction -Force

    $cudaAdsFile = Join-Path $cudaSdkRoot 'include\cuda.h'
    [System.IO.File]::WriteAllText(
        "${cudaAdsFile}:scribe-test",
        'untrusted alternate stream',
        [System.Text.UTF8Encoding]::new($false)
    )
    $cudaAdsRejected = $false
    try {
        Assert-AuthenticatedCudaSdkInventory `
            $cudaSdkRoot `
            $cudaInventory `
            $requiredCudaInventoryPaths
    }
    catch {
        $cudaAdsRejected = $_.Exception.Message.Contains('alternate data stream')
    }
    Assert-True $cudaAdsRejected 'Production CUDA inventory accepted an alternate data stream.'
}
finally {
    if (Test-Path -LiteralPath $cudaJunction) {
        $junctionItem = Get-Item -LiteralPath $cudaJunction -Force
        if (($junctionItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            Remove-Item -LiteralPath $cudaJunction -Force
        }
    }
    $canonicalCudaTestRoot = [System.IO.Path]::GetFullPath($cudaInventoryTestRoot)
    $expectedCudaTempPrefix = [System.IO.Path]::GetFullPath(
        (Join-Path ([System.IO.Path]::GetTempPath()) 'scribe-cuda-inventory-')
    )
    if (-not $canonicalCudaTestRoot.StartsWith(
        $expectedCudaTempPrefix,
        [System.StringComparison]::OrdinalIgnoreCase
    )) {
        throw 'Refusing to clean a CUDA inventory test directory outside the dedicated temp prefix.'
    }
    Remove-Item -LiteralPath $canonicalCudaTestRoot -Recurse -Force -ErrorAction SilentlyContinue
}

if (-not $CargoTargetDirectory) {
    $CargoTargetDirectory = Join-Path $repositoryRoot 'target-gpu-pack-tool-tests'
}
$cargoTarget = [System.IO.Path]::GetFullPath($CargoTargetDirectory)
$cargo = (Get-Command cargo.exe -CommandType Application | Select-Object -First 1).Source
$git = (Get-Command git.exe -CommandType Application | Select-Object -First 1).Source
$revision = (Invoke-NativeProcess $git @('-C', $repositoryRoot, 'rev-parse', '--verify', 'HEAD')).Stdout.Trim()
$previousTarget = $env:CARGO_TARGET_DIR
$previousRevision = $env:SCRIBE_BUILD_REVISION
$previousWorkerDigest = $env:SCRIBE_BUNDLED_WORKER_SHA256
$previousBuildingWorker = $env:SCRIBE_BUILDING_WORKER
try {
    $env:CARGO_TARGET_DIR = $cargoTarget
    $env:SCRIBE_BUILD_REVISION = $revision
    $env:SCRIBE_BUNDLED_WORKER_SHA256 = $null
    $env:SCRIBE_BUILDING_WORKER = '1'
    foreach ($suite in @('windows_cuda_link::tests::', 'windows_frozen::tests::', 'manifest::tests::windows_payload_')) {
        $testArgs = @(
            'test', '--locked', '--offline',
            '--manifest-path', (Join-Path $repositoryRoot 'tools\worker-pack-author\Cargo.toml'),
            $suite
        )
        $testList = Invoke-NativeProcess $cargo ($testArgs + @('--', '--list'))
        $discovered = @($testList.Stdout -split "`r?`n" | Where-Object {
            $_.StartsWith($suite, [StringComparison]::Ordinal) -and $_.EndsWith(': test')
        })
        Assert-True ($discovered.Count -gt 0) "No worker-pack tests discovered for $suite"
        $null = Invoke-NativeProcess $cargo $testArgs
    }
    $null = Invoke-NativeProcess $cargo @(
        'build', '--locked', '--offline',
        '--bin', 'scribe-worker-pack-tool',
        '--manifest-path', (Join-Path $repositoryRoot 'tools\worker-pack-author\Cargo.toml')
    )
}
finally {
    $env:CARGO_TARGET_DIR = $previousTarget
    $env:SCRIBE_BUILD_REVISION = $previousRevision
    $env:SCRIBE_BUNDLED_WORKER_SHA256 = $previousWorkerDigest
    $env:SCRIBE_BUILDING_WORKER = $previousBuildingWorker
}

$tool = Join-Path $cargoTarget 'debug\scribe-worker-pack-tool.exe'
Assert-True (Test-Path -LiteralPath $tool -PathType Leaf) 'Pack authoring tool was not built.'
$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) "scribe-pack-tools-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $testRoot | Out-Null
try {
    $first = Join-Path $testRoot 'first'
    $second = Join-Path $testRoot 'second'
    New-FixturePayload $first
    New-FixturePayload $second
    $common = @(
        'author',
        '--backend', 'vulkan',
        '--pack-id', 'scribe-vulkan-windows-x64',
        '--pack-version', '0.1.0-fixture',
        '--provider', 'transcribe-cpp-ggml-vulkan',
        '--security-epoch', '1',
        '--worker-path', 'bin/scribe-inference-worker.exe',
        '--fixture-signing'
    )
    $firstResult = Invoke-NativeProcess $tool ($common[0..6] + @('--pack-root', $first) + $common[7..($common.Count - 1)])
    $secondResult = Invoke-NativeProcess $tool ($common[0..6] + @('--pack-root', $second) + $common[7..($common.Count - 1)])
    $firstDescriptor = $firstResult.Stdout | ConvertFrom-Json
    $secondDescriptor = $secondResult.Stdout | ConvertFrom-Json
    Assert-True ($firstDescriptor.pack_digest -ceq $secondDescriptor.pack_digest) 'Deterministic fixture pack digests differ.'
    Assert-True (
        [System.Linq.Enumerable]::SequenceEqual(
            [System.IO.File]::ReadAllBytes((Join-Path $first 'pack-manifest.json')),
            [System.IO.File]::ReadAllBytes((Join-Path $second 'pack-manifest.json'))
        )
    ) 'Deterministic fixture manifests differ.'
    Assert-True (
        [System.Linq.Enumerable]::SequenceEqual(
            [System.IO.File]::ReadAllBytes((Join-Path $first 'pack-manifest.sig')),
            [System.IO.File]::ReadAllBytes((Join-Path $second 'pack-manifest.sig'))
        )
    ) 'Deterministic fixture signatures differ.'
    $verified = Invoke-NativeProcess $tool @('verify-fixture', '--pack-root', $first)
    Assert-True (($verified.Stdout | ConvertFrom-Json).pack_digest -ceq $firstDescriptor.pack_digest) 'Fixture verifier returned a mismatched digest.'
    $review = Invoke-NativeProcess $tool @(
        'inspect-frozen-windows-pack', '--pack-root', $first,
        '--worker-source-revision', $revision, '--expected-pack-digest', $firstDescriptor.pack_digest
    ) -AllowFailure
    Assert-True ($review.ExitCode -eq 1 -and $review.Stdout.Length -eq 0 -and
        $review.Stderr.Trim() -ceq 'Scribe worker-pack tool failed: signed pack verification failed'
    ) 'Frozen pack inspection must reject fixture trust without exposing paths or emitting a proposal.'

    $cudaNoticeRoot = Join-Path $testRoot 'cuda-notices'
    New-FixturePayload $cudaNoticeRoot
    $cudaNoticeSourceRoot = Join-Path $testRoot 'cuda-notice-sources'
    New-Item -ItemType Directory -Path $cudaNoticeSourceRoot | Out-Null
    $cudaNoticeFixtures = @(
        [pscustomobject]@{
            Source = Join-Path $cudaNoticeSourceRoot 'cudart-LICENSE'
            Destination = Join-Path $cudaNoticeRoot 'licenses\cuda-cudart\LICENSE'
            Bytes = [System.Text.Encoding]::UTF8.GetBytes('fixture cudart notice bytes')
            ManifestPath = 'licenses/cuda-cudart/LICENSE'
        },
        [pscustomobject]@{
            Source = Join-Path $cudaNoticeSourceRoot 'cublas-LICENSE'
            Destination = Join-Path $cudaNoticeRoot 'licenses\cuda-cublas\LICENSE'
            Bytes = [System.Text.Encoding]::UTF8.GetBytes('fixture cublas notice bytes')
            ManifestPath = 'licenses/cuda-cublas/LICENSE'
        }
    )
    foreach ($cudaNoticeFixture in $cudaNoticeFixtures) {
        [System.IO.File]::WriteAllBytes($cudaNoticeFixture.Source, $cudaNoticeFixture.Bytes)
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $cudaNoticeFixture.Destination)
        $cudaNoticeFixture | Add-Member `
            -NotePropertyName Sha256 `
            -NotePropertyValue ((Get-FileHash -LiteralPath $cudaNoticeFixture.Source -Algorithm SHA256).Hash.ToLowerInvariant())
        Copy-AuthenticatedCudaPackFile `
            $cudaNoticeFixture.Source `
            $cudaNoticeFixture.Destination `
            $cudaNoticeFixture.Sha256
    }
    $cudaNoticeAuthor = Invoke-NativeProcess $tool @(
        'author',
        '--backend', 'cuda',
        '--pack-id', 'scribe-cuda-windows-x64',
        '--pack-root', $cudaNoticeRoot,
        '--pack-version', '0.1.0-fixture',
        '--provider', 'transcribe-cpp-ggml-cuda',
        '--security-epoch', '1',
        '--worker-path', 'bin/scribe-inference-worker.exe',
        '--fixture-signing'
    )
    $cudaNoticeDescriptor = $cudaNoticeAuthor.Stdout | ConvertFrom-Json
    Assert-True ($cudaNoticeDescriptor.payload_files -eq 3) 'CUDA fixture notice payload file count changed.'
    $cudaNoticeManifest = Get-Content -LiteralPath (Join-Path $cudaNoticeRoot 'pack-manifest.json') -Raw | ConvertFrom-Json
    foreach ($cudaNoticeFixture in $cudaNoticeFixtures) {
        $manifestNotice = @($cudaNoticeManifest.payload | Where-Object {
            $_.path -ceq $cudaNoticeFixture.ManifestPath
        })
        Assert-True `
            ($manifestNotice.Count -eq 1 -and
            [int64]$manifestNotice[0].size_bytes -eq $cudaNoticeFixture.Bytes.Length -and
            [string]$manifestNotice[0].sha256 -ceq [string]$cudaNoticeFixture.Sha256) `
            "CUDA authored manifest omitted exact notice bytes: $($cudaNoticeFixture.ManifestPath)"
    }

    [System.IO.File]::AppendAllText(
        (Join-Path $second 'bin\scribe-inference-worker.exe'),
        'tamper',
        [System.Text.UTF8Encoding]::new($false)
    )
    $tampered = Invoke-NativeProcess $tool @('verify-fixture', '--pack-root', $second) -AllowFailure
    Assert-True ($tampered.ExitCode -ne 0) 'Tampered fixture pack unexpectedly verified.'

    $unexpectedRoot = Join-Path $testRoot 'unexpected'
    New-FixturePayload $unexpectedRoot
    $null = Invoke-NativeProcess $tool ($common[0..6] + @('--pack-root', $unexpectedRoot) + $common[7..($common.Count - 1)])
    [System.IO.File]::WriteAllBytes(
        (Join-Path $unexpectedRoot 'bin\unexpected-provider.dll'),
        [byte[]](1, 2, 3)
    )
    $unexpected = Invoke-NativeProcess $tool @('verify-fixture', '--pack-root', $unexpectedRoot) -AllowFailure
    Assert-True ($unexpected.ExitCode -ne 0) 'Unexpected DLL outside the signed inventory was accepted.'

    $signatureRoot = Join-Path $testRoot 'signature'
    New-FixturePayload $signatureRoot
    $null = Invoke-NativeProcess $tool ($common[0..6] + @('--pack-root', $signatureRoot) + $common[7..($common.Count - 1)])
    $signaturePath = Join-Path $signatureRoot 'pack-manifest.sig'
    $signature = Get-Content -LiteralPath $signaturePath -Raw | ConvertFrom-Json
    $replacementNibble = if ($signature.signature_hex.StartsWith('0')) { '1' } else { '0' }
    $signature.signature_hex = ($replacementNibble + $signature.signature_hex.Substring(1))
    [System.IO.File]::WriteAllText(
        $signaturePath,
        ($signature | ConvertTo-Json -Compress),
        [System.Text.UTF8Encoding]::new($false)
    )
    $badSignature = Invoke-NativeProcess $tool @('verify-fixture', '--pack-root', $signatureRoot) -AllowFailure
    Assert-True ($badSignature.ExitCode -ne 0) 'Mismatched manifest signature was accepted.'

    $wrongKeyRoot = Join-Path $testRoot 'wrong-key'
    New-FixturePayload $wrongKeyRoot
    $null = Invoke-NativeProcess $tool ($common[0..6] + @('--pack-root', $wrongKeyRoot) + $common[7..($common.Count - 1)])
    $wrongKeyPath = Join-Path $wrongKeyRoot 'pack-manifest.sig'
    $wrongKey = Get-Content -LiteralPath $wrongKeyPath -Raw | ConvertFrom-Json
    $wrongKey.key_id = 'fixture-ed25519-v2'
    [System.IO.File]::WriteAllText(
        $wrongKeyPath,
        ($wrongKey | ConvertTo-Json -Compress),
        [System.Text.UTF8Encoding]::new($false)
    )
    $wrongKeyResult = Invoke-NativeProcess $tool @('verify-fixture', '--pack-root', $wrongKeyRoot) -AllowFailure
    Assert-True ($wrongKeyResult.ExitCode -ne 0) 'Unknown fixture signing key ID was accepted.'

    $adsRoot = Join-Path $testRoot 'ads'
    New-FixturePayload $adsRoot
    [System.IO.File]::WriteAllText(
        "$(Join-Path $adsRoot 'bin\scribe-inference-worker.exe'):hidden",
        'hidden stream',
        [System.Text.UTF8Encoding]::new($false)
    )
    $ads = Invoke-NativeProcess $tool ($common[0..6] + @('--pack-root', $adsRoot) + $common[7..($common.Count - 1)]) -AllowFailure
    Assert-True ($ads.ExitCode -ne 0) 'Alternate data stream payload unexpectedly authored.'

    $junctionRoot = Join-Path $testRoot 'junction'
    $junctionTarget = Join-Path $testRoot 'junction-target'
    New-FixturePayload $junctionRoot
    New-Item -ItemType Directory -Path $junctionTarget | Out-Null
    New-Item -ItemType Junction -Path (Join-Path $junctionRoot 'bin\linked') -Target $junctionTarget | Out-Null
    $junction = Invoke-NativeProcess $tool ($common[0..6] + @('--pack-root', $junctionRoot) + $common[7..($common.Count - 1)]) -AllowFailure
    Assert-True ($junction.ExitCode -ne 0) 'Junction payload unexpectedly authored.'

    $production = Invoke-NativeProcess $tool @(
        'check-production-key',
        '--key-id', 'scribe-production-ed25519-v1',
        '--private-key', (Join-Path $testRoot 'missing-production-key.pk8')
    ) -AllowFailure
    Assert-True ($production.ExitCode -ne 0) 'Production signing unexpectedly accepted an unprovisioned key.'
    Assert-True ($production.Stderr.Contains('no separately reviewed public key embedded')) 'Production signing failure did not identify the missing embedded public key.'

    $productionRoot = Join-Path $testRoot 'production'
    New-FixturePayload $productionRoot
    $productionAuthor = Invoke-NativeProcess $tool @(
        'author',
        '--backend', 'cuda',
        '--key-id', 'scribe-production-ed25519-v1',
        '--pack-id', 'scribe-cuda-windows-x64',
        '--pack-root', $productionRoot,
        '--pack-version', '0.1.0-production',
        '--private-key', (Join-Path $testRoot 'missing-production-key.pk8'),
        '--provider', 'transcribe-cpp-ggml-cuda',
        '--security-epoch', '1',
        '--worker-path', 'bin/scribe-inference-worker.exe'
    ) -AllowFailure
    Assert-True ($productionAuthor.ExitCode -ne 0) 'Production pack authoring unexpectedly succeeded without provisioned trust.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $productionRoot 'pack-manifest.json'))) 'Failed production authoring wrote a manifest.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $productionRoot 'pack-manifest.sig'))) 'Failed production authoring wrote a signature.'

    $hardlinkRoot = Join-Path $testRoot 'hardlink'
    New-FixturePayload $hardlinkRoot
    New-Item -ItemType HardLink `
        -Path (Join-Path $hardlinkRoot 'bin\worker-alias.exe') `
        -Target (Join-Path $hardlinkRoot 'bin\scribe-inference-worker.exe') | Out-Null
    $hardlink = Invoke-NativeProcess $tool ($common[0..6] + @('--pack-root', $hardlinkRoot) + $common[7..($common.Count - 1)]) -AllowFailure
    Assert-True ($hardlink.ExitCode -ne 0) 'Hardlinked fixture payload unexpectedly authored.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $hardlinkRoot 'pack-manifest.json'))) 'Hardlink rejection wrote a manifest.'
}
finally {
    $canonicalTemp = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath()).TrimEnd('\')
    $canonicalTestRoot = [System.IO.Path]::GetFullPath($testRoot).TrimEnd('\')
    if (-not $canonicalTestRoot.StartsWith("$canonicalTemp\scribe-pack-tools-", [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'Refusing to clean a worker-pack test directory outside the dedicated temp prefix.'
    }
    if (Test-Path -LiteralPath $canonicalTestRoot) {
        Remove-Item -LiteralPath $canonicalTestRoot -Recurse -Force
    }
}

Write-Output 'Windows GPU worker-pack build/signing contract tests passed.'
