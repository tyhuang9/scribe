[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ReportPath,
    [Parameter(Mandatory)][string]$ReportSha256,
    [string]$ExpectedTranscriptSha256
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'windows-local-frozen-installer-integrity.ps1')

# Offline diagnostics only. A pinned file identifies bytes, never a trusted
# producer, installed payload, correct transcript or qualified GPU.
function Assert-CampaignDigest([object]$Value) {
    if ($Value -isnot [string] -or $Value -cnotmatch '\A[0-9a-f]{64}\z' -or $Value -ceq ('0' * 64)) {
        throw 'Invalid digest.'
    }
}

function Assert-CompletedPowerGuard([psobject]$Guard) {
    Assert-WindowsLocalFrozenExactProperties $Guard @(
        'method', 'snapshot_sha256', 'subgroup_count', 'setting_count', 'checks_attempted',
        'checks_completed', 'query_elapsed_micros', 'effective_policy_observed', 'continuous_stability_established'
    ) 'Power guard'
    Assert-CampaignDigest $Guard.snapshot_sha256
    $null = Assert-WindowsLocalFrozenCampaignInteger $Guard.query_elapsed_micros 'Query time'
    # Baseline, two preflight checks, two endpoints for all 52 runs, final.
    if ($Guard.method -isnot [string] -or $Guard.method -cne 'powrprof_active_base_scheme_ac_dc_indexes_v1' -or
        (Assert-WindowsLocalFrozenCampaignInteger $Guard.subgroup_count 'Subgroups' -Positive) -gt 64 -or
        (Assert-WindowsLocalFrozenCampaignInteger $Guard.setting_count 'Settings' -Positive) -gt 1024 -or
        (Assert-WindowsLocalFrozenCampaignInteger $Guard.checks_attempted 'Attempts') -ne 108 -or
        (Assert-WindowsLocalFrozenCampaignInteger $Guard.checks_completed 'Checks') -ne 108 -or
        $Guard.effective_policy_observed -isnot [bool] -or $Guard.effective_policy_observed -or
        $Guard.continuous_stability_established -isnot [bool] -or $Guard.continuous_stability_established) {
        throw 'Invalid power guard.'
    }
}

function Get-CampaignPercentiles([int64[]]$Values) {
    [array]::Sort($Values)
    return [ordered]@{
        p50 = $Values[[math]::Ceiling($Values.Length * 50 / 100) - 1]
        p95 = $Values[[math]::Ceiling($Values.Length * 95 / 100) - 1]
    }
}

function Get-TargetMetrics([object[]]$Runs) {
    $metrics = [ordered]@{
        end_to_end_ms = Get-CampaignPercentiles $Runs.end_to_end_ms
        backend_ms = Get-CampaignPercentiles $Runs.backend_ms
        sampled_max_private_usage_bytes = Get-CampaignPercentiles $Runs.sampled_max_private_usage_bytes
    }
    if ($Runs[0].target -ceq 'gpu') {
        foreach ($segment in @('local', 'non_local')) {
            $metrics["sampled_max_${segment}_usage_bytes"] = Get-CampaignPercentiles $Runs.video_memory.$segment.sampled_max_current_usage_bytes
        }
    }
    return $metrics
}

function Get-PhaseComparison([object[]]$Runs) {
    # The shared validator has already required the alternating schedule,
    # matching pair indices, unique cold workers and retained warm generations.
    $cpu = @($Runs | Where-Object target -CEQ 'cpu')
    $gpu = @($Runs | Where-Object target -CEQ 'gpu')
    $mismatches = 0
    for ($i = 0; $i -lt $cpu.Count; $i++) {
        if ($cpu[$i].normalized_transcript_sha256 -cne $gpu[$i].normalized_transcript_sha256) {
            $mismatches++
        }
    }
    $cpuMetrics = Get-TargetMetrics $cpu
    $gpuMetrics = Get-TargetMetrics $gpu
    $phase = [ordered]@{
        measured_pairs = $cpu.Count
        transcript_pair_mismatches = $mismatches
        cpu = $cpuMetrics
        gpu = $gpuMetrics
        gpu_p95_within_110_percent_of_cpu = (
            [bigint]$gpuMetrics.end_to_end_ms.p95 * 100 -le [bigint]$cpuMetrics.end_to_end_ms.p95 * 110
        )
    }
    if ($Runs[0].phase -ceq 'cold') {
        # Preserve acquisition order, including the first use of each backend.
        # Project only public timing fields, never the full worker records.
        $phase.requests = @(
            foreach ($run in $Runs) {
                [ordered]@{
                    pair_index = $run.pair_index
                    order_in_pair = $run.order_in_pair
                    target = $run.target
                    end_to_end_ms = $run.end_to_end_ms
                    model_load_ms = $run.model_load_ms
                    backend_ms = $run.backend_ms
                }
            }
        )
    }
    return $phase
}

