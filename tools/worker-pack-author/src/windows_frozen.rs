//! Private, read-only proposal for independent review. Never a runtime policy.
use std::ffi::OsString;
use std::path::Path;

use anyhow::{Result, anyhow, ensure};
use serde::Serialize;
use sha2::{Digest, Sha256};

use crate::manifest::{
    APP_PROTOCOL_VERSION, Compatibility, PackBackend, PackVerifier, ProductionTrustRoot,
    RUNTIME_ABI_VERSION, TrustRoot, VerifiedCopyEntry, is_canonical_sha256,
};
use crate::store::pin_existing_pack_source;
use crate::windows_gpu_approved_signing::{
    WindowsSigningPolicy, expected_worker_origin, validate_policy,
};
use crate::worker_compatibility::{FrozenGpuBackend, FrozenGpuWorkerCandidate};

const POLICY: &[u8] = include_bytes!("../../../runtime-manifests/windows-gpu-signing-policy.json");
const LOADER: &[u8] = include_bytes!("../../../native/vulkan-policy-loader/source-manifest.json");
const TOOLCHAIN: &[u8] =
    include_bytes!("../../../runtime-manifests/gpu-worker-toolchain-windows-x64.json");

#[derive(Serialize)]
struct Review<'a> {
    schema_version: u8,
    target_os: &'a str,
    target_arch: &'a str,
    proposed_entry: FrozenGpuWorkerCandidate<'a>,
}

// Even if the production trust store grows, accept just the reviewed policy key.
struct PolicyKey<'a> {
    id: &'a str,
    bytes: &'a [u8],
}

impl TrustRoot for PolicyKey<'_> {
    fn public_key(&self, key_id: &str) -> Option<&[u8]> {
        (key_id == self.id).then_some(self.bytes)
    }
}

pub(super) fn inspect(arguments: Vec<OsString>) -> Result<String> {
    let options = super::parse_options(arguments)
        .map_err(|_| anyhow!("invalid frozen pack inspection options"))?;
    super::require_exact_options(
        &options,
        &[
            "--expected-pack-digest",
            "--pack-root",
            "--worker-source-revision",
        ],
    )?;
    inspect_with_policy(
        Path::new(super::required(&options, "--pack-root")?),
        super::required_utf8(&options, "--worker-source-revision")?,
        super::required_utf8(&options, "--expected-pack-digest")?,
        &serde_json::from_slice(POLICY)?,
        &ProductionTrustRoot,
    )
}

fn inspect_with_policy(
    root: &Path,
    revision: &str,
    digest: &str,
    policy: &WindowsSigningPolicy,
    trust: &dyn TrustRoot,
) -> Result<String> {
    ensure!(is_canonical_sha256(digest), "invalid expected pack digest");
    validate_policy(policy, trust)?;
    ensure!(
        policy.app_version == env!("CARGO_PKG_VERSION")
            && policy.protocol_version == APP_PROTOCOL_VERSION
            && policy.worker_abi_version == RUNTIME_ABI_VERSION,
        "incompatible Windows signing policy"
    );
    let origin = expected_worker_origin(policy, revision)?;
    let key = PolicyKey {
        id: &policy.key_id,
        bytes: trust
            .public_key(&policy.key_id)
            .ok_or_else(|| anyhow!("unknown policy key"))?,
    };
    let verifier = PackVerifier::new(
        &key,
        Compatibility {
            app_build: &origin.app_build,
            worker_build: &origin.worker_build,
            target_os: "windows",
            target_arch: "x86_64",
            allowed_backends: &[PackBackend::Cuda, PackBackend::Vulkan],
        },
    );
    let pinned =
        pin_existing_pack_source(root).map_err(|_| anyhow!("unsafe or missing pack root"))?;
    let lease = verifier
        .verify_pinned(pinned)
        .map_err(|_| anyhow!("signed pack verification failed"))?;
    // The desktop verifier can also accept an already approved foreign build.
    // That path must never let a reviewer attribute the worker to a new source.
    ensure!(
        lease.frozen_worker_approval().is_none(),
        "unexpected signed worker origin"
    );
    let pack = lease.verified_pack();
    ensure!(pack.pack_digest == digest, "unexpected signed pack digest");
    let (name, backend) = match pack.backend {
        PackBackend::Cuda => ("cuda", FrozenGpuBackend::Cuda),
        PackBackend::Vulkan => ("vulkan", FrozenGpuBackend::Vulkan),
        PackBackend::Metal => anyhow::bail!("unsupported Windows backend"),
    };
    ensure!(
        policy.packs.iter().any(|rule| rule.backend == name
            && rule.pack_id == pack.pack_id.as_str()
            && rule.provider == pack.provider
            && rule.worker_path == pack.worker_relative_path
            && rule.security_epoch == pack.security_epoch),
        "signed pack differs from Windows policy"
    );
    if backend == FrozenGpuBackend::Vulkan {
        verify_loader(lease.copy_entries())?;
    }
    let worker = lease
        .copy_entries()
        .iter()
        .find(|entry| entry.path == pack.worker_relative_path)
        .ok_or_else(|| anyhow!("missing signed worker"))?;
    lease.recheck().map_err(|_| anyhow!("pack root changed"))?;
    Ok(serde_json::to_string(&Review {
        schema_version: 1,
        target_os: &pack.target_os,
        target_arch: &pack.target_arch,
        proposed_entry: FrozenGpuWorkerCandidate {
            origin_app_build: &origin.app_build,
            worker_build: &origin.worker_build,
            worker_sha256: &worker.sha256,
            protocol_version: crate::worker_identity::PROTOCOL_VERSION,
            runtime_abi_version: pack.runtime_abi_version,
            backend,
            provider: &pack.provider,
            pack_id: pack.pack_id.as_str(),
            pack_version: pack.pack_version.as_str(),
            pack_digest: &pack.pack_digest,
            security_epoch: pack.security_epoch,
        },
    })?)
}

