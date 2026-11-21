#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
project_root=$(CDPATH='' cd -- "${script_dir}/../../.." && pwd)
temporary_root=$(mktemp -d)

cleanup() {
    rm -rf -- "${temporary_root}"
}
trap cleanup EXIT HUP INT TERM

source_repository="${temporary_root}/source"
stage_directory="${temporary_root}/stage"
install_root="${temporary_root}/releases"
mkdir -p "${source_repository}" "${stage_directory}" "${install_root}"
git -C "${source_repository}" init --quiet --initial-branch=main
git -C "${source_repository}" config user.name 'Release Test'
git -C "${source_repository}" config user.email 'release-test@example.invalid'
printf '%s\n' test > "${source_repository}/tracked.txt"
git -C "${source_repository}" add tracked.txt
git -C "${source_repository}" commit --quiet -m 'test release'
git -C "${source_repository}" tag -a v9.9.9 -m 'Release v9.9.9'
release_oid=$(git -C "${source_repository}" rev-parse HEAD)

bundle_name=release-geo-registry-v9.9.9.bundle
git -C "${source_repository}" bundle create \
    "${stage_directory}/${bundle_name}" refs/heads/main refs/tags/v9.9.9
printf '%s\n' 'fake Docker archive' > "${stage_directory}/source-linux-amd64.tar"
archive_size=$(wc -c < "${stage_directory}/source-linux-amd64.tar" | tr -d '[:space:]')
archive_sha256=$(sha256sum "${stage_directory}/source-linux-amd64.tar" | awk '{print $1}')
bundle_sha256=$(sha256sum "${stage_directory}/${bundle_name}" | awk '{print $1}')
config_revision=sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
image_id=sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd

cat > "${stage_directory}/source-manifest.txt" <<EOF
manifest_format=3
release_version=v9.9.9
release_tag=v9.9.9
git_commit=${release_oid}
platform=linux/amd64
offline_scope=app-update
config_revision=${config_revision}
archive=source-linux-amd64.tar
archive_size=${archive_size}
archive_sha256=${archive_sha256}
git_bundle=${bundle_name}
git_bundle_sha256=${bundle_sha256}
host_doctor=HOST-CHECK.sh
checkout_bootstrap=BOOTSTRAP.sh
host_os_contract=preprovisioned
host_os_id=none
host_os_version_id=none
host_capacity_profile=postgres-prod
host_min_cpu=8
host_recommended_cpu=16
host_min_memory_gb=32
host_recommended_memory_gb=48
host_min_free_disk_gb=192
host_recommended_free_disk_gb=384
data_bundle=none
gar_source_bundle=none
assurance=integrity-only
EOF
cat > "${stage_directory}/release-artifact.env" <<EOF
RELEASE_ARTIFACT_FORMAT=1
RELEASE_VERSION=v9.9.9
DOCKER_PLATFORM=linux/amd64
RELEASE_SOURCE_OID=${release_oid}
RELEASE_CONFIG_REVISION=${config_revision}
APP_IMAGE_ID=${image_id}
EOF
printf '%s\n' 'Offline release test guide.' > "${stage_directory}/RELEASE.md"
printf '%s\n' 'Offline deploy test guide.' > "${stage_directory}/DEPLOY.md"
cp "${project_root}/docker/release/install-offline-release.sh" \
    "${stage_directory}/INSTALL.sh"
cp "${project_root}/docker/release/offline-host-doctor.sh" \
    "${stage_directory}/HOST-CHECK.sh"
cp "${project_root}/docker/release/bootstrap-offline-checkout.sh" \
    "${stage_directory}/BOOTSTRAP.sh"
cp "${project_root}/docker/release/release-lib.sh" "${stage_directory}/release-lib.sh"
cp "${project_root}/docker/release/shell-runtime-lib.sh" \
    "${stage_directory}/shell-runtime-lib.sh"
cp "${project_root}/docker/release/release-state-lib.sh" \
    "${stage_directory}/release-state-lib.sh"

archive_name=release-geo-registry-v9.9.9-app-update-offline.tar
archive_path="${temporary_root}/${archive_name}"
tar -cf "${archive_path}" -C "${stage_directory}" \
    "${bundle_name}" source-linux-amd64.tar source-manifest.txt \
    release-artifact.env INSTALL.sh HOST-CHECK.sh BOOTSTRAP.sh release-lib.sh shell-runtime-lib.sh \
    release-state-lib.sh RELEASE.md DEPLOY.md
