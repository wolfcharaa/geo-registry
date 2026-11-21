#!/bin/sh
set -eu
umask 077

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
project_root=$(CDPATH='' cd -- "${script_dir}/../.." && pwd)

# shellcheck disable=SC1091
. "${script_dir}/release-lib.sh"

for command_name in awk basename cp df find grep id mkdir mktemp mv \
    realpath rm sha256sum sort split ssh-keygen tr wc; do
    release_require_command "${command_name}"
done

if [ "$(id -u)" -eq 0 ] || [ -n "${SUDO_USER:-}" ]; then
    release_fail 'run as the release user, without sudo'
fi

archive_path=${OFFLINE_ARCHIVE_PATH:-}
checksum_path=${OFFLINE_CHECKSUM_PATH:-${archive_path}.sha256}
signature_path=${OFFLINE_SIGNATURE_PATH:-}
media_root=${OFFLINE_MEDIA_ROOT:-}
chunk_size=${OFFLINE_MEDIA_CHUNK_SIZE_BYTES:-2000000000}
reserve_gb=${OFFLINE_MEDIA_RESERVE_GB:-1}
require_signature=${OFFLINE_MEDIA_REQUIRE_SIGNATURE:-0}
media_signing_key_input=${OFFLINE_MEDIA_SIGNING_KEY:-}
media_signer_identity=${OFFLINE_MEDIA_SIGNER_IDENTITY:-}
release_signer_identity=${OFFLINE_RELEASE_SIGNER_IDENTITY:-}
release_allowed_signers_path=${OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH:-}

case "${archive_path}" in
    /*) ;;
    *) release_fail 'OFFLINE_ARCHIVE_PATH must be an absolute path' ;;
esac
case "${checksum_path}" in
    /*) ;;
    *) release_fail 'OFFLINE_CHECKSUM_PATH must be an absolute path' ;;
esac
case "${media_root}" in
    /) release_fail 'OFFLINE_MEDIA_ROOT must not be the filesystem root' ;;
    /*) ;;
    *) release_fail 'OFFLINE_MEDIA_ROOT must be an absolute path' ;;
esac
case "${require_signature}" in
    0|1) ;;
    *) release_fail 'OFFLINE_MEDIA_REQUIRE_SIGNATURE must be 0 or 1' ;;
esac
case "${media_signing_key_input}" in
    /*) ;;
    *) release_fail 'OFFLINE_MEDIA_SIGNING_KEY must be an absolute path' ;;
esac
case "${media_signer_identity}" in
    ''|*[!0-9A-Za-z._@+-]*)
        release_fail 'OFFLINE_MEDIA_SIGNER_IDENTITY must use a safe non-empty principal'
        ;;
esac
release_validate_size "${chunk_size}"
release_validate_size "${reserve_gb}"
[ "${chunk_size}" -gt 0 ] || release_fail 'OFFLINE_MEDIA_CHUNK_SIZE_BYTES must be positive'
[ "${chunk_size}" -le 4000000000 ] \
    || release_fail 'OFFLINE_MEDIA_CHUNK_SIZE_BYTES must not exceed 4000000000'
release_require_file "${archive_path}"
release_require_file "${checksum_path}"
[ -d "${media_root}" ] || release_fail "offline media root not found: ${media_root}"
[ -w "${media_root}" ] || release_fail "offline media root is not writable: ${media_root}"
[ ! -L "${media_root}" ] || release_fail 'offline media root must not be a symbolic link'
release_require_file "${media_signing_key_input}"
media_signing_key=$(realpath "${media_signing_key_input}")
case "${media_signing_key}" in
    "${project_root}"/*)
        release_fail 'offline media signing key must be stored outside the Git checkout'
        ;;
esac
for tooling_path in assemble-offline-media.sh release-lib.sh \
    shell-runtime-lib.sh release-state-lib.sh
do
    release_require_file "${script_dir}/${tooling_path}"
done
release_require_file "${project_root}/docs/deployment/offline-release.md"

archive_name=$(basename "${archive_path}")
case "${archive_name}" in
    *.tar) ;;
    *) release_fail 'offline archive must use a safe .tar basename' ;;
esac
case "${archive_name}" in
    ''|*/*|*[!0-9A-Za-z._-]*) release_fail 'offline archive must use a safe .tar basename' ;;