fn verify_loader(entries: &[VerifiedCopyEntry]) -> Result<()> {
    let toolchain: serde_json::Value = serde_json::from_slice(TOOLCHAIN)?;
    let pin = &toolchain["vulkan"]["policy_loader"];
    ensure!(
        pin["manifest_path"] == "native/vulkan-policy-loader/source-manifest.json"
            && pin["manifest_sha256"] == format!("{:x}", Sha256::digest(LOADER)),
        "inconsistent Windows Vulkan loader pin"
    );
    let loader: serde_json::Value = serde_json::from_slice(LOADER)?;
    let artifact = &loader["artifact"];
    ensure!(
        artifact["filename"] == "vulkan-1.dll"
            && entries.iter().any(|entry| entry.path == "bin/vulkan-1.dll"
                && entry.size_bytes > 0
                && artifact["size_bytes"] == entry.size_bytes
                && artifact["sha256"] == entry.sha256),
        "signed Vulkan policy loader is missing or stale"
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::manifest::{StoreComponent, compute_pack_digest, test_support::*};
    use crate::worker_compatibility::with_test_frozen_worker_policy;
    use std::fs;

    const REV: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";

    fn fixture(run: impl FnOnce(&Path, &WindowsSigningPolicy, &dyn TrustRoot, &str)) {
        let root = temp_root("review");
        let mut policy: WindowsSigningPolicy = serde_json::from_slice(POLICY).unwrap();
        let mut manifest = base_manifest();
        let origin = expected_worker_origin(&policy, REV).unwrap();
        let rule = &policy.packs[0];
        manifest.backend = PackBackend::Cuda;
        manifest.target_os = "windows".into();
        manifest.target_arch = "x86_64".into();
        manifest.pack_id = StoreComponent::new(&rule.pack_id).unwrap();
        manifest.worker_path = rule.worker_path.clone();
        manifest.payload[0].path = rule.worker_path.clone();
        manifest.provider = rule.provider.clone();
        manifest.security_epoch = rule.security_epoch;
        manifest.app_build = origin.app_build;
        manifest.worker_build = origin.worker_build;
        let digest = compute_pack_digest(&manifest).unwrap();
        let trust = write_signed(&root, manifest);
        fs::rename(root.join("bin/worker.exe"), root.join(&rule.worker_path)).unwrap();
        policy.key_id = "fixture-ed25519-v1".into();
        policy.public_key_sha256 = format!(
            "{:x}",
            Sha256::digest(trust.public_key(&policy.key_id).unwrap())
        );
        run(&root, &policy, trust, &digest);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn canonical_proposal_round_trips_without_relabeling_an_approved_worker() {
        fixture(|root, policy, trust, digest| {
            let report = inspect_with_policy(root, REV, digest, policy, trust).unwrap();
            assert!(!report.contains(root.to_str().unwrap()));
            let (header, entry) = report.split_once(",\"proposed_entry\":").unwrap();
            assert_eq!(
                header,
                r#"{"schema_version":1,"target_os":"windows","target_arch":"x86_64""#
            );
            let document = format!(
                "{header},\"entries\":[{}]}}",
                entry.strip_suffix('}').unwrap()
            );
            with_test_frozen_worker_policy(document.as_bytes(), || {
                let err =
                    inspect_with_policy(root, &"b".repeat(40), digest, policy, trust).unwrap_err();
                assert_eq!(err.to_string(), "unexpected signed worker origin");
            });
            assert!(inspect_with_policy(root, REV, digest, policy, &ProductionTrustRoot).is_err());
            let actual_policy = serde_json::from_slice(POLICY).unwrap();
            assert_eq!(
                inspect_with_policy(root, REV, digest, &actual_policy, &ProductionTrustRoot)
                    .unwrap_err()
                    .to_string(),
                "signed pack verification failed"
            );
        });
    }

    #[test]
    fn refuses_wrong_pins_policy_or_inventory_and_redacts_paths() {
        fixture(|root, policy, trust, digest| {
            for revision in ["short", &"A".repeat(40), &"b".repeat(40)] {
                assert!(inspect_with_policy(root, revision, digest, policy, trust).is_err());
            }
            for other in ["short", &"A".repeat(64), &"0".repeat(64)] {
                assert!(inspect_with_policy(root, REV, other, policy, trust).is_err());
            }
            let mut altered = policy.clone();
            altered.packs[0].security_epoch += 1;
            assert!(inspect_with_policy(root, REV, digest, &altered, trust).is_err());
            altered = policy.clone();
            altered.packs[0].provider.push_str("-other");
            assert!(inspect_with_policy(root, REV, digest, &altered, trust).is_err());
            let missing = root.join("private");
            assert!(inspect_with_policy(&missing, REV, digest, policy, trust).is_err());
            assert!(!missing.exists());
            assert!(inspect_with_policy(Path::new("."), REV, digest, policy, trust).is_err());
            assert!(inspect_with_policy(&root.join("bin/.."), REV, digest, policy, trust).is_err());
            fs::write(&missing, b"extra").unwrap();
            let rejected = || {
                let err = inspect_with_policy(root, REV, digest, policy, trust).unwrap_err();
                assert_eq!(format!("{err:#}"), "signed pack verification failed");
            };
            rejected();
            fs::remove_file(missing).unwrap();
            let worker = root.join(&policy.packs[0].worker_path);
            let link = root.with_extension("private-link");
            fs::hard_link(&worker, &link).unwrap();
            let linked = inspect_with_policy(root, REV, digest, policy, trust);
            fs::remove_file(link).unwrap();
            assert!(linked.is_err());
            fs::write(worker, b"edited worker").unwrap();
            rejected();
        });
    }

    #[test]
    fn requires_exact_sibling_loader_from_pinned_manifest() {
        let loader: serde_json::Value = serde_json::from_slice(LOADER).unwrap();
        let pin = &loader["artifact"];
        let entry = VerifiedCopyEntry {
            path: "bin/vulkan-1.dll".into(),
            size_bytes: pin["size_bytes"].as_u64().unwrap(),
            sha256: pin["sha256"].as_str().unwrap().into(),
        };
        verify_loader(std::slice::from_ref(&entry)).unwrap();
        assert!(verify_loader(&[]).is_err());
        for changed in [
            VerifiedCopyEntry {
                size_bytes: entry.size_bytes + 1,
                ..entry.clone()
            },
            VerifiedCopyEntry {
                path: "vulkan-1.dll".into(),
                ..entry.clone()
            },
            VerifiedCopyEntry {
                sha256: "0".repeat(64),
                ..entry
            },
        ] {
            assert!(verify_loader(&[changed]).is_err());
        }
    }

    #[test]
    fn no_extra_signing_authority_or_duplicate_inputs() {
        for extra in [
            "--fixture-signing",
            "--private-key",
            "--pack-root",
            "--private-input",
        ] {
            let mut args = vec![
                "--pack-root",
                "private-input",
                "--worker-source-revision",
                REV,
                "--expected-pack-digest",
                "invalid",
                extra,
            ];
            if extra != "--fixture-signing" {
                args.push("private-input");
            }
            let err = inspect(args.into_iter().map(OsString::from).collect()).unwrap_err();
            assert!(matches!(
                err.to_string().as_str(),
                "command has unknown or missing options" | "invalid frozen pack inspection options"
            ));
        }
    }
}