try {
    Assert-CampaignDigest $ReportSha256
    $checkExpected = $PSBoundParameters.ContainsKey('ExpectedTranscriptSha256')
    if ($checkExpected) { Assert-CampaignDigest $ExpectedTranscriptSha256 }
    if ($ReportPath -cnotmatch '\A[A-Za-z]:[\\/]') { throw 'Expected an absolute local path.' }
    $source = Read-WindowsFrozenCpuWorkerBoundedUtf8File $ReportPath (32MB)
    if ($source.Sha256 -cne $ReportSha256) { throw 'Input digest changed.' }
    Assert-WindowsLocalFrozenCampaignJson $source.Text
    $report = $source.Text | ConvertFrom-Json -Depth 32
    Assert-WindowsLocalFrozenCampaignEnvelope $report $report.schema_version
    if ($report.schema_version -eq 4) { Assert-CompletedPowerGuard $report.base_power_scheme_guard }
    Assert-CampaignDigest $report.inputs.model_sha256
    Assert-CampaignDigest $report.inputs.wav_sha256
    $identity = $report.gpu_identity
    Assert-WindowsLocalFrozenCampaignGpuIdentityShape $identity
    Assert-CampaignDigest $identity.pack_sha256
    if ($identity.backend -cnotmatch '\A(?:cuda|vulkan)\z' -or
        $identity.provider -cne "transcribe-cpp-ggml-$($identity.backend)" -or
        $identity.runtime_abi -ne 1 -or $identity.pack_security_epoch -lt 1) {
        throw 'Unsupported GPU identity.'
    }
    Assert-WindowsLocalFrozenCampaignRecords $report $report.expected_power
    foreach ($run in $report.runs) {
        Assert-CampaignDigest $run.normalized_transcript_sha256
        # BeginBatch loads the model before decoding. Both intervals fit
        # inside the request. Subtract validated nonnegative Int64s to avoid
        # overflowing on fabricated durations near the signed limit.
        if ($run.end_to_end_ms -eq 0 -or $run.backend_ms -gt ($run.end_to_end_ms - $run.model_load_ms)) {
            throw 'Invalid request timing.'
        }
    }

    $measured = @($report.runs | Where-Object measured)
    $cold = Get-PhaseComparison @($measured | Where-Object phase -CEQ 'cold')
    $warm = Get-PhaseComparison @($measured | Where-Object phase -CEQ 'warm')
    $cpuHashes = @($measured | Where-Object target -CEQ 'cpu' | Select-Object -ExpandProperty normalized_transcript_sha256 -Unique)
    $gpuHashes = @($measured | Where-Object target -CEQ 'gpu' | Select-Object -ExpandProperty normalized_transcript_sha256 -Unique)
    $expectedMismatches = $null
    if ($checkExpected) {
        $expectedMismatches = @($measured | Where-Object normalized_transcript_sha256 -CNE $ExpectedTranscriptSha256).Count
    }
    $differences = [Collections.Generic.List[string]]::new()
    if ($cpuHashes.Count -ne 1) { $differences.Add('cpu_transcript_varies') }
    if ($gpuHashes.Count -ne 1) { $differences.Add('gpu_transcript_varies') }
    if ($cold.transcript_pair_mismatches + $warm.transcript_pair_mismatches -ne 0) { $differences.Add('transcript_pair_mismatch') }
    if ($expectedMismatches -gt 0) { $differences.Add('expected_transcript_mismatch') }
    if (-not $cold.gpu_p95_within_110_percent_of_cpu) { $differences.Add('cold_gpu_p95_exceeded') }
    if (-not $warm.gpu_p95_within_110_percent_of_cpu) { $differences.Add('warm_gpu_p95_exceeded') }

    $summary = [ordered]@{
        kind = 'windows_gpu_campaign_comparison'
        unsigned = $true
        unqualified = $true
        auto_eligible = $false
        release_approved = $false
        backend = $identity.backend
        power = $report.expected_power
        base_power_scheme_guarded = $report.schema_version -eq 4
        cpu_distinct_transcripts = $cpuHashes.Count
        gpu_distinct_transcripts = $gpuHashes.Count
        expected_transcript_mismatches = $expectedMismatches
        differences = $differences
        cold = $cold
        warm = $warm
    }
    Write-Output ($summary | ConvertTo-Json -Depth 8 -Compress)
    if ($differences.Count -gt 0) { exit 2 }
    exit 0
}
catch {
    [Console]::Error.WriteLine('Windows GPU campaign comparison rejected. Check the file, digests and completed campaign format.')
    exit 1
}