archive_sha=$(sha256sum "${archive_path}" | awk '{print $1}')
checksum_path="${archive_path}.sha256"
printf '%s  %s\n' "${archive_sha}" "${archive_name}" > "${checksum_path}"

bootstrap_directory="${temporary_root}/bootstrap"
mkdir -p "${bootstrap_directory}"
for bootstrap_member in INSTALL.sh HOST-CHECK.sh BOOTSTRAP.sh release-lib.sh shell-runtime-lib.sh \
    release-state-lib.sh; do
    tar -xOf "${archive_path}" "${bootstrap_member}" \
        > "${bootstrap_directory}/${bootstrap_member}"
done
chmod 0700 "${bootstrap_directory}/INSTALL.sh"
installer_path="${bootstrap_directory}/INSTALL.sh"

dry_run_output=$(
    OFFLINE_ARCHIVE_PATH="${archive_path}" \
    OFFLINE_CHECKSUM_PATH="${checksum_path}" \
    RELEASE_INSTALL_ROOT="${install_root}" \
    RELEASE_INSTALL_RESERVE_GB=0 \
    OFFLINE_INSTALL_DRY_RUN=1 \
        "${installer_path}"
)
printf '%s\n' "${dry_run_output}" | grep -Fq 'dry-run publishes no release directory'
printf '%s\n' "${dry_run_output}" | grep -Fq 'Transport assurance: integrity-only'
[ ! -e "${install_root}/v9.9.9" ]

legacy_root="${temporary_root}/legacy-v3"
legacy_stage="${legacy_root}/stage"
legacy_install_root="${legacy_root}/releases"
mkdir -p "${legacy_stage}" "${legacy_install_root}"
for legacy_member in "${bundle_name}" source-linux-amd64.tar \
    release-artifact.env INSTALL.sh release-lib.sh shell-runtime-lib.sh \
    release-state-lib.sh RELEASE.md DEPLOY.md; do
    cp "${stage_directory}/${legacy_member}" "${legacy_stage}/${legacy_member}"
done
grep -Ev '^(host_(doctor|os_contract|os_id|os_version_id|capacity_profile|min_cpu|recommended_cpu|min_memory_gb|recommended_memory_gb|min_free_disk_gb|recommended_free_disk_gb)|checkout_bootstrap)=' \
    "${stage_directory}/source-manifest.txt" \
    > "${legacy_stage}/source-manifest.txt"
legacy_archive="${legacy_root}/${archive_name}"
tar -cf "${legacy_archive}" -C "${legacy_stage}" \
    "${bundle_name}" source-linux-amd64.tar source-manifest.txt \
    release-artifact.env INSTALL.sh release-lib.sh shell-runtime-lib.sh \
    release-state-lib.sh RELEASE.md DEPLOY.md
legacy_sha=$(sha256sum "${legacy_archive}" | awk '{print $1}')
printf '%s  %s\n' "${legacy_sha}" "${archive_name}" > "${legacy_archive}.sha256"
legacy_output=$(
    OFFLINE_ARCHIVE_PATH="${legacy_archive}" \
    OFFLINE_CHECKSUM_PATH="${legacy_archive}.sha256" \
    RELEASE_INSTALL_ROOT="${legacy_install_root}" \
    RELEASE_INSTALL_RESERVE_GB=0 \
    OFFLINE_INSTALL_DRY_RUN=1 \
        "${installer_path}"
)
printf '%s\n' "${legacy_output}" | grep -Fq 'dry-run publishes no release directory'

signing_key="${temporary_root}/offline-signing-key"
allowed_signers_path="${temporary_root}/allowed-signers"
signer_identity=geo-registry-release
ssh-keygen -q -t ed25519 -N '' -C offline-release-test -f "${signing_key}"
printf '%s %s\n' "${signer_identity}" "$(cat "${signing_key}.pub")" \
    > "${allowed_signers_path}"
