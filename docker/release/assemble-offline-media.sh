#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)

# shellcheck disable=SC1091
. "${script_dir}/release-lib.sh"

for command_name in awk basename cat chmod cmp cp df find flock grep id mkdir \
    mktemp mv rm sha256sum sort ssh-keygen tr wc; do
    release_require_command "${command_name}"
done

media_require_regular_file() {
    release_require_file "$1"
    [ ! -L "$1" ] || release_fail "offline media file must not be a symbolic link: $1"
}

if [ "$(id -u)" -eq 0 ] || [ -n "${SUDO_USER:-}" ]; then
    release_fail 'run as the deployment user, without sudo'
fi

media_directory=${OFFLINE_MEDIA_DIR:-${script_dir}}
assembly_root=${OFFLINE_ASSEMBLY_ROOT:-}
dry_run=${OFFLINE_ASSEMBLY_DRY_RUN:-0}
reserve_gb=${OFFLINE_ASSEMBLY_RESERVE_GB:-1}
require_signature=${OFFLINE_REQUIRE_SIGNATURE:-0}

case "${dry_run}" in
    0|1) ;;
    *) release_fail 'OFFLINE_ASSEMBLY_DRY_RUN must be 0 or 1' ;;
esac
case "${require_signature}" in
    0|1) ;;
    *) release_fail 'OFFLINE_REQUIRE_SIGNATURE must be 0 or 1' ;;
esac
release_validate_size "${reserve_gb}"
case "${media_directory}" in
    /) release_fail 'OFFLINE_MEDIA_DIR must not be the filesystem root' ;;
    /*) ;;
    *) release_fail 'OFFLINE_MEDIA_DIR must be an absolute path' ;;
esac
case "${assembly_root}" in
    /) release_fail 'OFFLINE_ASSEMBLY_ROOT must not be the filesystem root' ;;
    /*) ;;
    *) release_fail 'OFFLINE_ASSEMBLY_ROOT must be an absolute path' ;;
esac
[ -d "${media_directory}" ] \
    || release_fail "offline media directory not found: ${media_directory}"
[ ! -L "${media_directory}" ] \
    || release_fail 'offline media directory must not be a symbolic link'
resolved_media_directory=$(CDPATH='' cd -- "${media_directory}" && pwd -P)
[ "${resolved_media_directory}" = "${script_dir}" ] \
    || release_fail 'ASSEMBLE.sh must be executed from the verified offline media directory'
media_directory=${resolved_media_directory}
[ -d "${assembly_root}" ] \
    || release_fail "offline assembly root not found: ${assembly_root}"
[ -w "${assembly_root}" ] \
    || release_fail "offline assembly root is not writable: ${assembly_root}"

manifest_path="${media_directory}/media-manifest.txt"
media_signature_path="${media_directory}/media-manifest.txt.sig"
media_require_regular_file "${manifest_path}"
media_require_regular_file "${media_signature_path}"
media_allowed_signers_path=${OFFLINE_MEDIA_ALLOWED_SIGNERS_PATH:-}
media_signer_identity=${OFFLINE_MEDIA_SIGNER_IDENTITY:-}
case "${media_allowed_signers_path}" in
    /*) ;;
    *) release_fail 'OFFLINE_MEDIA_ALLOWED_SIGNERS_PATH must be an absolute path' ;;
esac
case "${media_signer_identity}" in
    ''|*[!0-9A-Za-z._@+-]*)
        release_fail 'OFFLINE_MEDIA_SIGNER_IDENTITY must use a safe non-empty principal'
        ;;
esac
release_require_file "${media_allowed_signers_path}"
ssh-keygen -Y verify -f "${media_allowed_signers_path}" \
    -I "${media_signer_identity}" -n geo-registry-offline-media \
    -s "${media_signature_path}" < "${manifest_path}" >/dev/null 2>&1 \
    || release_fail 'offline media manifest publisher signature verification failed'
[ "$(release_manifest_value media_manifest_format "${manifest_path}" || true)" = 2 ] \
    || release_fail 'unsupported offline media manifest format'
[ "$(release_manifest_value assurance "${manifest_path}" || true)" = \
    publisher-authenticated-media ] \
    || release_fail 'offline media manifest has an unsupported assurance contract'
[ "$(release_manifest_value media_signature "${manifest_path}" || true)" = \
    media-manifest.txt.sig ] \
    || release_fail 'offline media manifest signature name is invalid'
[ "$(release_manifest_value media_signer_identity "${manifest_path}" || true)" = \
    "${media_signer_identity}" ] \
    || release_fail 'offline media signer identity does not match trusted principal'

tooling_checksums_name=$(release_manifest_value tooling_checksums \
    "${manifest_path}" || true)
[ "${tooling_checksums_name}" = media-tooling.sha256 ] \
    || release_fail 'offline media tooling checksum name is invalid'
tooling_checksums_path="${media_directory}/${tooling_checksums_name}"
media_require_regular_file "${tooling_checksums_path}"
tooling_checksums_sha256=$(release_manifest_value tooling_checksums_sha256 \
    "${manifest_path}" || true)
release_validate_sha256 "${tooling_checksums_sha256}"
[ "$(release_sha256 "${tooling_checksums_path}")" = \
    "${tooling_checksums_sha256}" ] \
    || release_fail 'offline media tooling checksum file does not match signed manifest'
for tooling_name in ASSEMBLE.sh release-lib.sh shell-runtime-lib.sh \
    release-state-lib.sh MEDIA.md
do
    media_require_regular_file "${media_directory}/${tooling_name}"
done
(
    cd "${media_directory}"
    sha256sum --check "${tooling_checksums_name}" >/dev/null 2>&1
) || release_fail 'offline media tooling checksum verification failed'

archive_name=$(release_manifest_value archive "${manifest_path}" || true)
case "${archive_name}" in
    *.tar) ;;
    *) release_fail 'offline media archive must be a safe .tar basename' ;;
esac
case "${archive_name}" in
    ''|*/*|*[!0-9A-Za-z._-]*)
        release_fail 'offline media archive must be a safe .tar basename'
        ;;
