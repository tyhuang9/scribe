# Windows GPU capture observations

This development-only observer provides acquisition primitives for the
[performance-candidate pipeline](WINDOWS_GPU_PERFORMANCE_CANDIDATES.md). It is
not a completed qualification system. Do not use its output as signed
evidence or release approval.

## Scope and invariants

The observer consumes existing verified CPU/GPU workers and hash-pinned GGUF
model and WAV inputs. It must not build, download, replace, activate or sign
workers. All ordinary pack verification and the desktop's CPU-worker digest
anchor remain required. An arbitrary path plus a supplied digest is not launch
authority. Optional frozen worker/pack identity pins only narrow that existing
trusted resolution to one exact tuple; they cannot authorize a worker path,
pack, key or device. Production worker-pack trust contains the project's public
pack key, but that grants only verified worker-pack launch authority. The
separate performance authority still has no approved keys and final
qualification has no approved plans, so neither performance evidence nor
release qualification is authorized by pack trust.

The default mode is one CPU request and one GPU request, executed serially,
with actual handshake, request timing and native memory/power observations,
including request-bound raw provider-memory snapshots and separately sourced
memory-availability observations.
An explicit one-power campaign mode adds five cold and twenty warm CPU/GPU
pairs, with separately identified priming requests. Neither mode implements
production capture signatures, campaign authorization or nonce consumption.
Normal application routing, saved settings, health records and Auto policy
must remain unchanged.
The optional collector must not enable the `inference-worker` feature or link
CUDA/Vulkan inference providers into the desktop process. Existing CPU-only
voice-activity support is unchanged.

Observation-only raw-frame buffers, retained handshake state, duplicated
process handles and lease APIs are compiled out of ordinary builds. The
existing IPC frame format and protocol version are unchanged.

Request telemetry reduces its 5 ms readings into a fixed-size running count
and integer extrema instead of retaining a growing sample history. CPU/GPU
segment availability cannot change within a request; incomplete segments,
query failures and count overflow fail sampling rather than publish a successful
prefix. Report fields and units are unchanged, including valid zero values.
This bounds sampler storage independently of request duration, not Windows query
or thread-join time, and does not establish continuous environmental control or
qualification authority.

## Production-trust pack probe

Collector builds also expose a narrower, probe-only command:

```text
--scribe-windows-gpu-pack-probe --ack-local-security-records
```

The security-record acknowledgement is required because
ordinary production pack discovery may create or update Scribe's local GPU
security-epoch record and lock file. The only optional argument is the final
`--ack-local-execution-copies`. It separately permits creating or reusing verified
app-private execution copies for overlong Windows CUDA or Vulkan paths. Without it,
those candidates are rejected before execution-cache IO. Short-path candidates
remain eligible. No execution-copy permission is implied by the security-record
acknowledgement alone. Preparation precedes the provider deadline and is not
GPU hardware qualification. The command accepts no pack root, worker
path, trust key, device selector, model, audio, output path or timeout override.
It runs before every other private command dispatcher, so combining it with an
installer smoke, verifier, capture or benchmark mode is rejected before that
other mode can initialize.

The probe reuses production catalog/signature/inventory/epoch verification,
canonical worker launch and challenge-bound Hello/device binding. It issues no
model, audio, health or inference command and does not enter the normal worker
registry. Its stdout is one bounded JSON document containing only categorical
stages and authenticated, schema-approved device facts. Device display names,
volatile process indexes, raw Hello frames, native errors and worker stderr are
excluded; driver identity is represented by a SHA-256 rather than raw text.

At the launch stage, `vulkan_loader_identity_mismatch` means the signed
inventory's adjacent Vulkan loader has a different size or SHA-256 from the
desktop's reviewed loader. This check happens before the child starts. Use
a matching verified worker pack and desktop build. Replacing the DLL would
invalidate the signed inventory. Other launch failures keep their existing
categories, and an expired discovery deadline takes precedence.

The existing ten-second provider-discovery budget is shared by all accepted
pack launches and Hello exchanges. Catalog hashing, signature verification and
OS security-record locking happen before that provider budget and are not
claimed to fit inside it. Started and late unpublished workers share a further
two-second cleanup grace. Missing usable bindings or unconfirmed cleanup makes
the command fail. A report is always unqualified and never Auto-eligible; it is
not inference, performance or release evidence.

Only validated Hello/Ready wire frames may be retained, bound to their actual
worker generation. Capturing arbitrary IPC would expose audio, model paths or
transcripts. Do not retain PCM, transcription responses, native stderr, user
paths, raw audio or transcript text in the report. Transcript comparison uses
digests computed in memory. Outputs must be bounded and published without
replacing an existing result.

## Negotiated provider observations

The collector negotiates version 2 of the runtime-observation extension on
**both** authenticated worker generations before decoding audio or issuing a
model request. Negotiation does not sample memory. An unsupported worker fails
this preflight; the collector does not fall back, rebuild a worker or weaken
pack verification. Existing Hello, Ready and RuntimeTranscript shapes and
SCIF protocol 5 / worker ABI 1 remain unchanged. The extension is additive on
the private, exact-build-bound connection, not compatibility with arbitrary
older workers. Ordinary workers implement the responder; only the opt-in
collector initiates it. Version-1 response shapes remain unchanged; version 2
uses distinct supported, started and completed responses carrying the new
availability observation beside the raw provider snapshot. Mixing negotiated
versions or response shapes is an error, not a downgrade path.

Immediately before each individual CPU/GPU batch, `BeginRuntimeObservation`
binds the next GGUF model digest and captures a fresh provider enumeration.
The GPU sample is not a cached reading from before the preceding CPU run.
The worker permits one observation at a time and binds it to the actual
batch session and begin/end request IDs. A successful batch captures the
loaded model's fresh device observation. `FinishRuntimeObservation` must
match the original observation request and consumes that result once.
Cancellation, failure, unload, invalid correlation or worker replacement
invalidates the observation. Unrelated or cross-role commands also invalidate
the pending result; read-only worker health checks are allowed between phases.
No observation request extends a model lifetime through keepalive inference or
silently re-primes an expired warm model.

