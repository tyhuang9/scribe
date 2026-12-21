[CmdletBinding()]
param(
    [string]$CargoTargetDirectory,
    [string]$NativeArchiveDirectory,
    [ValidateSet('None', 'Cuda', 'Vulkan')]
    [string]$GpuProviderCheck = 'None',
    [switch]$ScriptOnly
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (-not $IsWindows -or -not [Environment]::Is64BitProcess) {
    throw 'Capture observation verification requires 64-bit PowerShell on Windows.'
}
if ($ScriptOnly -and $GpuProviderCheck -ne 'None') {
    throw 'ScriptOnly cannot verify a GPU provider; omit GpuProviderCheck or run native checks.'
}

$repositoryRoot = [IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
$previousTarget = $env:CARGO_TARGET_DIR
$previousArchive = $env:SHERPA_ONNX_ARCHIVE_DIR
$feature = 'windows-gpu-capture-observation'

function Invoke-CaptureCargo([string[]]$Arguments) {
    & cargo @Arguments
    if ($LASTEXITCODE -ne 0) { throw 'Capture observation Cargo verification failed.' }
}

function Invoke-CaptureTests([string]$Features, [string]$Filter) {
    # Cargo normally succeeds for an empty filter. Require discovery before
    # executing each group so a disabled module cannot produce a false pass.
    $listing = @(& cargo test --locked --offline --bin local-transcriber --features $Features $Filter -- --list)
    if ($LASTEXITCODE -ne 0) { throw 'Capture observation test discovery failed.' }
    $pattern = '^' + [Regex]::Escape($Filter) + '[^\r\n]*: test$'
    $tests = @($listing | Where-Object { $_ -cmatch $pattern })
    if ($tests.Count -eq 0) { throw "Expected capture observation tests were not discovered: $Filter" }
    Invoke-CaptureCargo @('test', '--locked', '--offline', '--bin', 'local-transcriber', '--features', $Features, $Filter, '--', '--test-threads=1')
}

Push-Location $repositoryRoot
try {
    if ($CargoTargetDirectory) { $env:CARGO_TARGET_DIR = [IO.Path]::GetFullPath($CargoTargetDirectory) }
    if ($NativeArchiveDirectory) { $env:SHERPA_ONNX_ARCHIVE_DIR = [IO.Path]::GetFullPath($NativeArchiveDirectory) }

    & (Join-Path $PSScriptRoot 'test-windows-gpu-capture-runner-contract.ps1')
    & (Join-Path $PSScriptRoot 'test-windows-vulkan-evidence.ps1')

    foreach ($script in @($PSCommandPath, (Join-Path $PSScriptRoot 'run-windows-gpu-capture-observation.ps1'))) {
        $tokens = $null
        $parseErrors = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($script, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors.Count -ne 0) { throw 'Capture observation script does not parse.' }
    }

    $wrapper = Join-Path $PSScriptRoot 'run-windows-gpu-capture-observation.ps1'
    $prelaunchAssertionCount = 0
    $wrapperArguments = @{
        CollectorPath = (Join-Path $repositoryRoot 'not-a-real-collector.exe')
        CollectorSha256 = ('a' * 64)
        ModelPath = (Join-Path $repositoryRoot 'not-a-real-model.gguf')
        ModelSha256 = ('b' * 64)
        WavPath = (Join-Path $repositoryRoot 'not-a-real-input.wav')
        WavSha256 = ('c' * 64)
        GpuPackId = 'test-pack'
        GpuBackend = 'cuda'
        GpuDevice = 'native:0000:01:00.0'
        OutputPath = (Join-Path $repositoryRoot 'not-a-real-report.json')
        CpuWorkerBuildId = 'cpu-worker-build-123'
        CpuWorkerSha256 = ('d' * 64)
        CpuWorkerProtocol = '5'
        CpuWorkerAbi = '1'
        GpuWorkerBuildId = 'gpu-worker-build-456'
        GpuWorkerSha256 = ('e' * 64)
        GpuWorkerProtocol = '5'
        GpuWorkerAbi = '1'
        GpuPackVersion = 'fixture-pack-1'
        GpuPackSha256 = ('f' * 64)
        GpuPackSecurityEpoch = '1'
    }
    # Each mutation must fail before file access or native executable launch.
    # These argument-only cases create no executables, models, audio or reports.
    foreach ($field in @('CollectorPath', 'ModelPath', 'WavPath', 'OutputPath',
            'CollectorSha256', 'ModelSha256', 'WavSha256', 'GpuBackend')) {
        $arguments = $wrapperArguments.Clone()
        $expected = if ($field.EndsWith('Path')) {
            $arguments[$field] = 'relative-input'
            'Capture observation paths must be absolute.'
        }
        elseif ($field.EndsWith('Sha256')) {
            $arguments[$field] = 'A' * 64
            'Capture observation digests must be lowercase SHA-256.'
        }
        else {
            $arguments[$field] = 'CUDA'
            'Capture observation backend must be lowercase cuda or vulkan.'
        }
        $rejected = $false
        try { & $wrapper @arguments }
        catch {
            if ($_.Exception.Message -cne $expected) { throw 'Capture wrapper rejected an input at the wrong boundary.' }
            $rejected = $true
        }
        if (-not $rejected) { throw 'Capture wrapper accepted a malformed input.' }
        $prelaunchAssertionCount++
    }

    foreach ($power in @('AC', 'Battery')) {
        $arguments = $wrapperArguments.Clone()
        $arguments.CampaignPower = $power
        $rejected = $false
        try { & $wrapper @arguments }
        catch {
            if ($_.Exception.Message -cne 'Capture campaign power must be lowercase ac or battery.') {
                throw 'Capture wrapper rejected noncanonical campaign power at the wrong boundary.'
            }
            $rejected = $true
        }
        if (-not $rejected) { throw 'Capture wrapper accepted noncanonical campaign power.' }
        $prelaunchAssertionCount++
    }

    $frozenIdentityFields = @(
        'CpuWorkerBuildId', 'CpuWorkerSha256', 'CpuWorkerProtocol', 'CpuWorkerAbi',
        'GpuWorkerBuildId', 'GpuWorkerSha256', 'GpuWorkerProtocol', 'GpuWorkerAbi',
        'GpuPackVersion', 'GpuPackSha256', 'GpuPackSecurityEpoch'
    )
    foreach ($field in $frozenIdentityFields) {
        $arguments = $wrapperArguments.Clone()
        $arguments.Remove($field)
        $rejected = $false
        try { & $wrapper @arguments }
        catch {
            if ($_.Exception.Message -cne 'Frozen worker and pack identity pins must be supplied as one complete set.') {
                throw 'Capture wrapper accepted or misclassified a partial frozen identity.'
            }
            $rejected = $true
        }
        if (-not $rejected) { throw 'Capture wrapper accepted a partial frozen identity.' }
        $prelaunchAssertionCount++
    }

    foreach ($invalid in @(
        @{ Field = 'CpuWorkerBuildId'; Value = 'short'; Error = 'Frozen worker build IDs must be 12-192 ASCII visible characters.' },
        @{ Field = 'GpuWorkerBuildId'; Value = "gpu`tworker-build-456"; Error = 'Frozen worker build IDs must be 12-192 ASCII visible characters.' },
        @{ Field = 'CpuWorkerSha256'; Value = ('A' * 64); Error = 'Frozen worker and pack digests must be nonzero lowercase SHA-256.' },
        @{ Field = 'GpuWorkerSha256'; Value = ('0' * 64); Error = 'Frozen worker and pack digests must be nonzero lowercase SHA-256.' },
        @{ Field = 'GpuPackSha256'; Value = ('g' * 64); Error = 'Frozen worker and pack digests must be nonzero lowercase SHA-256.' },
        @{ Field = 'CpuWorkerProtocol'; Value = '05'; Error = 'Frozen worker protocol must be canonical version 5.' },
        @{ Field = 'GpuWorkerProtocol'; Value = '6'; Error = 'Frozen worker protocol must be canonical version 5.' },
        @{ Field = 'CpuWorkerAbi'; Value = '01'; Error = 'Frozen worker ABI must be canonical version 1.' },
        @{ Field = 'GpuWorkerAbi'; Value = '2'; Error = 'Frozen worker ABI must be canonical version 1.' },
        @{ Field = 'GpuPackVersion'; Value = 'Fixture-Pack'; Error = 'Frozen GPU pack version must be a canonical lowercase immutable store component.' },
        @{ Field = 'GpuPackVersion'; Value = 'con'; Error = 'Frozen GPU pack version must be a canonical lowercase immutable store component.' },
        @{ Field = 'GpuPackVersion'; Value = 'prn.log'; Error = 'Frozen GPU pack version must be a canonical lowercase immutable store component.' },
        @{ Field = 'GpuPackVersion'; Value = 'com1'; Error = 'Frozen GPU pack version must be a canonical lowercase immutable store component.' },
        @{ Field = 'GpuPackVersion'; Value = 'lpt9.data'; Error = 'Frozen GPU pack version must be a canonical lowercase immutable store component.' },
        @{ Field = 'GpuPackSecurityEpoch'; Value = '01'; Error = 'Frozen GPU pack security epoch must be a positive canonical decimal.' },
        @{ Field = 'GpuPackSecurityEpoch'; Value = '0'; Error = 'Frozen GPU pack security epoch must be a positive canonical decimal.' }
    )) {
        $arguments = $wrapperArguments.Clone()
        $arguments[$invalid.Field] = $invalid.Value
        $rejected = $false
        try { & $wrapper @arguments }
        catch {
            if ($_.Exception.Message -cne $invalid.Error) {
                throw 'Capture wrapper rejected malformed frozen identity at the wrong boundary.'
            }
            $rejected = $true
        }
        if (-not $rejected) { throw 'Capture wrapper accepted malformed frozen identity.' }
        $prelaunchAssertionCount++
    }

    foreach ($mask in @('', '0', '0000000000000000', '0x00000000000001',
            '000000000000000A', 'fffffffffffffff', '10000000000000000',
            ' 000000000000001', '000000000000001 ', '+000000000000001',
            '000000000000000g', "00000000000000`t1")) {
        foreach ($constrainCollector in @($false, $true)) {
            $arguments = $wrapperArguments.Clone()
            $arguments.WorkerAllowedProcessorMask = $mask
            if ($constrainCollector) { $arguments.ConstrainCollector = $true }
            $rejected = $false
            try { & $wrapper @arguments }
            catch {
                if ($_.Exception.Message -cne 'Worker allowed processor mask must be exactly 16 lowercase hexadecimal digits and nonzero.') {
                    throw 'Capture wrapper rejected malformed worker affinity at the wrong boundary.'
                }
                $rejected = $true
            }
            if (-not $rejected) { throw 'Capture wrapper accepted malformed worker affinity.' }
            $prelaunchAssertionCount++
        }
    }
    foreach ($case in @(
        @{ RemoveWorker = $true; RemovePins = $false; Partial = $false;
            Error = 'Collector constraint requires a worker allowed processor mask and complete frozen identity set.' },
        @{ RemoveWorker = $true; RemovePins = $true; Partial = $false;
            Error = 'Collector constraint requires a worker allowed processor mask and complete frozen identity set.' },
        @{ RemoveWorker = $false; RemovePins = $true; Partial = $false;
            Error = 'Worker allowed processor mask requires the complete frozen worker and pack identity set.' },
        @{ RemoveWorker = $false; RemovePins = $false; Partial = $true;
            Error = 'Frozen worker and pack identity pins must be supplied as one complete set.' }
    )) {
        $arguments = $wrapperArguments.Clone()
        $arguments.ConstrainCollector = $true
        if (-not $case.RemoveWorker) { $arguments.WorkerAllowedProcessorMask = '0000000000000001' }
        if ($case.RemovePins) { foreach ($field in $frozenIdentityFields) { $arguments.Remove($field) } }
        if ($case.Partial) { $arguments.Remove('GpuPackSha256') }
        $rejected = $false
        try { & $wrapper @arguments }
        catch {
            if ($_.Exception.Message -cne $case.Error) {
                throw 'Capture wrapper rejected collector constraint prerequisites at the wrong boundary.'
            }
            $rejected = $true
        }
        if (-not $rejected) { throw 'Capture wrapper accepted an unpinned collector constraint.' }
        $prelaunchAssertionCount++
    }

    $duplicateRejected = $false
    try { & $wrapper @wrapperArguments -ConstrainCollector -ConstrainCollector }
    catch {
        if ($_.FullyQualifiedErrorId -notlike 'ParameterAlreadyBound*' -and
            $_.Exception.Message -notmatch '(?i)already.*(specified|bound)') {
            throw 'Capture wrapper duplicate collector constraint was rejected at the wrong boundary.'
        }
        $duplicateRejected = $true
    }
    if (-not $duplicateRejected) { throw 'Capture wrapper accepted a duplicate collector constraint.' }
    $prelaunchAssertionCount++

    $arguments = $wrapperArguments.Clone()
    foreach ($field in $frozenIdentityFields) { $arguments.Remove($field) }
    $arguments.WorkerAllowedProcessorMask = '0000000000000001'
    $rejected = $false
    try { & $wrapper @arguments }
    catch {
        if ($_.Exception.Message -cne 'Worker allowed processor mask requires the complete frozen worker and pack identity set.') {
            throw 'Capture wrapper rejected unpinned worker affinity at the wrong boundary.'
        }
        $rejected = $true
    }
    if (-not $rejected) { throw 'Capture wrapper accepted unpinned worker affinity.' }
    $prelaunchAssertionCount++

    $arguments = $wrapperArguments.Clone()
    $arguments.Remove('GpuPackSha256')
    $arguments.WorkerAllowedProcessorMask = '0000000000000001'
    $rejected = $false
    try { & $wrapper @arguments }
    catch {
        if ($_.Exception.Message -cne 'Frozen worker and pack identity pins must be supplied as one complete set.') {
            throw 'Capture wrapper rejected partially pinned worker affinity at the wrong boundary.'
        }
        $rejected = $true
    }
    if (-not $rejected) { throw 'Capture wrapper accepted partially pinned worker affinity.' }
    $prelaunchAssertionCount++

    $duplicateRejected = $false
    try {
        & $wrapper @wrapperArguments -WorkerAllowedProcessorMask '0000000000000001' -WorkerAllowedProcessorMask '0000000000000002'
    }
    catch {
        if ($_.FullyQualifiedErrorId -notlike 'ParameterAlreadyBound*' -and
            $_.Exception.Message -notmatch '(?i)already.*(specified|bound)') {
            throw 'Capture wrapper duplicate worker affinity was rejected at the wrong boundary.'
        }
        $duplicateRejected = $true
    }
    if (-not $duplicateRejected) { throw 'Capture wrapper accepted duplicate worker affinity.' }
    $prelaunchAssertionCount++

    # PowerShell rejects duplicate bound parameter names before the wrapper body
    # can inspect paths or launch a collector. Exercise that native contract.
    $duplicateRejected = $false
    try {
        & $wrapper @wrapperArguments -CpuWorkerBuildId 'cpu-worker-build-123' -CpuWorkerBuildId 'cpu-worker-build-789'
    }
    catch {
        if ($_.FullyQualifiedErrorId -notlike 'ParameterAlreadyBound*' -and
            $_.Exception.Message -notmatch '(?i)already.*(specified|bound)') {
            throw 'Capture wrapper duplicate parameters were rejected at the wrong boundary.'
        }
        $duplicateRejected = $true
    }
    if (-not $duplicateRejected) { throw 'Capture wrapper accepted duplicate frozen identity parameters.' }
    $prelaunchAssertionCount++
    foreach ($power in @('', 'unknown', 'auto', ' ac', 'battery ')) {
        $arguments = $wrapperArguments.Clone()
        $arguments.CampaignPower = $power
        $rejected = $false
        try { & $wrapper @arguments }
        catch {
            if ($_.FullyQualifiedErrorId -notlike 'ParameterArgumentValidationError*') {
                throw 'Capture wrapper did not reject invalid campaign power during parameter binding.'
            }
            $rejected = $true
        }
        if (-not $rejected) { throw 'Capture wrapper accepted an invalid campaign power.' }
        $prelaunchAssertionCount++
    }

    foreach ($includePins in @($false, $true)) {
        foreach ($includeCampaign in @($false, $true)) {
            if ($includePins -and $includeCampaign) { continue }
            $arguments = $wrapperArguments.Clone()
            if (-not $includePins) { foreach ($field in $frozenIdentityFields) { $arguments.Remove($field) } }
            if ($includeCampaign) { $arguments.CampaignPower = 'ac' }
            $arguments.GuardPowerPlan = $true
            $rejected = $false
            try { & $wrapper @arguments }
            catch {
                if ($_.Exception.Message -cne 'Power-plan guard requires campaign mode and the complete frozen worker and pack identity set.') { throw 'Power-plan guard rejected at the wrong boundary.' }
                $rejected = $true
            }
            if (-not $rejected) { throw 'Power-plan guard accepted incomplete constraints.' }
            $prelaunchAssertionCount++
        }
    }
    foreach ($field in $frozenIdentityFields) {
        $arguments = $wrapperArguments.Clone()
        $arguments.Remove($field)
        $arguments.CampaignPower = 'ac'
        $arguments.GuardPowerPlan = $true
        $rejected = $false
        try { & $wrapper @arguments }
        catch {
            if ($_.Exception.Message -cne 'Frozen worker and pack identity pins must be supplied as one complete set.') { throw 'Guarded partial pins rejected at the wrong boundary.' }
            $rejected = $true
        }
        if (-not $rejected) { throw 'Power-plan guard accepted partial pins.' }
        $prelaunchAssertionCount++
    }
    $duplicateRejected = $false
    try { & $wrapper @wrapperArguments -GuardPowerPlan -GuardPowerPlan }
    catch {
        if ($_.FullyQualifiedErrorId -notlike 'ParameterAlreadyBound,*') { throw 'Duplicate power-plan guard rejected at the wrong boundary.' }
        $duplicateRejected = $true
    }
    if (-not $duplicateRejected) { throw 'Capture wrapper accepted a duplicate power-plan guard.' }
    $prelaunchAssertionCount++

    $fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) ('scribe-capture-wrapper-' + [Guid]::NewGuid().ToString('N'))
    $emptyExe = Join-Path $fixtureRoot 'empty.exe'
    $notExe = Join-Path $fixtureRoot 'not-executable.bin'
    $wrongDigestExe = Join-Path $fixtureRoot 'wrong-digest.exe'
    $ownedFiles = @($emptyExe, $notExe, $wrongDigestExe)
    $null = New-Item -ItemType Directory -Path $fixtureRoot -ErrorAction Stop
    try {
        foreach ($path in $ownedFiles) {
            $fixture = [IO.File]::Open($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            try { if ($path -cne $emptyExe) { $fixture.Write([byte[]]@(1, 2, 3)) } }
            finally { $fixture.Dispose() }
        }
        foreach ($path in @($fixtureRoot) + $ownedFiles) {
            $arguments = $wrapperArguments.Clone()
            $arguments.CollectorPath = $path
            $expected = if ($path -ceq $wrongDigestExe) {
                'Collector digest does not match the expected build.'
            }
            else { 'Collector must be a bounded regular executable in a trusted directory.' }
            $rejected = $false
            try { & $wrapper @arguments }
            catch {
                if ($_.Exception.Message -cne $expected) { throw 'Capture wrapper file validation failed at the wrong boundary.' }
                $rejected = $true
            }
            if (-not $rejected) { throw 'Capture wrapper accepted an invalid collector file.' }
            $prelaunchAssertionCount++
        }
        # Syntactically valid masks must reach the existing digest check, not
        # launch a process. Actual topology admission belongs to the collector.
        foreach ($mask in @('0000000000000001', '00000000abcdef01', '8000000000000000')) {
            foreach ($constrainCollector in @($false, $true)) {
                $arguments = $wrapperArguments.Clone()
                $arguments.CollectorPath = $wrongDigestExe
                $arguments.WorkerAllowedProcessorMask = $mask
                if ($constrainCollector) { $arguments.ConstrainCollector = $true }
                $rejected = $false
                try { & $wrapper @arguments }
                catch {
                    if ($_.Exception.Message -cne 'Collector digest does not match the expected build.') {
                        throw 'Capture wrapper rejected valid worker affinity before the digest boundary.'
                    }
                    $rejected = $true
                }
                if (-not $rejected) { throw 'Capture wrapper bypassed the collector digest check.' }
                $prelaunchAssertionCount++
            }
        }
        foreach ($includePins in @($false, $true)) {
            $arguments = $wrapperArguments.Clone()
            if (-not $includePins) { foreach ($field in $frozenIdentityFields) { $arguments.Remove($field) } }
            $arguments.CollectorPath = $wrongDigestExe
            $arguments.ConstrainCollector = $false
            $rejected = $false
            try { & $wrapper @arguments }
            catch {
                if ($_.Exception.Message -cne 'Collector digest does not match the expected build.') {
                    throw 'An explicitly disabled collector constraint changed the prelaunch boundary.'
                }
                $rejected = $true
            }
            if (-not $rejected) { throw 'Capture wrapper bypassed the digest check with a disabled constraint.' }
            $prelaunchAssertionCount++
        }
        foreach ($power in @('ac', 'battery')) {
            $arguments = $wrapperArguments.Clone()
            $arguments.CollectorPath = $wrongDigestExe
            $arguments.CampaignPower = $power
            $arguments.GuardPowerPlan = $true
            $rejected = $false
            try { & $wrapper @arguments }
            catch {
                if ($_.Exception.Message -cne 'Collector digest does not match the expected build.') { throw 'Valid guarded campaign rejected before the digest boundary.' }
                $rejected = $true
            }
            if (-not $rejected) { throw 'Guarded campaign bypassed digest verification.' }
            $prelaunchAssertionCount++
        }
        foreach ($includePins in @($false, $true)) {
            foreach ($power in @($null, 'ac', 'battery')) {
                $arguments = $wrapperArguments.Clone()
                if (-not $includePins) { foreach ($field in $frozenIdentityFields) { $arguments.Remove($field) } }
                if ($null -ne $power) { $arguments.CampaignPower = $power }
                $arguments.CollectorPath = $wrongDigestExe
                $arguments.GuardPowerPlan = $false
                $rejected = $false
                try { & $wrapper @arguments }
                catch {
                    if ($_.Exception.Message -cne 'Collector digest does not match the expected build.') { throw 'Disabled guard changed the existing digest boundary.' }
                    $rejected = $true
                }
                if (-not $rejected) { throw 'Disabled guard bypassed digest verification.' }
                $prelaunchAssertionCount++
            }
        }
        # A rejected digest must release the read lock; none of these fixtures
        # is runnable, and no test is allowed to reach executable launch.
        $exclusive = [IO.File]::Open($wrongDigestExe, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        $exclusive.Dispose()
    }
    finally {
        # Delete only these three explicitly owned files, then the empty owned
        # directory. Never recursively delete a shared or computed temp tree.
        foreach ($path in $ownedFiles) {
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -ErrorAction Stop }
        }
        Remove-Item -LiteralPath $fixtureRoot -ErrorAction Stop
    }
    if ($prelaunchAssertionCount -ne 110) {
        throw "Capture wrapper prelaunch assertion count changed: expected 110, observed $prelaunchAssertionCount."
    }
    if ($ScriptOnly) {
        Write-Output 'Windows GPU capture observation script contracts passed (110 prelaunch assertions plus 9 GUI process fixtures); GPU/Cargo checks not run.'
        return
    }

    Invoke-CaptureCargo @('fmt', '--all', '--', '--check')
    Invoke-CaptureCargo @('check', '--locked', '--offline', '--bin', 'local-transcriber')
    Invoke-CaptureCargo @('check', '--locked', '--offline', '--bin', 'local-transcriber', '--features', $feature)
    # The authenticated responder is in ordinary worker builds, while only the
    # opt-in collector initiates observation. Check that independent boundary.
    Invoke-CaptureCargo @('check', '--locked', '--offline', '--bin', 'scribe-inference-worker', '--features', 'inference-worker')
    # Match the existing release lint's shared UI-route coverage while keeping
    # both production checks above free of test-only UI features. Neither lint
    # configuration enables an inference provider in the desktop process.
    Invoke-CaptureCargo @('clippy', '--locked', '--offline', '--all-targets', '--features', 'ui-harness', '--', '-D', 'warnings')
    Invoke-CaptureCargo @('clippy', '--locked', '--offline', '--all-targets', '--features', "ui-harness,$feature", '--', '-D', 'warnings')

    foreach ($filter in @('benchmark::inputs::tests', 'windows_gpu_capture::tests',
            'windows_gpu_capture::affinity::tests',
            'windows_gpu_capture::power_plan::tests',
            'onnx_worker::windows_capture_launch::tests',
            'onnx_worker::windows_supervision_fault_tests::native_startup_crash_retires_child',
            'onnx_worker::windows_supervision_fault_tests::native_startup_timeout_retires_child',
            'onnx_worker::windows_supervision_fault_tests::native_startup_cancellation_retires_child',
            'onnx_worker::tests::provider_discovery_discards_all_bindings_when_probe_retirement_fails',
            'onnx_worker::tests::incompatible_vulkan_loader_keeps_the_same_cuda_supervisor_after_probe_backoff',
            'onnx_worker::tests::mixed_gpu_probe_failure_retries_without_discarding_healthy_routes',
            'onnx_worker::tests::retirement_failure_route_switch_retains_owner',
            'onnx_worker::tests::retirement_failure_retire_active_retains_owner',
            'onnx_worker::tests::retirement_failure_authority_rejection_retains_owner',
            'onnx_worker::tests::retirement_failure_warm_authority_rejection_retains_owner',
            'onnx_worker::tests::gpu_health_persistence_failure_retains_session_denial',
            'onnx_worker::tests::gpu_health_persistence_failure_continued_io_failure_stops_before_gpu_launch',
            'onnx_worker::tests::gpu_health_persistence_failure_recovery_retains_cancellation_and_probe_write_failure',
            'onnx_worker::tests::gpu_health_persistence_failure_two_probe_recovery_clears_session_denial',
            'onnx_worker::tests::gpu_health_persistence_failure_is_exact_to_key_and_witnesses',
            'onnx_worker::tests::gpu_health_persistence_failure_capacity_and_poison_keep_cpu_safe',
            'onnx_worker::tests::gpu_health_persistence_failure_capacity_crossing_blocks_later_gpu_in_same_request',
            'onnx_worker::tests::gpu_health_persistence_failure_ordinary_health_two_step_recovery',
            'onnx_worker::tests::gpu_health_persistence_failure_ordinary_health_probe_write_failure_retains_denial',
            'onnx_worker::tests::gpu_health_persistence_failure_ordinary_health_replacement_after_load_is_not_recovery',
            'gpu_auto_qualification::tests::model_evidence_requires_the_current_platform_and_exact_digest',
            'onnx_worker::tests::auto_without_model_evidence_retains_the_warm_cpu_worker',
            'onnx_worker::tests::auto_selected_worker_memory_is_checked_before_model_audio_and_health',
            'onnx_worker::tests::auto_selected_worker_rechecks_power_after_hello_before_dispatch',
            'onnx_worker::tests::auto_selected_worker_memory_accepts_the_floor_only_for_the_bound_generation',
            'onnx_worker::tests::auto_selected_worker_memory_rejects_cancelled_or_invalid_audio_before_launch',
            'gpu_auto_qualification::tests::pack_power_gate_requires_an_exact_battery_eligible_entry',
            'onnx_worker::tests::auto_power_prefilter_excludes_discrete_only_verified_leases_before_probe',
            'onnx_worker::tests::auto_warm_mixed_pack_reconsiders_both_devices_when_power_changes',
            'onnx_worker::tests::gpu_pack_probe_projects_auto_power_prefilter_diagnostic',
            'gpu_worker_pack::tests::discovery_diagnostics_are_categorical_path_free_and_bounded',
            'gpu_worker_pack::execution_path::tests::',
            'gpu_worker_pack::manifest::tests::execution_source_binding_',
            'gpu_worker_pack::store::tests::execution_copy_',
            'onnx_worker::tests::gpu_pack_execution_',
            'gpu_worker_pack::tests::windows_staging_matches_discovery_backends_and_preserves_cuda_descriptor',
            'gpu_worker_pack::tests::windows_staging_rejects_signed_vulkan_pack_without_current_loader',
            'gpu_worker_pack::tests::deep_vulkan_fixture_rejects_stale_loader_before_copy_and_cleans_up',
            'onnx_worker::tests::vulkan_evidence_',
            'gpu_worker_pack::manifest::test_support::fixture_store_is_compact_exclusive_and_cleaned_on_failure',
            'windows_gpu_capture::telemetry::tests',
            'windows_gpu_capture::campaign::tests',
            'windows_gpu_probe::tests', 'onnx_worker::tests::gpu_pack_probe',
            'onnx_worker::tests::capture_observation', 'onnx_worker::tests::vulkan_hello_memory',
            'embedded_runtime::tests::provider_memory_observation',
            'embedded_runtime::tests::vulkan_stage_timing_',
            'embedded_runtime::tests::retained_gguf', 'runtime_router::tests::retained_gguf',
            'architecture_guard::windows_gpu_capture', 'architecture_guard::windows_gpu_probe')) {
        Invoke-CaptureTests $feature $filter
    }
    if ($GpuProviderCheck -ne 'None') {
        # The caller must provision the reviewed SDK/toolchain first. This
        # command neither installs tools nor grants pack/signing authority.
        # Never combine a GPU provider with the desktop collector feature.
        $providerFeature = $GpuProviderCheck.ToLowerInvariant() + '-acceleration'
        Invoke-CaptureCargo @('check', '--locked', '--offline', '--bin', 'scribe-inference-worker', '--features', $providerFeature)
        # Include test-only code in the provider configuration, matching the
        # release lint. A production-only check cannot catch unused test helpers.
        Invoke-CaptureCargo @('clippy', '--locked', '--offline', '--all-targets', '--features', "ui-harness,$providerFeature", '--', '-D', 'warnings')
        foreach ($filter in @('onnx_worker::tests::capture_observation',
                'onnx_worker::tests::vulkan_hello_memory',
                'embedded_runtime::tests::provider_memory_observation',
                'embedded_runtime::tests::retained_gguf', 'runtime_router::tests::retained_gguf')) {
            Invoke-CaptureTests "ui-harness,$providerFeature" $filter
        }
        if ($GpuProviderCheck -eq 'Vulkan') {
            Invoke-CaptureTests "ui-harness,$providerFeature" 'embedded_runtime::tests::vulkan_profile::vulkan_stage_selection_'
        }
        Write-Output "$GpuProviderCheck worker compilation and deterministic observation tests passed; hardware qualification not run."
    }
    Write-Output 'Windows GPU capture observation verification passed.'
}
finally {
    $env:CARGO_TARGET_DIR = $previousTarget
    $env:SHERPA_ONNX_ARCHIVE_DIR = $previousArchive
    Pop-Location
}
