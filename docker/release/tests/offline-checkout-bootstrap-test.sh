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
release_root="${temporary_root}/releases"
release_directory="${release_root}/v9.9.9"
checkout_parent="${temporary_root}/apps"
checkout_path="${checkout_parent}/geo-registry"
mkdir -p "${source_repository}" "${release_directory}" "${checkout_parent}"

git -C "${source_repository}" init --quiet --initial-branch=main
git -C "${source_repository}" config user.name 'Release Test'
git -C "${source_repository}" config user.email 'release-test@example.invalid'
printf '%s\n' '# Offline checkout fixture' > "${source_repository}/README.md"
git -C "${source_repository}" add README.md
git -C "${source_repository}" commit --quiet -m 'test release'
git -C "${source_repository}" tag -a v9.9.9 -m 'Release v9.9.9'
release_oid=$(git -C "${source_repository}" rev-parse HEAD)

bundle_name=release-geo-registry-v9.9.9.bundle
bundle_path="${release_directory}/${bundle_name}"
git -C "${source_repository}" bundle create "${bundle_path}" \
    refs/heads/main refs/tags/v9.9.9
bundle_sha256=$(sha256sum "${bundle_path}" | awk '{print $1}')

archive_name=source-linux-amd64.tar
archive_path="${release_directory}/${archive_name}"
printf '%s\n' 'fake Docker image archive' > "${archive_path}"
archive_size=$(wc -c < "${archive_path}" | tr -d '[:space:]')
archive_sha256=$(sha256sum "${archive_path}" | awk '{print $1}')
config_revision=sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
image_id=sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd

cat > "${release_directory}/source-manifest.txt" <<EOF
manifest_format=3
release_version=v9.9.9
release_tag=v9.9.9
git_commit=${release_oid}
config_revision=${config_revision}
platform=linux/amd64
offline_scope=new-host-core
archive=${archive_name}
archive_size=${archive_size}
archive_sha256=${archive_sha256}
git_bundle=${bundle_name}
git_bundle_sha256=${bundle_sha256}
checkout_bootstrap=BOOTSTRAP.sh
EOF
cat > "${release_directory}/release-artifact.env" <<EOF
RELEASE_ARTIFACT_FORMAT=1
RELEASE_VERSION=v9.9.9
DOCKER_PLATFORM=linux/amd64
RELEASE_SOURCE_OID=${release_oid}
RELEASE_CONFIG_REVISION=${config_revision}
APP_IMAGE_ID=${image_id}
EOF

bootstrap_script="${project_root}/docker/release/bootstrap-offline-checkout.sh"
dry_run_output=$(
    RELEASE_EXTRACT_DIR="${release_directory}" \
    RELEASE_CHECKOUT_PATH="${checkout_path}" \
    OFFLINE_CHECKOUT_RESERVE_GB=0 \
    OFFLINE_CHECKOUT_DRY_RUN=1 \
        "${bootstrap_script}"
)
printf '%s\n' "${dry_run_output}" \
    | grep -Fq 'Offline checkout verified; dry-run creates no checkout.'
printf '%s\n' "${dry_run_output}" \
    | grep -Fq 'Image archive transport plan: hardlink'
[ ! -e "${checkout_path}" ]

bootstrap_output=$(
    RELEASE_EXTRACT_DIR="${release_directory}" \
    RELEASE_CHECKOUT_PATH="${checkout_path}" \
    OFFLINE_CHECKOUT_RESERVE_GB=0 \
        "${bootstrap_script}"
)
printf '%s\n' "${bootstrap_output}" | grep -Fq 'Offline checkout created:'
printf '%s\n' "${bootstrap_output}" | grep -Fq 'Image archive transport: hardlink'
[ "$(git -C "${checkout_path}" rev-parse HEAD)" = "${release_oid}" ]
[ "$(git -C "${checkout_path}" cat-file -t refs/tags/v9.9.9)" = tag ]
artifact_directory="${checkout_path}/docker/data/release/v9.9.9"
cmp "${archive_path}" "${artifact_directory}/${archive_name}"
cmp "${release_directory}/source-manifest.txt" \
    "${artifact_directory}/source-manifest.txt"
cmp "${release_directory}/release-artifact.env" \
    "${artifact_directory}/release-artifact.env"

if repeated_output=$(
    RELEASE_EXTRACT_DIR="${release_directory}" \
    RELEASE_CHECKOUT_PATH="${checkout_path}" \
    OFFLINE_CHECKOUT_RESERVE_GB=0 \
        "${bootstrap_script}" 2>&1
); then
    echo 'Offline checkout bootstrap test failed: existing checkout was overwritten.' >&2
    exit 1
fi
printf '%s\n' "${repeated_output}" | grep -Fq 'checkout destination already exists'

dangling_checkout="${checkout_parent}/dangling"
ln -s "${checkout_parent}/missing" "${dangling_checkout}"
if dangling_output=$(
    RELEASE_EXTRACT_DIR="${release_directory}" \
    RELEASE_CHECKOUT_PATH="${dangling_checkout}" \
    OFFLINE_CHECKOUT_RESERVE_GB=0 \
    OFFLINE_CHECKOUT_DRY_RUN=1 \
        "${bootstrap_script}" 2>&1
); then
    echo 'Offline checkout bootstrap test failed: dangling target was accepted.' >&2
    exit 1
fi
printf '%s\n' "${dangling_output}" | grep -Fq 'checkout destination already exists'

tampered_root="${temporary_root}/tampered"
tampered_release="${tampered_root}/v9.9.9"
tampered_checkout="${checkout_parent}/tampered"
mkdir -p "${tampered_release}"
cp "${release_directory}/source-manifest.txt" \
    "${release_directory}/release-artifact.env" \
    "${archive_path}" "${bundle_path}" "${tampered_release}/"
printf '%s\n' tampered >> "${tampered_release}/${bundle_name}"
if tampered_output=$(
    RELEASE_EXTRACT_DIR="${tampered_release}" \
    RELEASE_CHECKOUT_PATH="${tampered_checkout}" \
    OFFLINE_CHECKOUT_RESERVE_GB=0 \
    OFFLINE_CHECKOUT_DRY_RUN=1 \
        "${bootstrap_script}" 2>&1
); then
    echo 'Offline checkout bootstrap test failed: tampered bundle was accepted.' >&2
    exit 1
fi
printf '%s\n' "${tampered_output}" | grep -Fq 'Git bundle checksum does not match'
[ ! -e "${tampered_checkout}" ]

echo 'Offline atomic checkout bootstrap contract test passed.'