The bounded typed snapshots contain no paths, audio, transcript text or native
error messages. Available GPU snapshots must match the authenticated backend,
provider, stable device and total memory, independently of the volatile process
index. The collector checks this binding before sending the model or audio,
and checks the after snapshot again before reporting it. CPU snapshots are
`not_applicable`; an unreported total or failed loaded-model query can be
explicitly `unavailable`, never fabricated zero memory. Existing device-binding
checks may reject an observation before it reaches that unavailable result;
unknown measurements must never relax those checks. Available raw values retain
`value_semantics: native_backend_defined` and
`admission_validity: unestablished` on both backends. These are measurement
reports, not evidence that a model fits or a backend qualifies for Auto.

## Source-defined memory availability

The separate `memory_availability` pair describes fresh worker-side queries,
not a reinterpretation of `provider_memory` or Windows process counters.
Each observation has one of three statuses:

- `not_applicable` with `reason: cpu_provider` for CPU workers.
- `unavailable` with a bounded reason when support, exact device mapping or a
  valid query is missing. This is not a measurement of zero.
- `observed` with the authenticated backend/provider/stable device, the
  method's capacity and `available_memory_bytes`, and worker-constructed
  source metadata. A successfully measured zero stays observed.

The CUDA source is `cuda_mem_get_info`, emitted only at the fresh query
boundary of the compiled, authenticated Windows CUDA worker. It is not a
label that a caller can attach to an arbitrary raw snapshot. CUDA reports
current-context capacity and an OS-reported free-memory estimate; competing
allocations can change it, and successful allocation of the reported amount
is not guaranteed. See the pinned
[CUDA 12.8.1 memory-query contract](https://docs.nvidia.com/cuda/archive/12.8.1/cuda-runtime-api/group__CUDART__MEMORY.html).

The Vulkan source is `vulkan_memory_budget`. The worker uses the trusted
loader, independently matches the selected physical device by stable OS
identity, and checks `VK_EXT_memory_budget` support. It must never join the
native and Vulkan device lists by enumeration index or display name. The
bounded, ordered heap inventory records index, flags, size, budget and usage.
`all_heaps_integrated` selects all heaps for integrated devices;
`device_local_heaps` selects device-local heaps for discrete devices.
Other device classes and unsupported or ambiguous mappings remain unavailable.

These are single-physical-device observations. The pinned native provider
creates a singleton logical device without `VkDeviceGroupDeviceCreateInfo`.
`VK_MEMORY_HEAP_MULTI_INSTANCE_BIT` describes a heap's behavior when a logical
device represents multiple physical devices; its presence alone does not mean
Scribe uses such a device group. Preserve this capability bit in the inventory
and apply the same heap-selection rules without aggregating other physical
devices. Malformed LUID node masks and unknown heap flag bits remain rejected.
Future native device-group allocation requires a separate scope review. See
the Vulkan contracts for
[heap flags](https://docs.vulkan.org/refpages/latest/refpages/source/VkMemoryHeapFlagBits.html)
and [logical-device groups](https://docs.vulkan.org/refpages/latest/refpages/source/VkDeviceGroupDeviceCreateInfo.html).

Headroom is the checked sum of `max(budget - usage, 0)` for the selected
heaps. Usage at or above budget yields zero headroom while preserving both
original counters. Active heap budgets must be positive and no larger than
heap size; unused array entries must be zero. Invalid counters, unsupported
heap scope and arithmetic overflow must not produce a plausible repaired
reading. Vulkan budgets and usage are changing process-level estimates, not
physical free VRAM. See the
[Vulkan memory-budget specification](https://docs.vulkan.org/refpages/latest/refpages/source/VkPhysicalDeviceMemoryBudgetPropertiesEXT.html).

For an authenticated Windows Vulkan worker Hello, the worker collects one
fresh bounded Vulkan snapshot inventory for that Hello and applies this same
exact stable-identity/class/heap derivation to each already-resolved provider
device. The native `memory_total_bytes` remains the parent identity and
reconciliation input. The Hello advertises derived headroom only when the
selected Vulkan heap capacity exactly equals that unchanged native total;
query failure, absent extension, invalid heap data, missing or ambiguous
mapping, and capacity mismatch all project into its existing availability
scalar as `0`. There is no raw provider-free fallback or mismatch clamp. That
scalar zero is conservative unavailable-or-exhausted state, while this
observation extension retains its typed `unavailable` reasons and a valid
measured zero remains `observed`. Positive policy floors consequently reject
the scalar zero. Snapshot inventories are not cached across worker launches,
and CPU, CUDA, Metal, non-Windows, and desktop behavior is unchanged.

Both methods retain the existing generation/model/batch correlation and
before/after validation. Cancellation, stale completion or device changes
cannot reuse an earlier pair. No availability observation alone establishes
that a model fits or enables Auto. Hardware validation and consistent
qualification/runtime admission semantics remain required before policy can
consume these measurements.

## Measurement meanings

Worker process observations must use the retained child process handle, not a
caller-supplied PID. Sampling stops when the lease is invalidated or the worker
exits; a replacement generation cannot inherit earlier measurements.

- `elapsed_ms` is the collector's instrumented request window, including
  sampling setup and observation-control overhead, but excluding sampler
  finalization after the observed request returns. It is not yet a complete
  cold/warm qualification timing contract. Campaign mode defines separate
  cold/warm boundaries below; qualification must still measure instrumentation
  overhead before comparing these observations with ordinary application latency.
- Process memory is current private commit (`PrivateUsage`), sampled over the
  individual observation window. The reported maximum is a sampled maximum,
  not a guaranteed instantaneous peak or a process-lifetime high-water mark.
- GPU process memory uses the selected adapter and explicit **local** and
  **non-local** memory segments. Keep those names. Do not automatically relabel
  them dedicated VRAM and shared host memory, especially on integrated GPUs.
- Windows memory budget is not provider free memory. Do not substitute budget
  minus process usage for a CUDA/Vulkan allocator's free-memory observation.
- A native provider's `memory_free` field is also backend-defined. In the
  pinned transcribe-cpp 0.1.3 native implementation, CUDA uses `cudaMemGetInfo`,
  while Vulkan uses heap budget minus heap usage when its memory-budget
  extension is available and otherwise returns total heap capacity. The public
  wrapper does not expose which Vulkan path was taken. Record such values as
  `provider_reported_memory_free_bytes`, not verified physical free memory.
  A fresh snapshot alone therefore cannot establish Vulkan memory admission
  or a qualification memory floor; native provenance remains required.
- The public wrapper also permits zero for an unreported free-memory value.
  Preserve a reported zero when total memory is known; it might mean exhaustion
  or an unreported value. Mark admission validity as unestablished rather than
  inventing that distinction. A zero total is unavailable, and a reported free
  value greater than total is invalid; never clamp it to produce a plausible
  successful observation.
- Preserve unknown or unavailable measurements. Do not replace them with zero,
  claim no throttling, or infer inference-thread count from OS process threads.
- Record power at both request endpoints; unknown or differing readings
  invalidate the observation. These endpoint checks do not establish that an
  AC-to-battery-to-AC transition was absent between readings. Do not migrate
  or replay a request to make it qualify.

The native implementation uses `D3DKMTQueryVideoMemoryInfo`, using an adapter
opened from an independently matched LUID and a retained process handle with
`PROCESS_QUERY_INFORMATION`. Ambiguous adapter mappings and unsupported linked
adapter configurations must be rejected rather than guessed. A physical-node
index inside an already identified adapter is not a persistent device identity.

The initial Windows mapping accepts canonical `native:luid:<16 lowercase hex>`
and the worker's zero-domain PCI identities, such as `native:0000:01:00.0`
or `native:pci:00000000:01:00.0`, without rewriting their stable identity.
UUID-only identities are rejected: the collector cannot yet independently map
a provider UUID to a Windows adapter. Nonzero PCI domains and linked
physical adapters are also unsupported. This limits which verified workers the
observer can measure; it does not change normal application device selection.

Microsoft documents the relevant definitions:

- [Process private commit and lifetime peak counters](https://learn.microsoft.com/en-us/windows/win32/api/psapi/ns-psapi-process_memory_counters_ex).
- [Process- and adapter-bound video-memory query](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/d3dkmthk/ns-d3dkmthk-_d3dkmt_queryvideomemoryinfo).
- [Dedicated and shared memory on both GPU classes](https://devblogs.microsoft.com/directx/gpus-in-the-task-manager/).
- [Known inaccurate GPU Process Memory performance counters](https://learn.microsoft.com/en-us/troubleshoot/windows-client/performance/gpu-process-memory-counters-report-wrong-value).

A development read-only probe on 2026-09-25 checked the installed Windows SDK's
x64 layout and successfully queried both segments on three enumerated adapters
for the probe's own process. That process had no GPU workload and reported zero
usage. This establishes local API availability only: it does not verify
selected-worker mapping, linked-adapter handling, nonzero usage accuracy,
sampling overhead or behavior under inference load. No other process was
sampled or altered, and no persistent probe artifact was created.

## Remaining integration

The [performance-only contract](WINDOWS_GPU_PERFORMANCE_CANDIDATES.md) records
sampled private commit and separate local/non-local segments without forcing an
unused pool to zero based on GPU class. Its acquisition records the actual
native-default thread request of zero, with resolved count null, while retaining
host/affinity and worker/native-source bindings. The pinned library does not
expose its resolved count; OS process threads are not a substitute. This keeps
the application's scheduling unchanged without requiring a native fork just
for that field. Full-qualification schemas 2/3 keep their legacy shapes and
rules; neither old evidence nor this unsigned report may be relabelled as a
new authenticated capture.

Raw provider observations remain separate from the performance contract's
admission inputs. The completeness of separately supplied numeric admission
values is not proof of their measurement semantics. Null admission inputs must
prevent a candidate floor or policy; the raw values in this report cannot supply
them automatically. Reviewed, pinned acquisition code and protected capture
custody are still required to establish valid production admission observations.

Provider-memory provenance is a separate prerequisite for safe Auto memory
admission. Existing startup snapshots cannot substitute for fresh before/after
measurements, nor can a fresh provider value establish its own memory
semantics. Raw observations here do not satisfy that admission prerequisite.
The separate worker-only Vulkan query records budget-headroom observations
without modifying the native library. It does not prove which internal native
branch supplied the unchanged raw snapshot. Qualification and runtime
admission must use consistent measurement semantics before such observations
can affect Auto; there is no evaluator adapter in this observer.

The Hello headroom projection is likewise an authenticated worker fact, not
unsigned capture custody, a native-memory acquisition proof, hardware
validation, or a qualification result. Existing production trust and
default-deny Auto policy remain unchanged.

The paired warm campaign retains one CPU worker and one GPU worker, executing
inference serially. This exception stays private to the collector and is bounded
to two workers; ordinary application residency is unchanged. Retained-model
interference still needs measurement before qualification. The collector owns
the five-minute idle lifetime; it rejects an expired warm generation instead
of adding keepalive inference or silently priming it again.

Hardware counter validation, qualified paired-run evidence, protected capture
custody, candidate-installer integration and unchanged-artifact promotion remain
separate acceptance gates. Passing deterministic observer tests alone does not
establish GPU performance or production readiness.

Final-installer qualification now has schema v4 for these actual observations.
It retains the separate full-qualification installer, attestation, scenario and
power boundaries while requiring native-default threading, the
`windows_local_non_local_segments` identity/execution observer, sampled private
commit, local/non-local segments, typed raw provider observations, and a
separate numeric-or-null admission pair. Legacy full-qualification schemas 2/3
still require their older threading and memory shapes; neither transforming old
or unsigned observer output into v4 nor rebinding historical evidence is a valid
way to qualify the final installer. Fresh authenticated acquisition, protected
capture custody, candidate-installer integration and unchanged-artifact
promotion remain separate acceptance gates.

## Development interface

The opt-in feature is `windows-gpu-capture-observation`.
It is excluded from ordinary release builds. The collector command is
`--scribe-windows-gpu-capture-observation` with exactly one value for each of:
`--model`, `--model-sha256`, `--wav`, `--wav-sha256`, `--gpu-pack-id`,
`--gpu-backend`, `--gpu-device` and `--output`. Paths must be absolute, hashes
lowercase SHA-256, and the backend `cuda` or `vulkan`. The worker paths are not
caller inputs: CPU resolution remains digest-anchored and GPU discovery remains
signature-verified.

Single-pair and campaign captures verify both file digests and retained
lengths, then check the WAV header before worker startup or provider discovery.
They share the application benchmark's limits of 256 MiB encoded, 1–8 channels,
8–192 kHz, 32 million source samples across channels and 600 seconds of audio.
The declared sample data must fit in the retained file. An input that fails
these checks produces no report. Full decoding uses the same open file after
both workers negotiate observation support.

For a controlled diagnostic run, the wrapper and collector also accept one
complete frozen identity set. The eleven values are
`--cpu-worker-build-id`, `--cpu-worker-sha256`, `--cpu-worker-protocol`,
`--cpu-worker-abi`, `--gpu-worker-build-id`, `--gpu-worker-sha256`,
`--gpu-worker-protocol`, `--gpu-worker-abi`, `--gpu-pack-version`,
`--gpu-pack-sha256` and `--gpu-pack-security-epoch`. The CPU and GPU worker
protocol must be `5`, both worker ABIs must be `1`, worker build IDs are bounded
visible ASCII identities, hashes are nonzero lowercase SHA-256 values, the pack
version is a canonical lowercase immutable-store component, including the
reserved Windows-name check used by pack verification, and the security epoch
is a positive canonical decimal. Supplying only part of the set, a duplicate
parameter, or a malformed value fails before collector file access.
When the set is omitted, the existing diagnostic behavior is unchanged.
These are denial-only constraints over ordinary verified resolution; they do
not turn an unsigned observation into qualification evidence or enable Auto.
Before the first provider probe, the collector admits the trusted CPU worker
and the unique signed GPU lease against the complete tuple, retaining the CPU
file handle through probing. Every subsequent cold launch rechecks the same
tuple, and a warm run remains bound to its original authenticated generation.
No failure replaces the tuple with newly discovered values or authorizes replay.

### Capture-owned worker scheduling constraint

With that complete frozen identity set, an operator may additionally supply
`--worker-allowed-processor-mask` (PowerShell `-WorkerAllowedProcessorMask`).
The value is exactly sixteen lowercase hexadecimal digits, nonzero, without a
`0x` prefix. Omit it to preserve existing scheduling. It is a denial-only
constraint, not a source of worker trust or qualification authority.

The collector admits a single active processor group, group zero, and freezes
the collector process/system masks before provider discovery. The requested
mask must fit both. One immutable policy follows CPU and GPU factories,
discovery probes and subsequent cold/warm launches; unsupported or changed
topology fails rather than choosing a different mask. By default only capture-owned
workers are constrained. The UI, unrelated applications, Windows settings and
native-default inference-thread requests are unchanged.

For this opt-in policy only, a native Windows launcher creates the worker in
its fresh unnamed, non-inherited job using `PROC_THREAD_ATTRIBUTE_JOB_LIST`.
Affinity and kill-on-close limits are configured before process creation, so
they apply before the initial thread runs. Job-list or nested-job failures do
not retry through ordinary spawning or post-spawn assignment. An explicit
`PROC_THREAD_ATTRIBUTE_HANDLE_LIST` restricts inheritance to exactly four
handles: child stdin, stdout, stderr and the parent-liveness reader. The job
and parent pipe ends are not inherited. The ordinary no-policy `Command`
launcher is unchanged.
Diagnostic launches use an owned `NUL` stderr handle. Other capture launches
duplicate the collector's stderr and fail before process creation if it is
unavailable, including a GUI host without a stderr handle.

Before returning a launched worker to the supervisor, the launcher verifies
the same owned job's limits, exact child membership and a nonzero permitted
child-process mask using retained handles,
without PID lookup. Nested jobs can narrow the effective set; individual
threads can use subsets. This enforces an allowed set, not continuous use of
every requested processor. Request-boundary checks validate the retained
generation and policy; an enforcement failure retires that generation rather
than replaying on a replacement. Heavy job queries do not run in the 5 ms
telemetry sampler.

The worker-only boundary includes **the worker's first instruction**, not just
Hello/provider discovery and inference. This constrains the worker and its
non-breakaway descendants, not the collector or the host. Cold timing begins
earlier, so the worker-only option is not complete cold-window control.

#### Optional collector scheduling constraint

Add `--constrain-collector` (PowerShell `-ConstrainCollector`) to constrain the
disposable capture collector to the same allowed processor mask. This boolean
option requires both the worker mask and the complete frozen identity set;
duplicate, valued or incomplete CLI forms fail before input file access.
Omitting the option, or passing PowerShell `-ConstrainCollector:$false`, preserves
the existing worker-only behavior.

The collector enters a fresh unnamed, non-inherited **affinity-only** job before
input I/O, provider discovery or any measured window. This job deliberately has
no kill-on-close limit: closing a self-owned job must not terminate the collector
before it can report an error. The guard is retained through capture, publication
and worker cleanup. Worker policy admission freezes the narrowed collector
topology afterward, and the collector constraint is rechecked before measured
windows and publication. Unsupported topology, assignment, membership or
readback failures abort; there is no unconstrained fallback. The existing
worker-owned kill-on-close jobs remain unchanged.

Job assignment is not undone. Capture dispatch is exit-only, including failures
after assignment; it cannot continue into the UI. Only this disposable process
and its owned workers are affected, never the wrapper, parent shell, test host,
unrelated applications or system settings. This is an allowed-processor
constraint, not a promise of processor occupancy, inference thread count,
background-load control or isolation of a personal PC.

`environmental_controls.affinity_control` stays
unavailable; reports remain unsigned, unqualified and ineligible for Auto.
The report schemas are unchanged. Authenticated whole-window evidence,
isolation, background load, power/thermal controls
and authenticated acquisition custody remain separate qualification gates.

The native route uses the same sanitized environment, trusted system current
directory, exact executable identity guards and private pipe protocol. It
retains owned process handles, never reopens a PID, and records diagnostic
process creation before post-create validation. Setup failures after creation
terminate the owned worker job and confirm both leader exit and zero active
job processes under a bounded deadline. An exited leader alone does not prove
descendant cleanup; failed or timed-out cleanup remains explicitly unconfirmed.

Microsoft documents [job affinity and nested limits](https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-jobobject_basic_limit_information),
[exact-job membership](https://learn.microsoft.com/en-us/windows/win32/api/jobapi/nf-jobapi-isprocessinjob)
and [process/system mask semantics](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-getprocessaffinitymask).
The [startup-attribute API](https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-updateprocthreadattribute)
supports job lists on Windows 10 and newer; Microsoft's
[creation-time assignment explanation](https://devblogs.microsoft.com/oldnewthing/20230209-00/?p=107812)
describes the first-thread boundary. No nightly Rust process extension is used.

Native launch tests cover partial startup-attribute failures and exact-once
release, unavailable stderr, private stdio/liveness inheritance, cancellation
and liveness EOF, post-create diagnostic ordering, native query failures,
bounded cleanup and live descendants after leader exit. Owned fixtures also
exercise drop-only job termination, legal exit code 259, canonical executable
paths containing spaces and Unicode beyond 260 UTF-16 units, and lossless
arguments/environment values. Nested-job coverage includes compatible nesting
and an owned ancestor's active-process limit rejecting child creation; it does
not establish UI-restricted hierarchy compatibility. The four ignored fixture
entrypoints are child-only helpers that their parent tests explicitly execute.
No test assigns the test host to a job.

`scripts/run-windows-gpu-capture-observation.ps1` is a convenience wrapper around
an independently trusted collector executable. `CollectorPath` and
`CollectorSha256` identify that build; the remaining named parameters forward
the inputs above. The optional PowerShell frozen identity parameters are
`CpuWorkerBuildId`, `CpuWorkerSha256`, `CpuWorkerProtocol`, `CpuWorkerAbi`,
`GpuWorkerBuildId`, `GpuWorkerSha256`, `GpuWorkerProtocol`, `GpuWorkerAbi`,
`GpuPackVersion`, `GpuPackSha256` and `GpuPackSecurityEpoch`; they must be
provided together. Keep the executable and its parent directories in a trusted,
operator-controlled location. The wrapper's supplied digest does not establish
build provenance or grant pack trust. It performs no build, download or signing.
It explicitly waits for the GUI collector and checks that process's exit code,
independently of PowerShell's `$LASTEXITCODE`. Its verified-executable read lock
remains held until termination, and a failed capture's report is preserved.

The schema-3 report kind is `windows_gpu_capture_observation`, with
`unsigned:true`, `unqualified:true`, `auto_eligible:false` and
`release_approved:false`. It is not accepted as a qualification evidence bundle.
Each worker has a `provider_memory` pair with `before` and `after` typed raw
observations, unchanged from schema 2, and a separate `memory_availability`
before/after pair. Schema 1's top-level provider-free-memory placeholder is
not restored. Resolved inference-thread count and thermal state remain explicit
unavailable observations, not fabricated successful facts. There is no legacy
report conversion or qualification adapter: old observations must not be
relabelled as new captures.

## One-power paired campaign

Add `--campaign-power ac` or `--campaign-power battery` to select campaign mode.
The PowerShell wrapper exposes the same option as `-CampaignPower ac` or
`-CampaignPower battery`. Omit it to preserve the single-pair schema-3 report.
Values must be lowercase and explicit; there is no `auto` or unknown-power
campaign. The collector observes power, never changes it or asks the operating
system to switch plans. Each request must match the requested power at both
endpoints. As with single-pair observations, this does not establish the absence
of a brief power transition between endpoint readings.
Cold and priming requests retain their initial power reading from before worker
launch and check power again before dispatch; a change during startup must not
be hidden by a later pre-inference reading.

The fixed sequence is:

1. Resolve and retain the verified model/WAV and exact GPU pack/device binding.
   Preflight both workers' observation support outside measured windows, then
   shut down these probe workers. They cannot become cold-run generations.
2. Run five cold CPU/GPU pairs, alternating which target runs first. Every
   measured request creates a fresh worker/model and shuts it down afterward.
3. Create two fresh workers and prime each exactly once. Preserve these two
   priming observations separately; they are not warm measurements.
4. Run twenty warm CPU/GPU pairs, alternating order and executing inference
   serially. Require the primed worker generation and actual warm-reuse/model
   load diagnostics; do not restart, fall back, repeat a failed request, or
   silently prime again.

Each subsequent worker launch still performs ordinary pack verification and
stable-device remapping. Retaining a selection does not grant a worker-path,
pack-trust or device-index override.
After capture, both capability negotiation and transcription stay bound to that
worker generation. Losing the worker fails the attempt; neither operation may
implicitly launch a replacement.

The collector's idle watchdog enforces `WARM_MODEL_TTL` (five minutes), including
when the opposite target is still transcribing or priming. Idle time starts at
the correlated request result, before report processing. Expiry retires only
the idle generation, makes the campaign incomplete, and prevents another warm
request. An already active request may settle; its output is not replayed.

### Timing and report boundary

The timing label is an **instrumented, prepared-audio, fixed-target request
window**, not ordinary-application end-to-end latency:

- Cold timing begins before constructing/launching the measured worker and
  includes handshake, observation negotiation, model loading and the request.
- Warm timing begins before the per-request observation/sampling setup.
- Both stop when the correlated observed result returns. Sampler finalization,
  transcript hashing, report serialization/publication and shutdown are outside
  the window. Discovery, input hashing and audio preparation are also outside.
- Record `backend_ms` from the runtime's reported processing duration, plus
  `model_load_ms` and `warm_reused`. Never subtract an estimated instrumentation
  overhead or replace a measured zero duration with a fabricated positive value.

GGUF batch load diagnostics belong to the actual load decision performed by
`BeginBatch`, not an earlier warm-model preflight or the later decode's warm
check. The worker preserves that load's reuse flag and measured duration in the
result, while keeping the decode's transcript and processing duration. Batch
decoding uses only the exact retained model: a changed runtime/device environment
fails before decoding instead of implicitly loading or replacing the model.
An explicit earlier model load can therefore make `BeginBatch` genuinely warm;
no campaign phase is used to manufacture these values. Existing worker binaries
require a new build to gain this correction.

Campaigns use a distinct `windows_gpu_capture_campaign` schema-3 report, bounded
to 32 MiB, at most 14 captured worker handshakes and 52 request records. A
successful sequence has 50 measured records and two separately identified
priming records. Deduplicate actual validated Hello/Ready bytes by their bound
generation; retain timing, memory, power and transcript digests without raw
audio, transcript text, user paths or native error messages.

Every campaign run, including CPU, failed and priming records, serializes
top-level `available_device_memory_bytes_before` and
`available_device_memory_bytes_after`. They are both null for CPU, failed,
unavailable or mixed availability endpoints, and for a valid Vulkan
scope-capacity mismatch. Numeric values occur only as a complete before/after
GPU pair after each fresh typed endpoint validates against the authenticated
worker identity and source semantics. CUDA retains its exact authenticated
native total check. Vulkan additionally requires the selected-heap capacity to
equal that authenticated native total at both endpoints; a valid mismatch is a
diagnostic null/null projection, never a clamp or fabricated zero. A measured
zero headroom remains numeric zero, and before/after values remain independent.

This is a supported source-defined measurement projection from
`memory_availability`, not a reinterpretation of `provider_memory`, D3DKMT
telemetry, process memory, an authenticated Hello scalar, or another fallback.
It does not create signed capture custody, an evidence adapter, a model-fit
claim, a candidate admission floor or Auto authority. Priming records may carry
the same projection but do not establish a cold-load or policy floor.

The schema-2 worker **process** affinity fields remain in schema 3 at each
request endpoint.
The endpoint observer remains read-only and queries the retained
generation-bound process handle; it never looks up a PID or sets process/thread
affinity. The optional capture launcher job constraint above is separate.
Available observations contain
the single processor-group number and canonical fixed-width hexadecimal process
and system masks. A host with more than one active processor group is reported
as unsupported because current Windows versions can let processes span groups
while `GetProcessAffinityMask` exposes only primary-group masks. Group-query
failures, topology changes during a query and invalid or partial masks remain
typed unavailable observations. A stale or replaced lease instead fails the run
as an identity mismatch and is never rebound to another worker.

`changed` is present as true or false only when both endpoint facts are fully
available; if either endpoint is unavailable it is null because equality is
unknown. A terminal failed request may retain a known `before` prefix with a
null `after`; successful records require both endpoints. Equal endpoint masks
are observations, not evidence that affinity was
continuously controlled between the queries. The existing
`environmental_controls.affinity_control` therefore remains unavailable, and
these facts are not qualification or scheduling-control claims. Single-pair
observation schema 3 is unchanged.

Handled acquisition failures retain categorized failed records and publish an
incomplete report after cleanup attempts. Do not drop a failure or fabricate
unattempted records to fill the expected count. Input-validation or publication
failures can prevent report creation; a report is never overwritten. Incomplete
campaigns return failure even when a diagnostic report was written.

The report remains unsigned and unqualified, with `auto_eligible:false` and
`release_approved:false`. Missing thermal/background-load, complete host,
affinity and power-plan controls remain unknown, not successful facts. This
runner does not convert reports into signed evidence, derive qualification or
production-policy admission floors, or enable Auto. Warm availability already
includes a resident model and cannot establish the free memory needed to load it
from cold. A separately reviewed qualification stage must validate
instrumentation overhead, retained-model interference, native counters,
representative hardware and capture custody.

The affinity queries use Microsoft's read-only
[`GetProcessAffinityMask`](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-getprocessaffinitymask)
and
[`GetProcessGroupAffinity`](https://learn.microsoft.com/en-us/windows/win32/api/processtopologyapi/nf-processtopologyapi-getprocessgroupaffinity)
APIs. Their endpoint results do not establish a resolved native inference-thread
count, which remains unavailable.

## Investigate the first Vulkan request on Windows

Use this ignored Rust test only for supervised development on a trusted machine.
It times the native Whisper Tiny session in a separate test process. It does
not exercise worker authentication, IPC or the app's end-to-end path. Keep
the original campaign and all of its cold samples for the release comparison.

1. With the reviewed Windows build environment, CPU worker pin and Vulkan SDK,
   build `cargo test --locked --offline --release --bin local-transcriber --features vulkan-acceleration --no-run`.
   Copy only that test executable and the reviewed policy `vulkan-1.dll` into
   a private directory. Before launch check the executable against the build
   output and the DLL's size and SHA-256 against
   `native/vulkan-policy-loader/source-manifest.json`. The loader can be mapped
   before Rust starts. Never substitute the SDK DLL.
2. Launch by absolute path with the worker environment allowlist
   (`SystemRoot`, `WINDIR`, `TEMP`, `TMP`, `USERPROFILE`, `LOCALAPPDATA` and
   `APPDATA`), the system working directory,
   `VK_LOADER_LAYERS_DISABLE=~all~`, and these child-only variables. Prefix
   every name below with `SCRIBE_VULKAN_STAGE_`. Use lowercase hex digests.
   - Set `DEVICE` and `DRIVER_SHA256` from one authenticated Vulkan probe
     record's stable device identity and driver identity digest.
   - Set `MODEL` to the absolute path of the catalogued Tiny English GGUF
     and `WAV` to a short public single-utterance WAV. Pin the original bytes
     with `WAV_SHA256`. Supply `TRANSCRIPT_SHA256` from the corresponding CPU
     reference with campaign whitespace and case normalization, including
     all punctuation.
3. Pass exactly `embedded_runtime::tests::vulkan_profile::whisper_first_and_retained_stages --exact --ignored --nocapture --test-threads=1`.
   The test requires a dedicated process because it changes DLL search
   policy and silences the native transcriber log sink.
   Bound the child lifetime, drain both streams privately and require exit
   zero, one passing test and one `SCRIBE_VULKAN_STAGES` record. Discard raw
   native logs and remove temporary copies after inspection.

The test resolves the current device index, checks the loaded model's GPU
and driver again and checks both transcripts before printing any timings.
`load_us` covers model and session creation. Each `run_us` brackets a native
run on that session. The native counters describe mel extraction, first-chunk
encoding and subsequent decoding/finalization. Unavailable counters are
`null`. The counters need not sum to wall time, cannot isolate shader
compilation and can include later chunks in the decode interval. A fresh
process can still share driver caches with earlier processes. These samples
cannot qualify a pack or change Auto selection.

## Compare a completed campaign offline

The collector can finish successfully even when every GPU transcript differs
from its CPU pair. Run the comparison separately on a saved campaign before
interpreting its timings. Supply the absolute path and the lowercase SHA-256
recorded for that file. The command reads one bounded report, prints one JSON
summary, and leaves the file untouched.

```powershell
pwsh -NoProfile -File .\scripts\compare-windows-gpu-campaign.ps1 `
    -ReportPath $absoluteCampaignPath -ReportSha256 $recordedReportSha256
$comparisonExit = $LASTEXITCODE
```

For an independently reviewed reference, also pass
`-ExpectedTranscriptSha256 $expectedDigest`. Use the collector's UTF-8 digest
after collapsing whitespace, trimming and lowercasing. Punctuation is retained.
`expected_transcript_mismatches` counts individual measured requests against
that digest, or stays null when no reference was supplied. Pair agreement
alone cannot establish that either transcript was correct. A digest mismatch
cannot identify which words or punctuation differed.

| Exit | Meaning |
| --- | --- |
| 0 | All measured transcripts agree, any supplied reference matches, and both phase timings meet the comparison threshold. |
| 1 | Input rejected. Check the path, file hash, schema, completion, cleanup and record sequence. No partial summary is emitted. |
| 2 | The summary lists transcript variation, pair or reference differences, or a GPU end-to-end p95 over 110% of CPU in either phase. |

The comparison accepts complete unsigned schema-3 and guarded schema-4
campaigns from the current Windows CUDA and Vulkan providers. It checks the
guard's 108 observations when present. It verifies the fixed alternating
schedule and generation references, then excludes both priming records.
It compares each of five cold and twenty warm CPU/GPU pairs and counts
distinct digests across all 25 measurements per target. This catches shared
drift even when the two targets agree in every pair.

`cold.requests` lists the ten measured cold requests in acquisition order.
Each row contains only `pair_index`, `order_in_pair`, `target`, `end_to_end_ms`,
`model_load_ms` and `backend_ms`. Compare the first GPU request with the next
four to see whether an expensive first launch coincides with model loading
or backend processing. The remaining elapsed time includes other work such
as verification, process startup and observation. It cannot be attributed to
any one of them. A fresh worker does not imply a cold driver cache.

The model load and decode run sequentially within the request. The comparison
rejects inconsistent durations, including on the two priming records. A zero
load or backend duration remains zero. Every measured cold request still
counts toward p95, which is the maximum of five samples per target.

Cold and warm results separately report nearest-rank p50 and p95 for
instrumented end-to-end time, backend time, sampled private commit and GPU
local/non-local segment usage. Segment usage is not physical VRAM occupancy.
These diagnostics omit paths, device identities, handshake frames and hashes.
The report hash checks the chosen bytes only. This tool cannot authenticate
their origin, verify the installed payload, establish ordinary application
latency, issue qualification evidence or enable Auto. The installed verifier
still requires its own schema-3 report and independently pinned identities.

Run the focused offline fixtures with
`pwsh -NoProfile -File .\scripts\test-windows-local-frozen-test-installer.ps1 -CampaignComparisonOnly`.
The Windows packaging suite runs them as part of
`pwsh -NoProfile -File .\scripts\test-windows-release-packaging.ps1`.

## Optional sampled base power-scheme guard

Frozen campaigns may add `--guard-power-plan` (PowerShell `-GuardPowerPlan`).
It requires campaign mode and all eleven existing CPU/GPU worker and pack pins,
validated before input or executable access. Omitting it, or explicitly passing
`-GuardPowerPlan:$false`, preserves schema 3 and performs no power-scheme query.
Single-pair observation is unchanged. Existing installed schema-3 validators
continue rejecting the distinct guarded schema 4; this change does not adapt
diagnostics into qualification evidence.

Before opening model/audio inputs or constructing worker factories, the guard
captures the active **base** scheme using read-only PowrProf APIs. It obtains
the OS system directory through `GetSystemDirectoryW` and loads the fixed
`powrprof.dll` absolute path with `LOAD_LIBRARY_SEARCH_SYSTEM32`, only when the
guard is requested. Four fixed, exact-signature exports share an owned module
reference; setup failure and reader destruction release that reference. This
does not guarantee the module is unmapped if other owners retain it. Missing
DLLs/exports fail closed without an alternative search path. PowrProf remains
forbidden as a normal/delay PE import or bundled payload; existing desktop and
worker import policies stay unchanged. Module setup/release cost is included in
the observed query overhead and the cooperative read budget.

The guard enumerates
subgroups and their stored AC/DC DWORD indices, explicitly including root
settings through `NO_SUBGROUP_GUID`. A complete sample brackets enumeration with
active-scheme queries and requires two equal traversals. It rejects query errors,
zero or duplicate identifiers, malformed results, empty setting inventories,
more than 64 total subgroup namespaces or 1,024 total settings, and truncated
enumeration. Ordering is canonical before comparing and hashing snapshots.

Guarded acquisition rechecks against the original immutable baseline around
preflight and every request, then after all worker cleanup and before immutable
publication. Cold/prime prechecks precede model/audio dispatch. Warm prechecks
run outside lifecycle locks while the idle watchdog remains armed; beginning the
request then revalidates expiry and worker identity. The correlated response
timestamp still starts the five-minute idle lifetime before sampler completion
or the postcheck. A guard error latches, stops later requests, and preserves
existing retirement paths. An earlier request/cleanup failure remains visible
beside the independent guard failure; a final-check error publishes only an
incomplete diagnostic report.
Known failed requests return directly to terminal cleanup without another native
postcheck. Preflight workers are retired before their postcheck; failed preflight
skips it. The final post-cleanup check still observes independent scheme failure.

The new `base_power_scheme_guard` contains a fixed method
`powrprof_active_base_scheme_ac_dc_indexes_v1`, baseline `snapshot_sha256`,
subgroup/setting counts, attempted/completed checks, aggregate
`query_elapsed_micros`, and an optional categorical failure. A successful full
campaign requires exactly 108 checks: baseline, two preflight endpoints, two
endpoints for each of 52 requests, and final publication. Each sample's finite
queries share a cooperative three-second budget checked before/after native
calls; this cannot interrupt an OS call that blocks. Evidence counts are bounded
at 256. No GUIDs, setting values, friendly names or user labels are serialized.

The SHA-256 input is the domain bytes
`SCRIBE-WINDOWS-BASE-POWER-SCHEME-SNAPSHOT-V1` followed by a NUL, the scheme's
16 RFC-order GUID bytes, then a little-endian u32 subgroup count. Each sorted
subgroup contributes its GUID and little-endian u32 setting count; each sorted
setting contributes its GUID and little-endian u32 AC and DC indices. It is
distinct from the qualification contract's `power_plan_sha256`.

Prechecks add cost inside the cold, prime and warm end-to-end timing windows;
postchecks occur after the recorded response timestamp and sampler completion.
Aggregate query cost includes baseline, preflight and final checks as well.
These timings require separate instrumentation qualification. Endpoint equality
cannot establish continuous stability. Effective power-mode overlays, PPM/vendor
policies, thermal state and background isolation are not observed. Therefore
`effective_policy_observed` and `continuous_stability_established` remain false,
and `environmental_controls.power_plan` remains unavailable. All reports remain
unsigned, unqualified, not Auto-eligible and not release-approved.

The native contract is documented by Microsoft for
[`PowerGetActiveScheme`](https://learn.microsoft.com/en-us/windows/win32/api/powersetting/nf-powersetting-powergetactivescheme),
[`PowerEnumerate`](https://learn.microsoft.com/en-us/windows/win32/api/powrprof/nf-powrprof-powerenumerate),
[`PowerReadACValueIndex`](https://learn.microsoft.com/en-us/windows/win32/api/powrprof/nf-powrprof-powerreadacvalueindex)
and [`PowerReadDCValueIndex`](https://learn.microsoft.com/en-us/windows/win32/api/powrprof/nf-powrprof-powerreaddcvalueindex).

## Verification

The canonical offline verification entry point is:

```powershell
pwsh -NoProfile -File .\scripts\test-windows-gpu-capture-observation.ps1
```

It uses locked, offline Cargo commands: formatting, ordinary desktop, collector
and independent CPU-worker production checks, strict lint and positive test
discovery. Coverage includes shared benchmark input bounds, collector
preflight in both modes, capture-owned job affinity,
sampled base power-scheme guard,
native capture launch,
native telemetry, paired campaigns,
strict probe CLI, authenticated probe stages/privacy/cleanup, supervisor
observation controls/leases, authenticated Vulkan Hello memory projection,
provider-memory snapshots, Vulkan stage timing validation, retained GGUF native/runtime boundaries, capture
architecture guards and probe architecture guards.
Collector-affinity fixtures exercise exact affinity-only job limits, native-call
failures, topology/effective-mask drift, actual nested worker membership and
worker kill-on-close. Self-assignment runs only in an explicitly invoked ignored
child helper, with event/pipe gates and bounded exit/cleanup checks; the test host
never assigns itself. No-policy and post-assignment-failure child cases cover
unchanged scheduling and exit-only failure behavior. These are synthetic native
process tests, not GPU/model or protected-host qualification.
`-ScriptOnly` provides the fast inner-loop check: script parsing, 110
counted prelaunch argument/file-rejection assertions (including frozen identity
forwarding, partial, duplicate and malformed values), and nine local GUI-process
cases covering omitted identities, worker-only and collector constraints.
The latter compile a tiny x64 GUI fixture using the Windows .NET Framework C#
compiler (also required by the installer fixture tests). Event gates and bounded
watchdogs exercise waiting, absent/stale exit status, nonzero exits, literal
Unicode/metacharacter arguments, report preservation and executable-lock release.
They do not run Scribe, models, GPU providers or Cargo and do not access the
Scribe profile. Generated fixtures are removed on success; failure cleanup
retention is reported without hiding the original assertion failure.
Both modes also run fifteen in-memory runner contracts covering exact feature
arguments, locked/offline execution, list-before-run discovery, empty or wrong
test groups and nonzero discovery/execution exits. These use a fake Cargo
command and cannot substitute for native verification.
Eighty-eight in-memory forwarding cases additionally cover both GPU backends with the
campaign option omitted, on AC, or on battery, with and without the complete
frozen identity set, optional worker-only or collector constraints with the
complete set, an explicitly disabled collector switch, and omitted, disabled or
enabled power-scheme guards.
They preserve individual argument values containing spaces
and shell metacharacters. They exercise the actual PowerShell bound-parameter
dictionary, not just a Hashtable substitute, and launch no collector.
It does not replace the full command above.
Both strict lint configurations include `ui-harness`, matching the existing
release checks' shared UI-route coverage. Both lint all targets, with and without
the observer, so configuration-specific test helpers cannot escape the gate.
The production checks do not enable `ui-harness`, and no check in
this command enables a GPU inference provider by default.

Run native process fixtures in a normal Windows environment. A restricted
process broker can change handle inheritance; a sandbox-only failure must be
reproduced on unchanged source outside that broker before diagnosing Win32
behavior. Do not relax inheritance assertions or skip the native checks.

For a provider-enabled worker check, use the same command with
`-GpuProviderCheck Vulkan` or `-GpuProviderCheck Cuda` after provisioning the
reviewed backend SDK and compiler. This additionally checks the independent
worker, strictly lints all targets in the provider-enabled test configuration,
and runs the deterministic worker-observation/provider test groups in that
configuration. The Vulkan option also checks deterministic device remapping
for the stage test. The hardware test stays ignored in both modes. The
collector never enables a GPU provider.
`-ScriptOnly` rejects a simultaneous provider check rather than silently
skipping it. The command does not install or authenticate a toolchain itself;
toolchain provenance remains a separate prerequisite.

Windows CI uses the Vulkan option with its existing pinned SDK. It does not
claim CUDA coverage: the hosted runner does not provision the exact CUDA SDK
assembly, so CUDA verification requires the separate pinned local/build lane.

Dependencies and the reviewed native archive must already be available, as in
the existing Windows CI setup. Optional `CargoTargetDirectory` and
`NativeArchiveDirectory` select local caches without downloading or copying
them. CI calls this same script. A passing run establishes deterministic code
and contract checks, not real GPU counter accuracy, performance qualification,
production pack trust or release approval.