esac
archive_size=$(release_manifest_value archive_size "${manifest_path}" || true)
release_validate_size "${archive_size}"
archive_sha256=$(release_manifest_value archive_sha256 "${manifest_path}" || true)
release_validate_sha256 "${archive_sha256}"
checksum_name=$(release_manifest_value checksum "${manifest_path}" || true)
[ "${checksum_name}" = "${archive_name}.sha256" ] \
    || release_fail 'offline media checksum name does not match archive'
checksum_path="${media_directory}/${checksum_name}"
media_require_regular_file "${checksum_path}"
checksum_sha256=$(release_manifest_value checksum_sha256 "${manifest_path}" || true)
release_validate_sha256 "${checksum_sha256}"
[ "$(release_sha256 "${checksum_path}")" = "${checksum_sha256}" ] \
    || release_fail 'offline checksum sidecar does not match signed media manifest'
[ "$(wc -l < "${checksum_path}" | tr -d '[:space:]')" = 1 ] \
    || release_fail 'offline checksum sidecar must contain exactly one line'
[ "$(awk 'NR == 1 {print NF}' "${checksum_path}")" = 2 ] \
    || release_fail 'offline checksum sidecar must contain checksum and archive name'
[ "$(awk 'NR == 1 {print $1}' "${checksum_path}")" = "${archive_sha256}" ] \
    || release_fail 'offline media manifest and checksum disagree on archive SHA-256'
[ "$(awk 'NR == 1 {print $2}' "${checksum_path}")" = "${archive_name}" ] \
    || release_fail 'offline checksum sidecar names a different archive'

signature_name=$(release_manifest_value signature "${manifest_path}" || true)
signature_sha256=$(release_manifest_value signature_sha256 \
    "${manifest_path}" || true)
case "${signature_name}" in
    none)
        [ "${signature_sha256}" = none ] \
            || release_fail 'unsigned outer archive has an invalid signature checksum'
        signature_path=
        ;;
    "${checksum_name}.sig")
        release_validate_sha256 "${signature_sha256}"
        signature_path="${media_directory}/${signature_name}"
        media_require_regular_file "${signature_path}"
        [ "$(release_sha256 "${signature_path}")" = "${signature_sha256}" ] \
            || release_fail 'offline outer signature does not match signed media manifest'
        ;;
    *) release_fail 'offline media signature name is invalid' ;;
