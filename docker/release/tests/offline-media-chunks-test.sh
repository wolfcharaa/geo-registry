#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
project_root=$(CDPATH='' cd -- "${script_dir}/../../.." && pwd)
temporary_root=$(mktemp -d)

cleanup() {
    rm -rf -- "${temporary_root}"
}
trap cleanup EXIT HUP INT TERM

source_root="${temporary_root}/source"
media_root="${temporary_root}/media"
assembly_root="${temporary_root}/assembly"
mkdir -p "${source_root}" "${media_root}" "${assembly_root}"

archive_name=release-geo-registry-v9.9.9-new-host-core-offline.tar
archive_path="${source_root}/${archive_name}"
printf '%s\n' '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ' \
    > "${archive_path}"
archive_sha256=$(sha256sum "${archive_path}" | awk '{print $1}')
checksum_path="${archive_path}.sha256"
printf '%s  %s\n' "${archive_sha256}" "${archive_name}" > "${checksum_path}"

signing_key="${temporary_root}/signing-key"
allowed_signers="${temporary_root}/allowed-signers"
signer_identity=geo-registry-release
ssh-keygen -q -t ed25519 -N '' -C offline-media-test -f "${signing_key}"
printf '%s %s\n' "${signer_identity}" "$(cat "${signing_key}.pub")" \
    > "${allowed_signers}"
OFFLINE_CHECKSUM_PATH="${checksum_path}" \
OFFLINE_SIGNING_KEY="${signing_key}" \
OFFLINE_SIGNER_IDENTITY="${signer_identity}" \
    "${project_root}/docker/release/sign-offline-release.sh" >/dev/null

unsigned_media_root="${temporary_root}/unsigned-media"
mkdir -p "${unsigned_media_root}"
if unsigned_media_output=$(
    OFFLINE_ARCHIVE_PATH="${archive_path}" \
    OFFLINE_CHECKSUM_PATH="${checksum_path}" \
    OFFLINE_SIGNATURE_PATH="${checksum_path}.sig" \
    OFFLINE_MEDIA_ROOT="${unsigned_media_root}" \
    OFFLINE_MEDIA_CHUNK_SIZE_BYTES=10 \
    OFFLINE_MEDIA_RESERVE_GB=0 \
    OFFLINE_MEDIA_REQUIRE_SIGNATURE=1 \
        "${project_root}/docker/release/build-offline-media.sh" 2>&1
); then
    echo 'Offline media chunks test failed: unsigned media tooling was created.' >&2
    exit 1
fi
printf '%s\n' "${unsigned_media_output}" \
    | grep -Fq 'OFFLINE_MEDIA_SIGNING_KEY must be an absolute path'

build_output=$(
    OFFLINE_ARCHIVE_PATH="${archive_path}" \
    OFFLINE_CHECKSUM_PATH="${checksum_path}" \
    OFFLINE_SIGNATURE_PATH="${checksum_path}.sig" \
    OFFLINE_MEDIA_ROOT="${media_root}" \
    OFFLINE_MEDIA_CHUNK_SIZE_BYTES=10 \
    OFFLINE_MEDIA_RESERVE_GB=0 \
    OFFLINE_MEDIA_REQUIRE_SIGNATURE=1 \
    OFFLINE_MEDIA_SIGNING_KEY="${signing_key}" \
    OFFLINE_MEDIA_SIGNER_IDENTITY="${signer_identity}" \
        "${project_root}/docker/release/build-offline-media.sh"
)
printf '%s\n' "${build_output}" \
    | grep -Fq 'Offline removable-media directory created:'

media_directory="${media_root}/${archive_name%.tar}-media"
[ -f "${media_directory}/media-manifest.txt" ]
[ -f "${media_directory}/media-manifest.txt.sig" ]
[ -f "${media_directory}/media-tooling.sha256" ]
[ -f "${media_directory}/MEDIA.md" ]
[ -f "${media_directory}/ASSEMBLE.sh" ]
[ ! -f "${media_directory}/${archive_name}" ]
[ "$(find "${media_directory}" -maxdepth 1 -type f \
    -name "${archive_name}.part-*" | wc -l | tr -d '[:space:]')" -gt 1 ]
grep -Fq 'media_manifest_format=1' "${media_directory}/media-manifest.txt"
grep -Fq "archive_sha256=${archive_sha256}" \
    "${media_directory}/media-manifest.txt"
grep -Fq "signature=${archive_name}.sha256.sig" \
    "${media_directory}/media-manifest.txt"
grep -Fq 'assurance=publisher-authenticated-media' \
    "${media_directory}/media-manifest.txt"

