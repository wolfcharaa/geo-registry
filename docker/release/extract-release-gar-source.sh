#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)

# shellcheck disable=SC1091
. "${script_dir}/release-lib.sh"

for command_name in awk chmod cp df grep id mkdir mktemp mv rm unzip; do
    release_require_command "${command_name}"
done

if [ "$(id -u)" -eq 0 ] || [ -n "${SUDO_USER:-}" ]; then
    release_fail "run as the deployment user, without sudo"
fi

release_directory=${RELEASE_EXTRACT_DIR:-}
gar_source_root=${GAR_SOURCE_ROOT:-}
dry_run=${RELEASE_GAR_SOURCE_DRY_RUN:-0}
gar_source_reserve_gb=${GAR_SOURCE_RESERVE_GB:-1}
case "${dry_run}" in
    0|1) ;;
    *) release_fail "RELEASE_GAR_SOURCE_DRY_RUN must be 0 or 1" ;;
esac
release_validate_size "${gar_source_reserve_gb}"
case "${release_directory}" in
    /*) ;;
    *) release_fail "RELEASE_EXTRACT_DIR must be an absolute path" ;;
esac
case "${gar_source_root}" in
    /) release_fail "GAR_SOURCE_ROOT must not be the filesystem root" ;;
    /*) ;;
    *) release_fail "GAR_SOURCE_ROOT must be an absolute path" ;;
esac
[ -d "${release_directory}" ] \
    || release_fail "RELEASE_EXTRACT_DIR is not a directory: ${release_directory}"
[ -d "${gar_source_root}" ] \
    || release_fail "GAR_SOURCE_ROOT is not a directory: ${gar_source_root}"
[ -w "${gar_source_root}" ] \
    || release_fail "GAR_SOURCE_ROOT is not writable: ${gar_source_root}"

manifest_path="${release_directory}/source-manifest.txt"
release_require_file "${manifest_path}"
[ "$(release_manifest_value gar_source_bundle "${manifest_path}" || true)" = gar-full-xml ] \
    || release_fail "release does not contain a full XML GAR source bundle"

gar_archive_name=$(release_manifest_value gar_source_archive "${manifest_path}" || true)
[ "${gar_archive_name}" = gar-full.zip ] \
    || release_fail "release GAR source archive name is invalid"
gar_manifest_name=$(release_manifest_value gar_source_manifest "${manifest_path}" || true)
[ "${gar_manifest_name}" = gar-source-manifest.txt ] \
    || release_fail "release GAR source manifest name is invalid"
gar_archive_path="${release_directory}/${gar_archive_name}"
gar_manifest_path="${release_directory}/${gar_manifest_name}"
release_require_file "${gar_archive_path}"
release_require_file "${gar_manifest_path}"

expected_archive_size=$(release_manifest_value gar_source_archive_size "${manifest_path}" || true)
release_validate_size "${expected_archive_size}"
[ "$(release_file_size "${gar_archive_path}")" = "${expected_archive_size}" ] \
    || release_fail "release GAR source archive size does not match"
expected_archive_sha256=$(release_manifest_value gar_source_archive_sha256 "${manifest_path}" || true)
release_validate_sha256 "${expected_archive_sha256}"
[ "$(release_sha256 "${gar_archive_path}")" = "${expected_archive_sha256}" ] \
    || release_fail "release GAR source archive checksum does not match"
expected_manifest_sha256=$(release_manifest_value gar_source_manifest_sha256 "${manifest_path}" || true)
release_validate_sha256 "${expected_manifest_sha256}"
[ "$(release_sha256 "${gar_manifest_path}")" = "${expected_manifest_sha256}" ] \
    || release_fail "release GAR source manifest checksum does not match"

[ "$(release_manifest_value gar_source_manifest_format "${gar_manifest_path}" || true)" = 1 ] \
    || release_fail "unsupported GAR source manifest format"
[ "$(release_manifest_value source_kind "${gar_manifest_path}" || true)" = gar-full-xml ] \
    || release_fail "GAR source manifest does not describe a full XML archive"
[ "$(release_manifest_value archive "${gar_manifest_path}" || true)" = "${gar_archive_name}" ] \
    || release_fail "GAR source manifest archive name does not match"
[ "$(release_manifest_value archive_size "${gar_manifest_path}" || true)" = "${expected_archive_size}" ] \
    || release_fail "GAR source manifest archive size does not match"
[ "$(release_manifest_value archive_sha256 "${gar_manifest_path}" || true)" = "${expected_archive_sha256}" ] \
    || release_fail "GAR source manifest archive checksum does not match"
[ "$(release_manifest_value assurance "${gar_manifest_path}" || true)" = integrity-only ] \
    || release_fail "GAR source manifest assurance must be integrity-only"

gar_version_id=$(release_manifest_value version_id "${gar_manifest_path}" || true)
[ "${gar_version_id}" = "$(release_manifest_value gar_source_version_id "${manifest_path}" || true)" ] \
    || release_fail "GAR source version identity does not match the release manifest"
case "${gar_version_id}" in
    ''|0|*[!0-9]*) release_fail "GAR source version ID must be a positive integer" ;;
    *) ;;
esac
gar_release_date=$(release_manifest_value release_date "${gar_manifest_path}" || true)
[ "${gar_release_date}" = "$(release_manifest_value gar_source_release_date "${manifest_path}" || true)" ] \
    || release_fail "GAR source release date does not match the release manifest"
printf '%s\n' "${gar_release_date}" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' \
    || release_fail "GAR source release date must use YYYY-MM-DD"
gar_source_url=$(release_manifest_value source_url "${gar_manifest_path}" || true)
[ "${gar_source_url}" = "$(release_manifest_value gar_source_url "${manifest_path}" || true)" ] \
    || release_fail "GAR source URL does not match the release manifest"
printf '%s\n' "${gar_source_url}" | grep -Eq '^https://[^[:space:]]+$' \
    || release_fail "GAR source URL must be explicit HTTPS"
gar_acquired_at=$(release_manifest_value acquired_at "${gar_manifest_path}" || true)
[ "${gar_acquired_at}" = "$(release_manifest_value gar_source_acquired_at "${manifest_path}" || true)" ] \
    || release_fail "GAR source acquisition time does not match the release manifest"
printf '%s\n' "${gar_acquired_at}" \
    | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' \
    || release_fail "GAR source acquisition time must use UTC YYYY-MM-DDTHH:MM:SSZ"
unzip -tq "${gar_archive_path}" >/dev/null \
    || release_fail "release GAR source archive failed ZIP integrity verification"
unzip -Z1 "${gar_archive_path}" | awk '
    /(^|\/)\.\.(\/|$)|^\/|\\/ { unsafe = 1 }
    {
        name = $0
        sub(/^.*\//, "", name)
        if (name ~ /^AS_.*\.(XML|xml)$/) {
            gar_xml = 1
        }
    }
    END { exit unsafe || !gar_xml }
' || release_fail "release GAR source ZIP has unsafe paths or no GAR XML members"

available_gar_kb=$(df -Pk "${gar_source_root}" | awk 'END {print $4}')
release_validate_size "${available_gar_kb}"
available_gar_bytes=$((available_gar_kb * 1024))
reserve_gar_bytes=$((gar_source_reserve_gb * 1024 * 1024 * 1024))
required_gar_bytes=$((expected_archive_size + reserve_gar_bytes))
[ "${available_gar_bytes}" -ge "${required_gar_bytes}" ] \
    || release_fail "GAR_SOURCE_ROOT needs archive bytes plus ${gar_source_reserve_gb} GiB reserve"

final_directory="${gar_source_root}/version-${gar_version_id}"
[ ! -e "${final_directory}" ] \
    || release_fail "GAR source destination already exists: ${final_directory}"
if [ "${dry_run}" = 1 ]; then
    echo "Release GAR source bundle verified; dry-run publishes no source directory."
    exit 0
fi

staging_directory=$(mktemp -d "${gar_source_root}/.geo-registry-gar-source.XXXXXX")
cleanup() {
    case "${staging_directory}" in
        "${gar_source_root}"/.geo-registry-gar-source.*) rm -rf -- "${staging_directory}" ;;
    esac
}
trap cleanup EXIT HUP INT TERM
chmod 0700 "${staging_directory}"
cp "${gar_archive_path}" "${staging_directory}/${gar_archive_name}"
cp "${gar_manifest_path}" "${staging_directory}/${gar_manifest_name}"
[ "$(release_sha256 "${staging_directory}/${gar_archive_name}")" = "${expected_archive_sha256}" ] \
    || release_fail "copied GAR source archive checksum does not match"
[ "$(release_sha256 "${staging_directory}/${gar_manifest_name}")" = "${expected_manifest_sha256}" ] \
    || release_fail "copied GAR source manifest checksum does not match"
mv "${staging_directory}" "${final_directory}"
trap - EXIT HUP INT TERM

echo "Release GAR source extracted: ${final_directory}"
echo "GAR source SHA-256: ${expected_archive_sha256}"
echo "GAR source filesystem free bytes before copy: ${available_gar_bytes}"