sign_output=$(
    OFFLINE_CHECKSUM_PATH="${checksum_path}" \
    OFFLINE_RELEASE_SIGNING_KEY="${signing_key}" \
    OFFLINE_RELEASE_SIGNER_IDENTITY="${signer_identity}" \
        "${project_root}/docker/release/sign-offline-release.sh"
)
signature_path="${checksum_path}.sig"
printf '%s\n' "${sign_output}" | grep -Fq 'Offline checksum signature created:'
[ -s "${signature_path}" ]
if resign_output=$(
    OFFLINE_CHECKSUM_PATH="${checksum_path}" \
    OFFLINE_SIGNING_KEY="${signing_key}" \
    OFFLINE_SIGNER_IDENTITY="${signer_identity}" \
        "${project_root}/docker/release/sign-offline-release.sh" 2>&1
); then
    echo 'Offline release install test failed: existing signature was overwritten.' >&2
    exit 1
fi
printf '%s\n' "${resign_output}" | grep -Fq 'signature already exists'

if signature_downgrade_output=$(
    OFFLINE_ARCHIVE_PATH="${archive_path}" \
    OFFLINE_CHECKSUM_PATH="${checksum_path}" \
    RELEASE_INSTALL_ROOT="${install_root}" \
    RELEASE_INSTALL_RESERVE_GB=0 \
    OFFLINE_INSTALL_DRY_RUN=1 \
        "${installer_path}" 2>&1
); then
    echo 'Offline release install test failed: signed media was treated as unsigned.' >&2
    exit 1
fi
printf '%s\n' "${signature_downgrade_output}" \
    | grep -Fq 'signature sidecar is present but trust parameters are not configured'

signed_dry_run_output=$(
    OFFLINE_ARCHIVE_PATH="${archive_path}" \
    OFFLINE_CHECKSUM_PATH="${checksum_path}" \
    OFFLINE_SIGNATURE_PATH="${signature_path}" \
    OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH="${allowed_signers_path}" \
    OFFLINE_RELEASE_SIGNER_IDENTITY="${signer_identity}" \
    OFFLINE_REQUIRE_SIGNATURE=1 \
    RELEASE_INSTALL_ROOT="${install_root}" \
    RELEASE_INSTALL_RESERVE_GB=0 \
    OFFLINE_INSTALL_DRY_RUN=1 \
        "${installer_path}"
)
printf '%s\n' "${signed_dry_run_output}" \
    | grep -Fq 'Transport assurance: publisher-authenticated'

legacy_trust_output=$(
    OFFLINE_ARCHIVE_PATH="${archive_path}" \
    OFFLINE_CHECKSUM_PATH="${checksum_path}" \
    OFFLINE_SIGNATURE_PATH="${signature_path}" \
    OFFLINE_ALLOWED_SIGNERS_PATH="${allowed_signers_path}" \
    OFFLINE_SIGNER_IDENTITY="${signer_identity}" \
    OFFLINE_REQUIRE_SIGNATURE=1 \
    RELEASE_INSTALL_ROOT="${install_root}" \
    RELEASE_INSTALL_RESERVE_GB=0 \
    OFFLINE_INSTALL_DRY_RUN=1 \
        "${installer_path}"
)
printf '%s\n' "${legacy_trust_output}" \
    | grep -Fq 'Transport assurance: publisher-authenticated'

wrong_signing_key="${temporary_root}/wrong-signing-key"
wrong_allowed_signers="${temporary_root}/wrong-allowed-signers"
ssh-keygen -q -t ed25519 -N '' -C wrong-offline-release-test \
    -f "${wrong_signing_key}"
printf '%s %s\n' "${signer_identity}" "$(cat "${wrong_signing_key}.pub")" \
    > "${wrong_allowed_signers}"
if wrong_signer_output=$(
    OFFLINE_ARCHIVE_PATH="${archive_path}" \
    OFFLINE_CHECKSUM_PATH="${checksum_path}" \
    OFFLINE_SIGNATURE_PATH="${signature_path}" \
    OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH="${wrong_allowed_signers}" \
    OFFLINE_RELEASE_SIGNER_IDENTITY="${signer_identity}" \
    OFFLINE_REQUIRE_SIGNATURE=1 \
    RELEASE_INSTALL_ROOT="${install_root}" \
    RELEASE_INSTALL_RESERVE_GB=0 \
    OFFLINE_INSTALL_DRY_RUN=1 \
        "${installer_path}" 2>&1
); then
    echo 'Offline release install test failed: untrusted signer was accepted.' >&2
    exit 1