ssh-keygen -Y verify -f "${allowed_signers}" \
    -I "${signer_identity}" -n geo-registry-offline-media \
    -s "${media_directory}/media-manifest.txt.sig" \
    < "${media_directory}/media-manifest.txt" >/dev/null 2>&1
tooling_checksums_sha256=$(awk -F= \
    '$1 == "tooling_checksums_sha256" {print $2}' \
    "${media_directory}/media-manifest.txt")
[ "$(sha256sum "${media_directory}/media-tooling.sha256" | awk '{print $1}')" = \
    "${tooling_checksums_sha256}" ]
(
    cd "${media_directory}"
    sha256sum --check media-tooling.sha256 >/dev/null
)

dry_run_output=$(
    OFFLINE_MEDIA_DIR="${media_directory}" \
    OFFLINE_ASSEMBLY_ROOT="${assembly_root}" \
    OFFLINE_ASSEMBLY_RESERVE_GB=0 \
    OFFLINE_ASSEMBLY_DRY_RUN=1 \
    OFFLINE_REQUIRE_SIGNATURE=1 \
    OFFLINE_ALLOWED_SIGNERS_PATH="${allowed_signers}" \
    OFFLINE_SIGNER_IDENTITY="${signer_identity}" \
        sh "${media_directory}/ASSEMBLE.sh"
)
printf '%s\n' "${dry_run_output}" \
    | grep -Fq 'Offline media verified; dry-run assembles no archive.'
printf '%s\n' "${dry_run_output}" \
    | grep -Fq 'Transport assurance: publisher-authenticated'

if downgrade_output=$(
    OFFLINE_MEDIA_DIR="${media_directory}" \
    OFFLINE_ASSEMBLY_ROOT="${assembly_root}" \
    OFFLINE_ASSEMBLY_RESERVE_GB=0 \
    OFFLINE_ASSEMBLY_DRY_RUN=1 \
        sh "${media_directory}/ASSEMBLE.sh" 2>&1
); then
    echo 'Offline media chunks test failed: signed media was accepted without trust.' >&2
    exit 1
fi
printf '%s\n' "${downgrade_output}" \
    | grep -Fq 'OFFLINE_ALLOWED_SIGNERS_PATH must be an absolute path'

tampered_manifest_media="${temporary_root}/tampered-manifest-media"
tampered_manifest_assembly="${temporary_root}/tampered-manifest-assembly"
cp -R "${media_directory}" "${tampered_manifest_media}"
mkdir -p "${tampered_manifest_assembly}"
printf '%s\n' tampered >> "${tampered_manifest_media}/media-manifest.txt"
if tampered_manifest_output=$(
    OFFLINE_MEDIA_DIR="${tampered_manifest_media}" \
    OFFLINE_ASSEMBLY_ROOT="${tampered_manifest_assembly}" \
    OFFLINE_ASSEMBLY_RESERVE_GB=0 \
    OFFLINE_ASSEMBLY_DRY_RUN=1 \
    OFFLINE_REQUIRE_SIGNATURE=1 \
    OFFLINE_ALLOWED_SIGNERS_PATH="${allowed_signers}" \
    OFFLINE_SIGNER_IDENTITY="${signer_identity}" \
        sh "${tampered_manifest_media}/ASSEMBLE.sh" 2>&1
); then
    echo 'Offline media chunks test failed: tampered media manifest was accepted.' >&2
    exit 1
fi
printf '%s\n' "${tampered_manifest_output}" \
    | grep -Fq 'media manifest publisher signature verification failed'

assembly_output=$(
    OFFLINE_MEDIA_DIR="${media_directory}" \
    OFFLINE_ASSEMBLY_ROOT="${assembly_root}" \
    OFFLINE_ASSEMBLY_RESERVE_GB=0 \
    OFFLINE_REQUIRE_SIGNATURE=1 \
    OFFLINE_ALLOWED_SIGNERS_PATH="${allowed_signers}" \
    OFFLINE_SIGNER_IDENTITY="${signer_identity}" \
        sh "${media_directory}/ASSEMBLE.sh"
)
printf '%s\n' "${assembly_output}" | grep -Fq 'Offline archive assembled:'
assembled_directory="${assembly_root}/${archive_name%.tar}"
cmp "${archive_path}" "${assembled_directory}/${archive_name}"
cmp "${checksum_path}" "${assembled_directory}/${archive_name}.sha256"
cmp "${checksum_path}.sig" "${assembled_directory}/${archive_name}.sha256.sig"