esac
transport_assurance=media-publisher-authenticated
if [ -n "${signature_path}" ]; then
    release_allowed_signers_path=${OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH:-}
    release_signer_identity=${OFFLINE_RELEASE_SIGNER_IDENTITY:-}
    case "${release_allowed_signers_path}" in
        /*) ;;
        *) release_fail 'OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH must be an absolute path' ;;
    esac
    case "${release_signer_identity}" in
        ''|*[!0-9A-Za-z._@+-]*)
            release_fail 'OFFLINE_RELEASE_SIGNER_IDENTITY must use a safe non-empty principal'
            ;;
    esac
    [ "${release_allowed_signers_path}" != "${media_allowed_signers_path}" ] \
        || release_fail 'offline release and media trust files must be distinct'
    [ "${release_signer_identity}" != "${media_signer_identity}" ] \
        || release_fail 'offline release and media signer identities must be distinct'
    release_require_file "${release_allowed_signers_path}"
    [ "$(release_manifest_value release_signer_identity "${manifest_path}" || true)" = \
        "${release_signer_identity}" ] \
        || release_fail 'offline release signer identity does not match signed media manifest'
    ssh-keygen -Y verify -f "${release_allowed_signers_path}" \
        -I "${release_signer_identity}" -n geo-registry-offline-release \
        -s "${signature_path}" < "${checksum_path}" >/dev/null 2>&1 \
        || release_fail 'offline checksum publisher signature verification failed'
    transport_assurance=publisher-authenticated
elif [ "${require_signature}" = 1 ]; then
    release_fail 'offline publisher signature is required but absent from media'
elif [ "$(release_manifest_value release_signer_identity "${manifest_path}" || true)" != none ]; then
    release_fail 'unsigned outer release has an invalid signer identity'
fi

chunk_size=$(release_manifest_value chunk_size "${manifest_path}" || true)
chunk_count=$(release_manifest_value chunk_count "${manifest_path}" || true)
release_validate_size "${chunk_size}"
release_validate_size "${chunk_count}"
[ "${chunk_size}" -gt 0 ] || release_fail 'offline media chunk size must be positive'
[ "${chunk_count}" -gt 0 ] || release_fail 'offline media chunk count must be positive'
[ "${chunk_count}" -le 9999 ] || release_fail 'offline media chunk count exceeds supported suffix range'

expected_members=$(mktemp)
actual_members=$(mktemp)
staging_directory=
cleanup() {
    rm -f -- "${expected_members}" "${actual_members}"
    if [ -n "${staging_directory}" ]; then
        case "${staging_directory}" in
            "${assembly_root}"/.geo-registry-assembly.*)
                rm -rf -- "${staging_directory}"
                ;;
        esac
    fi
}
trap cleanup EXIT HUP INT TERM

printf '%s\n' media-manifest.txt media-manifest.txt.sig \
    media-tooling.sha256 MEDIA.md ASSEMBLE.sh release-lib.sh \
    shell-runtime-lib.sh release-state-lib.sh "${checksum_name}" \
    > "${expected_members}"
if [ -n "${signature_path}" ]; then
    printf '%s\n' "${signature_name}" >> "${expected_members}"
fi

total_chunk_size=0
chunk_index=0
set --
while [ "${chunk_index}" -lt "${chunk_count}" ]; do
    chunk_suffix=$(printf '%04d' "${chunk_index}")
    chunk_name=$(release_manifest_value "chunk_${chunk_suffix}_name" \
        "${manifest_path}" || true)
    expected_chunk_name="${archive_name}.part-${chunk_suffix}"
    [ "${chunk_name}" = "${expected_chunk_name}" ] \
        || release_fail "offline media chunk ${chunk_suffix} has an invalid name"
    chunk_path="${media_directory}/${chunk_name}"
    media_require_regular_file "${chunk_path}"
    chunk_expected_size=$(release_manifest_value "chunk_${chunk_suffix}_size" \
        "${manifest_path}" || true)
    release_validate_size "${chunk_expected_size}"
    [ "$(release_file_size "${chunk_path}")" = "${chunk_expected_size}" ] \
        || release_fail "offline media chunk ${chunk_suffix} size does not match"
    chunk_expected_sha256=$(release_manifest_value \
        "chunk_${chunk_suffix}_sha256" "${manifest_path}" || true)
    release_validate_sha256 "${chunk_expected_sha256}"
    [ "$(release_sha256 "${chunk_path}")" = "${chunk_expected_sha256}" ] \
        || release_fail "offline media chunk ${chunk_suffix} checksum does not match"
    total_chunk_size=$((total_chunk_size + chunk_expected_size))
    printf '%s\n' "${chunk_name}" >> "${expected_members}"
    set -- "$@" "${chunk_path}"
    chunk_index=$((chunk_index + 1))
done
[ "${total_chunk_size}" -eq "${archive_size}" ] \
    || release_fail 'offline media chunk sizes do not equal archive size'
streamed_archive_sha256=$(
    for streamed_chunk_path in "$@"; do
        cat "${streamed_chunk_path}"
    done | sha256sum | awk '{print $1}'
)
[ "${streamed_archive_sha256}" = "${archive_sha256}" ] \
    || release_fail 'offline media chunk sequence does not reconstruct archive SHA-256'

find "${media_directory}" -mindepth 1 -maxdepth 1 -printf '%f\n' \
    | sort > "${actual_members}"
sort -o "${expected_members}" "${expected_members}"
cmp "${expected_members}" "${actual_members}" >/dev/null \
    || release_fail 'offline media directory contains an unexpected regular-file list'

final_directory="${assembly_root}/${archive_name%.tar}"
if [ -e "${final_directory}" ] || [ -L "${final_directory}" ]; then
    release_fail "offline assembly destination already exists: ${final_directory}"
fi
available_kb=$(df -Pk "${assembly_root}" | awk 'END {print $4}')
release_validate_size "${available_kb}"
available_bytes=$((available_kb * 1024))
required_bytes=$((archive_size + reserve_gb * 1024 * 1024 * 1024))
[ "${available_bytes}" -ge "${required_bytes}" ] \
    || release_fail "offline assembly filesystem needs archive bytes plus ${reserve_gb} GiB reserve"

if [ "${dry_run}" = 1 ]; then
    echo 'Offline media verified; dry-run assembles no archive.'
    echo "Archive: ${archive_name} (${archive_size} bytes, ${chunk_count} chunks)"
    echo "Transport assurance: ${transport_assurance}"
    echo "Assembly destination: ${final_directory}"
    exit 0
fi

release_acquire_output_lock \
    "${assembly_root}/.offline-assembly-${archive_sha256}.lock" \
    assemble-offline-media "${archive_sha256}" "${chunk_count}"
if [ -e "${final_directory}" ] || [ -L "${final_directory}" ]; then
    release_fail "offline assembly destination already exists: ${final_directory}"
fi

staging_directory=$(mktemp -d "${assembly_root}/.geo-registry-assembly.XXXXXX")
chmod 0700 "${staging_directory}"
assembled_archive="${staging_directory}/${archive_name}"
: > "${assembled_archive}"
chunk_index=0
while [ "${chunk_index}" -lt "${chunk_count}" ]; do
    chunk_suffix=$(printf '%04d' "${chunk_index}")
    cat "${media_directory}/${archive_name}.part-${chunk_suffix}" \
        >> "${assembled_archive}"
    chunk_index=$((chunk_index + 1))
done
[ "$(release_file_size "${assembled_archive}")" = "${archive_size}" ] \
    || release_fail 'assembled offline archive size does not match media manifest'
[ "$(release_sha256 "${assembled_archive}")" = "${archive_sha256}" ] \
    || release_fail 'assembled offline archive checksum does not match media manifest'
cp "${checksum_path}" "${staging_directory}/${checksum_name}"
if [ -n "${signature_path}" ]; then
    cp "${signature_path}" "${staging_directory}/${signature_name}"
fi

mv "${staging_directory}" "${final_directory}"
staging_directory=

echo "Offline archive assembled: ${final_directory}/${archive_name}"
echo "Checksum: ${final_directory}/${checksum_name}"
if [ -n "${signature_path}" ]; then
    echo "Signature: ${final_directory}/${signature_name}"
fi
echo "Transport assurance: ${transport_assurance}"