fi
printf '%s\n' "${wrong_signer_output}" \
    | grep -Fq 'publisher signature verification failed'

bad_checksum_path="${temporary_root}/bad.sha256"
printf '%064d  %s\n' 0 "${archive_name}" > "${bad_checksum_path}"
if checksum_output=$(
    OFFLINE_ARCHIVE_PATH="${archive_path}" \
    OFFLINE_CHECKSUM_PATH="${bad_checksum_path}" \
    RELEASE_INSTALL_ROOT="${install_root}" \
    RELEASE_INSTALL_RESERVE_GB=0 \
    OFFLINE_INSTALL_DRY_RUN=1 \
        "${installer_path}" 2>&1
); then
    echo 'Offline release install test failed: invalid checksum was accepted.' >&2
    exit 1
fi
printf '%s\n' "${checksum_output}" | grep -Fq 'checksum does not match'

unexpected_root="${temporary_root}/unexpected"
unexpected_install_root="${temporary_root}/unexpected-releases"
mkdir -p "${unexpected_root}" "${unexpected_install_root}"
unexpected_archive="${unexpected_root}/${archive_name}"
cp "${archive_path}" "${unexpected_archive}"
printf '%s\n' unexpected > "${unexpected_root}/extra.txt"
tar -rf "${unexpected_archive}" -C "${unexpected_root}" extra.txt
unexpected_sha=$(sha256sum "${unexpected_archive}" | awk '{print $1}')
printf '%s  %s\n' "${unexpected_sha}" "${archive_name}" \
    > "${unexpected_archive}.sha256"
if unexpected_output=$(
    OFFLINE_ARCHIVE_PATH="${unexpected_archive}" \
    RELEASE_INSTALL_ROOT="${unexpected_install_root}" \
    RELEASE_INSTALL_RESERVE_GB=0 \
    OFFLINE_INSTALL_DRY_RUN=1 \
        "${installer_path}" 2>&1
); then
    echo 'Offline release install test failed: unexpected member was accepted.' >&2
    exit 1
fi
printf '%s\n' "${unexpected_output}" | grep -Fq 'unexpected member list'

install_output=$(
    OFFLINE_ARCHIVE_PATH="${archive_path}" \
    OFFLINE_CHECKSUM_PATH="${checksum_path}" \
    OFFLINE_SIGNATURE_PATH="${signature_path}" \
    OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH="${allowed_signers_path}" \
    OFFLINE_RELEASE_SIGNER_IDENTITY="${signer_identity}" \
    OFFLINE_REQUIRE_SIGNATURE=1 \
    RELEASE_INSTALL_ROOT="${install_root}" \
    RELEASE_INSTALL_RESERVE_GB=0 \
        "${installer_path}"
)
printf '%s\n' "${install_output}" | grep -Fq 'Offline release installed:'
printf '%s\n' "${install_output}" \
    | grep -Fq 'Transport assurance: publisher-authenticated'
cmp "${stage_directory}/source-manifest.txt" \
    "${install_root}/v9.9.9/source-manifest.txt"
cmp "${stage_directory}/${bundle_name}" \
    "${install_root}/v9.9.9/${bundle_name}"

if repeated_output=$(
    OFFLINE_ARCHIVE_PATH="${archive_path}" \
    OFFLINE_CHECKSUM_PATH="${checksum_path}" \
    OFFLINE_SIGNATURE_PATH="${signature_path}" \
    OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH="${allowed_signers_path}" \
    OFFLINE_RELEASE_SIGNER_IDENTITY="${signer_identity}" \
    OFFLINE_REQUIRE_SIGNATURE=1 \
    RELEASE_INSTALL_ROOT="${install_root}" \
    RELEASE_INSTALL_RESERVE_GB=0 \
        "${installer_path}" 2>&1
); then
    echo 'Offline release install test failed: existing release was overwritten.' >&2
    exit 1
fi
printf '%s\n' "${repeated_output}" | grep -Fq 'destination already exists'

echo 'Offline transport verification and atomic installation test passed.'