if repeated_output=$(
    OFFLINE_MEDIA_DIR="${media_directory}" \
    OFFLINE_ASSEMBLY_ROOT="${assembly_root}" \
    OFFLINE_ASSEMBLY_RESERVE_GB=0 \
    OFFLINE_REQUIRE_SIGNATURE=1 \
    OFFLINE_ALLOWED_SIGNERS_PATH="${allowed_signers}" \
    OFFLINE_SIGNER_IDENTITY="${signer_identity}" \
        sh "${media_directory}/ASSEMBLE.sh" 2>&1
); then
    echo 'Offline media chunks test failed: existing assembly was overwritten.' >&2
    exit 1
fi
printf '%s\n' "${repeated_output}" | grep -Fq 'assembly destination already exists'

tampered_media="${temporary_root}/tampered-media"
tampered_assembly="${temporary_root}/tampered-assembly"
cp -R "${media_directory}" "${tampered_media}"
mkdir -p "${tampered_assembly}"
first_chunk=$(find "${tampered_media}" -maxdepth 1 -type f \
    -name "${archive_name}.part-*" | sort | sed -n '1p')
printf '%s\n' tampered >> "${first_chunk}"
if tampered_output=$(
    OFFLINE_MEDIA_DIR="${tampered_media}" \
    OFFLINE_ASSEMBLY_ROOT="${tampered_assembly}" \
    OFFLINE_ASSEMBLY_RESERVE_GB=0 \
    OFFLINE_ASSEMBLY_DRY_RUN=1 \
    OFFLINE_REQUIRE_SIGNATURE=1 \
    OFFLINE_ALLOWED_SIGNERS_PATH="${allowed_signers}" \
    OFFLINE_SIGNER_IDENTITY="${signer_identity}" \
        sh "${tampered_media}/ASSEMBLE.sh" 2>&1
); then
    echo 'Offline media chunks test failed: tampered chunk was accepted.' >&2
    exit 1
fi
printf '%s\n' "${tampered_output}" | grep -Fq 'chunk 0000 size does not match'

tampered_tooling_media="${temporary_root}/tampered-tooling-media"
tampered_tooling_assembly="${temporary_root}/tampered-tooling-assembly"
cp -R "${media_directory}" "${tampered_tooling_media}"
mkdir -p "${tampered_tooling_assembly}"
printf '%s\n' tampered >> "${tampered_tooling_media}/MEDIA.md"
if tampered_tooling_output=$(
    OFFLINE_MEDIA_DIR="${tampered_tooling_media}" \
    OFFLINE_ASSEMBLY_ROOT="${tampered_tooling_assembly}" \
    OFFLINE_ASSEMBLY_RESERVE_GB=0 \
    OFFLINE_ASSEMBLY_DRY_RUN=1 \
    OFFLINE_REQUIRE_SIGNATURE=1 \
    OFFLINE_ALLOWED_SIGNERS_PATH="${allowed_signers}" \
    OFFLINE_SIGNER_IDENTITY="${signer_identity}" \
        sh "${tampered_tooling_media}/ASSEMBLE.sh" 2>&1
); then
    echo 'Offline media chunks test failed: tampered tooling was accepted.' >&2
    exit 1
fi
printf '%s\n' "${tampered_tooling_output}" \
    | grep -Fq 'tooling checksum verification failed'

unexpected_media="${temporary_root}/unexpected-media"
unexpected_assembly="${temporary_root}/unexpected-assembly"
cp -R "${media_directory}" "${unexpected_media}"
mkdir -p "${unexpected_assembly}"
printf '%s\n' unexpected > "${unexpected_media}/extra.txt"
if unexpected_output=$(
    OFFLINE_MEDIA_DIR="${unexpected_media}" \
    OFFLINE_ASSEMBLY_ROOT="${unexpected_assembly}" \
    OFFLINE_ASSEMBLY_RESERVE_GB=0 \
    OFFLINE_ASSEMBLY_DRY_RUN=1 \
    OFFLINE_REQUIRE_SIGNATURE=1 \
    OFFLINE_ALLOWED_SIGNERS_PATH="${allowed_signers}" \
    OFFLINE_SIGNER_IDENTITY="${signer_identity}" \
        sh "${unexpected_media}/ASSEMBLE.sh" 2>&1
); then
    echo 'Offline media chunks test failed: unexpected media file was accepted.' >&2
    exit 1
fi
printf '%s\n' "${unexpected_output}" | grep -Fq 'unexpected regular-file list'

echo 'Offline removable-media chunk and atomic assembly contract test passed.'
