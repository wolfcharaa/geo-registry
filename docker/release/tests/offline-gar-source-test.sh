#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
project_root=$(CDPATH='' cd -- "${script_dir}/../../.." && pwd)
temporary_root=$(mktemp -d)

cleanup() {
    rm -rf -- "${temporary_root}"
}
trap cleanup EXIT HUP INT TERM

release_directory="${temporary_root}/release"
gar_source_root="${temporary_root}/gar"
mkdir -p "${release_directory}" "${gar_source_root}"
printf '%s\n' '<OBJECT OBJECTID="1" />' > "${temporary_root}/AS_TEST.XML"
(
    cd "${temporary_root}"
    zip -q "${release_directory}/gar-full.zip" AS_TEST.XML
)
archive_sha256=$(sha256sum "${release_directory}/gar-full.zip" | awk '{print $1}')
archive_size=$(wc -c < "${release_directory}/gar-full.zip" | tr -d '[:space:]')

cat > "${release_directory}/gar-source-manifest.txt" <<EOF
gar_source_manifest_format=1
source_kind=gar-full-xml
version_id=123
release_date=2026-11-20
source_url=https://fias-file.nalog.ru/downloads/gar/full.zip
archive=gar-full.zip
archive_size=${archive_size}
archive_sha256=${archive_sha256}
acquired_at=2026-11-20T12:00:00Z
assurance=integrity-only
EOF
source_manifest_sha256=$(sha256sum "${release_directory}/gar-source-manifest.txt" | awk '{print $1}')
cat > "${release_directory}/source-manifest.txt" <<EOF
manifest_format=3
gar_source_bundle=gar-full-xml
gar_source_archive=gar-full.zip
gar_source_archive_size=${archive_size}
gar_source_archive_sha256=${archive_sha256}
gar_source_manifest=gar-source-manifest.txt
gar_source_manifest_sha256=${source_manifest_sha256}
gar_source_version_id=123
gar_source_release_date=2026-11-20
gar_source_url=https://fias-file.nalog.ru/downloads/gar/full.zip
gar_source_acquired_at=2026-11-20T12:00:00Z
EOF

dry_run_output=$(
    RELEASE_EXTRACT_DIR="${release_directory}" \
    GAR_SOURCE_ROOT="${gar_source_root}" \
    GAR_SOURCE_RESERVE_GB=0 \
    RELEASE_GAR_SOURCE_DRY_RUN=1 \
        "${project_root}/docker/release/extract-release-gar-source.sh"
)
printf '%s\n' "${dry_run_output}" | grep -Fq 'dry-run publishes no source directory'
[ ! -e "${gar_source_root}/version-123" ]

tampered_release="${temporary_root}/tampered-release"
cp -R "${release_directory}" "${tampered_release}"
printf '%s\n' tampered >> "${tampered_release}/gar-full.zip"
if tampered_output=$(
    RELEASE_EXTRACT_DIR="${tampered_release}" \
    GAR_SOURCE_ROOT="${gar_source_root}" \
    GAR_SOURCE_RESERVE_GB=0 \
        "${project_root}/docker/release/extract-release-gar-source.sh" 2>&1
); then
    echo 'Offline GAR source test failed: tampered archive was accepted.' >&2
    exit 1
fi
printf '%s\n' "${tampered_output}" | grep -Fq 'archive size does not match'
[ ! -e "${gar_source_root}/version-123" ]

extract_output=$(
    RELEASE_EXTRACT_DIR="${release_directory}" \
    GAR_SOURCE_ROOT="${gar_source_root}" \
    GAR_SOURCE_RESERVE_GB=0 \
        "${project_root}/docker/release/extract-release-gar-source.sh"
)
printf '%s\n' "${extract_output}" | grep -Fq 'Release GAR source extracted:'
cmp "${release_directory}/gar-full.zip" \
    "${gar_source_root}/version-123/gar-full.zip"
cmp "${release_directory}/gar-source-manifest.txt" \
    "${gar_source_root}/version-123/gar-source-manifest.txt"

if repeated_output=$(
    RELEASE_EXTRACT_DIR="${release_directory}" \
    GAR_SOURCE_ROOT="${gar_source_root}" \
    GAR_SOURCE_RESERVE_GB=0 \
        "${project_root}/docker/release/extract-release-gar-source.sh" 2>&1
); then
    echo 'Offline GAR source test failed: existing destination was overwritten.' >&2
    exit 1
fi
printf '%s\n' "${repeated_output}" | grep -Fq 'destination already exists'

echo 'Offline GAR source verification and extraction test passed.'