esac
[ "$(wc -l < "${checksum_path}" | tr -d '[:space:]')" = 1 ] \
    || release_fail 'offline checksum sidecar must contain exactly one line'
[ "$(awk 'NR == 1 {print NF}' "${checksum_path}")" = 2 ] \
    || release_fail 'offline checksum sidecar must contain checksum and archive name'
archive_sha256=$(awk 'NR == 1 {print $1}' "${checksum_path}")
release_validate_sha256 "${archive_sha256}"
[ "$(awk 'NR == 1 {print $2}' "${checksum_path}")" = "${archive_name}" ] \
    || release_fail 'offline checksum sidecar names a different archive'
[ "$(release_sha256 "${archive_path}")" = "${archive_sha256}" ] \
    || release_fail 'offline archive checksum does not match sidecar'
archive_size=$(release_file_size "${archive_path}")

if [ -z "${signature_path}" ] && [ -e "${checksum_path}.sig" ]; then
    signature_path="${checksum_path}.sig"
fi
if [ -n "${signature_path}" ]; then
    case "${signature_path}" in
        /*) ;;
        *) release_fail 'OFFLINE_SIGNATURE_PATH must be an absolute path' ;;
    esac
    release_require_file "${signature_path}"
    [ -s "${signature_path}" ] || release_fail 'offline signature sidecar is empty'
    case "${release_signer_identity}" in
        ''|*[!0-9A-Za-z._@+-]*)
            release_fail 'OFFLINE_RELEASE_SIGNER_IDENTITY must use a safe non-empty principal for a signed outer release'
            ;;
    esac
    [ "${release_signer_identity}" != "${media_signer_identity}" ] \
        || release_fail 'offline release and media signer identities must be distinct'
    case "${release_allowed_signers_path}" in
        /*) ;;
        *) release_fail 'OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH must be an absolute path for a signed outer release' ;;
    esac
    release_require_file "${release_allowed_signers_path}"
    ssh-keygen -Y verify -f "${release_allowed_signers_path}" \
        -I "${release_signer_identity}" -n geo-registry-offline-release \
        -s "${signature_path}" < "${checksum_path}" >/dev/null 2>&1 \
        || release_fail 'offline checksum publisher signature verification failed before media construction'
elif [ "${require_signature}" = 1 ]; then
    release_fail 'offline signature sidecar is required but absent'
elif [ -n "${release_signer_identity}" ] || [ -n "${release_allowed_signers_path}" ]; then
    release_fail 'offline release trust inputs must be empty when the outer release is unsigned'
fi

output_name="${archive_name%.tar}-media"
output_directory="${media_root}/${output_name}"
if [ -e "${output_directory}" ] || [ -L "${output_directory}" ]; then
    release_fail "offline media destination already exists: ${output_directory}"
fi
available_kb=$(df -Pk "${media_root}" | awk 'END {print $4}')
release_validate_size "${available_kb}"
available_bytes=$((available_kb * 1024))
required_bytes=$((archive_size + reserve_gb * 1024 * 1024 * 1024))
[ "${available_bytes}" -ge "${required_bytes}" ] \
    || release_fail "offline media filesystem needs archive bytes plus ${reserve_gb} GiB reserve"

staging_directory=$(mktemp -d "${media_root}/.geo-registry-media.XXXXXX")
manifest_temporary="${staging_directory}/.media-manifest.tmp"
cleanup() {
    case "${staging_directory}" in
        "${media_root}"/.geo-registry-media.*) rm -rf -- "${staging_directory}" ;;
    esac
}
trap cleanup EXIT HUP INT TERM

split -b "${chunk_size}" -d -a 4 "${archive_path}" \
    "${staging_directory}/${archive_name}.part-"
set -- "${staging_directory}/${archive_name}.part-"*
if [ "$#" -eq 0 ] || [ ! -f "$1" ]; then
    release_fail 'offline archive split produced no chunks'
fi
[ "$#" -le 9999 ] || release_fail 'offline archive split exceeds supported chunk count'
chunk_count=$#

cp "${checksum_path}" "${staging_directory}/${archive_name}.sha256"
signature_name=none
if [ -n "${signature_path}" ]; then
    signature_name="${archive_name}.sha256.sig"
    cp "${signature_path}" "${staging_directory}/${signature_name}"
fi
cp "${script_dir}/assemble-offline-media.sh" "${staging_directory}/ASSEMBLE.sh"
cp "${script_dir}/release-lib.sh" "${staging_directory}/release-lib.sh"
cp "${script_dir}/shell-runtime-lib.sh" "${staging_directory}/shell-runtime-lib.sh"
cp "${script_dir}/release-state-lib.sh" "${staging_directory}/release-state-lib.sh"
cp "${project_root}/docs/deployment/offline-release.md" \
    "${staging_directory}/MEDIA.md"

tooling_checksums_name=media-tooling.sha256
(
    cd "${staging_directory}"
    sha256sum ASSEMBLE.sh release-lib.sh shell-runtime-lib.sh \
        release-state-lib.sh MEDIA.md > "${tooling_checksums_name}"
)
tooling_checksums_sha256=$(release_sha256 \
    "${staging_directory}/${tooling_checksums_name}")
checksum_sha256=$(release_sha256 "${staging_directory}/${archive_name}.sha256")
signature_sha256=none
if [ -n "${signature_path}" ]; then
    signature_sha256=$(release_sha256 "${staging_directory}/${signature_name}")
fi

{
    printf '%s\n' 'media_manifest_format=2'
    printf 'archive=%s\n' "${archive_name}"
    printf 'archive_size=%s\n' "${archive_size}"
    printf 'archive_sha256=%s\n' "${archive_sha256}"
    printf 'checksum=%s.sha256\n' "${archive_name}"
    printf 'checksum_sha256=%s\n' "${checksum_sha256}"
    printf 'signature=%s\n' "${signature_name}"
    printf 'signature_sha256=%s\n' "${signature_sha256}"
    printf '%s\n' 'media_signature=media-manifest.txt.sig'
    printf 'media_signer_identity=%s\n' "${media_signer_identity}"
    if [ -n "${signature_path}" ]; then
        printf 'release_signer_identity=%s\n' "${release_signer_identity}"
    else
        printf '%s\n' 'release_signer_identity=none'
    fi
    printf 'tooling_checksums=%s\n' "${tooling_checksums_name}"
    printf 'tooling_checksums_sha256=%s\n' "${tooling_checksums_sha256}"
    printf 'chunk_size=%s\n' "${chunk_size}"
    printf 'chunk_count=%s\n' "${chunk_count}"
    chunk_index=0
    for chunk_path in "$@"; do
        chunk_suffix=$(printf '%04d' "${chunk_index}")
        chunk_name=$(basename "${chunk_path}")
        printf 'chunk_%s_name=%s\n' "${chunk_suffix}" "${chunk_name}"
        printf 'chunk_%s_size=%s\n' "${chunk_suffix}" \
            "$(release_file_size "${chunk_path}")"
        printf 'chunk_%s_sha256=%s\n' "${chunk_suffix}" \
            "$(release_sha256 "${chunk_path}")"
        chunk_index=$((chunk_index + 1))
    done
    printf '%s\n' 'assurance=publisher-authenticated-media'
} > "${manifest_temporary}"
mv "${manifest_temporary}" "${staging_directory}/media-manifest.txt"
ssh-keygen -q -Y sign -f "${media_signing_key}" \
    -n geo-registry-offline-media \
    "${staging_directory}/media-manifest.txt" >/dev/null
release_require_file "${staging_directory}/media-manifest.txt.sig"
ssh-keygen -Y check-novalidate -n geo-registry-offline-media \
    -s "${staging_directory}/media-manifest.txt.sig" \
    < "${staging_directory}/media-manifest.txt" >/dev/null 2>&1 \
    || release_fail 'created offline media signature failed cryptographic verification'

mv "${staging_directory}" "${output_directory}"
staging_directory=
trap - EXIT HUP INT TERM

echo "Offline removable-media directory created: ${output_directory}"
echo "Archive: ${archive_name} (${archive_size} bytes, ${chunk_count} chunks)"
echo "Chunk size limit: ${chunk_size} bytes"
echo "Outer signature: ${signature_name}"
echo 'Media signature: media-manifest.txt.sig'
echo "Media signer identity: ${media_signer_identity}"
echo "Release signer identity: ${release_signer_identity:-none}"
echo 'Media signature namespace: geo-registry-offline-media'
echo 'Unmount or eject the filesystem through the operating system before removing it.'
