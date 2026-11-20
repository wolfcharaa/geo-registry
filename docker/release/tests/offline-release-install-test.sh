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
cp "${project_root}/docker/release/release-lib.sh" "${stage_directory}/release-lib.sh"
cp "${project_root}/docker/release/shell-runtime-lib.sh" \
    "${stage_directory}/shell-runtime-lib.sh"
cp "${project_root}/docker/release/release-state-lib.sh" \
    "${stage_directory}/release-state-lib.sh"

archive_name=release-geo-registry-v9.9.9-app-update-offline.tar
archive_path="${temporary_root}/${archive_name}"
tar -cf "${archive_path}" -C "${stage_directory}" \
    "${bundle_name}" source-linux-amd64.tar source-manifest.txt \
    release-artifact.env INSTALL.sh release-lib.sh shell-runtime-lib.sh \
    release-state-lib.sh RELEASE.md DEPLOY.md
archive_sha=$(sha256sum "${archive_path}" | awk '{print $1}')
checksum_path="${archive_path}.sha256"
printf '%s  %s\n' "${archive_sha}" "${archive_name}" > "${checksum_path}"

bootstrap_directory="${temporary_root}/bootstrap"
mkdir -p "${bootstrap_directory}"
for bootstrap_member in INSTALL.sh release-lib.sh shell-runtime-lib.sh \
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
[ ! -e "${install_root}/v9.9.9" ]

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
    RELEASE_INSTALL_ROOT="${install_root}" \
    RELEASE_INSTALL_RESERVE_GB=0 \
        "${installer_path}"
)
printf '%s\n' "${install_output}" | grep -Fq 'Offline release installed:'
cmp "${stage_directory}/source-manifest.txt" \
    "${install_root}/v9.9.9/source-manifest.txt"
cmp "${stage_directory}/${bundle_name}" \
    "${install_root}/v9.9.9/${bundle_name}"

if repeated_output=$(
    OFFLINE_ARCHIVE_PATH="${archive_path}" \
    OFFLINE_CHECKSUM_PATH="${checksum_path}" \
    RELEASE_INSTALL_ROOT="${install_root}" \
    RELEASE_INSTALL_RESERVE_GB=0 \
        "${installer_path}" 2>&1
); then
    echo 'Offline release install test failed: existing release was overwritten.' >&2
    exit 1
fi
printf '%s\n' "${repeated_output}" | grep -Fq 'destination already exists'

echo 'Offline transport verification and atomic installation test passed.'
