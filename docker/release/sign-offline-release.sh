#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
project_root=$(CDPATH='' cd -- "${script_dir}/../.." && pwd)

# shellcheck disable=SC1091
. "${script_dir}/release-lib.sh"

for command_name in awk basename cp id mktemp mv realpath rm ssh-keygen tr wc; do
    release_require_command "${command_name}"
done

if [ "$(id -u)" -eq 0 ] || [ -n "${SUDO_USER:-}" ]; then
    release_fail "run as the release user, without sudo"
fi

checksum_path=${OFFLINE_CHECKSUM_PATH:-}
legacy_signing_key_input=${OFFLINE_SIGNING_KEY:-}
legacy_signer_identity=${OFFLINE_SIGNER_IDENTITY:-}
signing_key_input=${OFFLINE_RELEASE_SIGNING_KEY:-${legacy_signing_key_input}}
signer_identity=${OFFLINE_RELEASE_SIGNER_IDENTITY:-${legacy_signer_identity}}
[ -z "${OFFLINE_RELEASE_SIGNING_KEY:-}" ] \
    || [ -z "${legacy_signing_key_input}" ] \
    || [ "${OFFLINE_RELEASE_SIGNING_KEY}" = "${legacy_signing_key_input}" ] \
    || release_fail 'conflicting offline release signing keys were provided'
[ -z "${OFFLINE_RELEASE_SIGNER_IDENTITY:-}" ] \
    || [ -z "${legacy_signer_identity}" ] \
    || [ "${OFFLINE_RELEASE_SIGNER_IDENTITY}" = "${legacy_signer_identity}" ] \
    || release_fail 'conflicting offline release signer identities were provided'
case "${checksum_path}" in
    /*) ;;
    *) release_fail "OFFLINE_CHECKSUM_PATH must be an absolute path" ;;
esac
case "${signing_key_input}" in
    /*) ;;
    *) release_fail "OFFLINE_RELEASE_SIGNING_KEY must be an absolute path" ;;
esac
case "${signer_identity}" in
    ''|*[!0-9A-Za-z._@+-]*)
        release_fail "OFFLINE_RELEASE_SIGNER_IDENTITY must use a safe non-empty principal"
        ;;
esac
release_require_file "${checksum_path}"
release_require_file "${signing_key_input}"
signing_key=$(realpath "${signing_key_input}")
case "${signing_key}" in
    "${project_root}"/*)
        release_fail "offline signing key must be stored outside the Git checkout"
        ;;
esac

[ "$(wc -l < "${checksum_path}" | tr -d '[:space:]')" = 1 ] \
    || release_fail "offline checksum sidecar must contain exactly one line"
[ "$(awk 'NR == 1 {print NF}' "${checksum_path}")" = 2 ] \
    || release_fail "offline checksum sidecar must contain checksum and archive name"
expected_sha256=$(awk 'NR == 1 {print $1}' "${checksum_path}")
archive_name=$(awk 'NR == 1 {print $2}' "${checksum_path}")
release_validate_sha256 "${expected_sha256}"
[ "${archive_name}" = "$(basename "${archive_name}")" ] \
    || release_fail "offline checksum sidecar archive name must be flat"
archive_path="${checksum_path%/*}/${archive_name}"
release_require_file "${archive_path}"
[ "$(release_sha256 "${archive_path}")" = "${expected_sha256}" ] \
    || release_fail "offline transport archive checksum does not match before signing"

signature_path="${checksum_path}.sig"
[ ! -e "${signature_path}" ] \
    || release_fail "offline signature already exists: ${signature_path}"
signature_stage=$(mktemp -d "${checksum_path%/*}/.offline-signature.XXXXXX")
cleanup() {
    case "${signature_stage}" in
        "${checksum_path%/*}"/.offline-signature.*) rm -rf -- "${signature_stage}" ;;
    esac
}
trap cleanup EXIT HUP INT TERM
staged_checksum="${signature_stage}/$(basename "${checksum_path}")"
cp "${checksum_path}" "${staged_checksum}"
ssh-keygen -q -Y sign -f "${signing_key}" -n geo-registry-offline-release \
    "${staged_checksum}" >/dev/null
release_require_file "${staged_checksum}.sig"
ssh-keygen -Y check-novalidate -n geo-registry-offline-release \
    -s "${staged_checksum}.sig" < "${staged_checksum}" >/dev/null 2>&1 \
    || release_fail "created offline signature failed cryptographic verification"
mv "${staged_checksum}.sig" "${signature_path}"
trap - EXIT HUP INT TERM
rm -rf -- "${signature_stage}"

echo "Offline checksum signature created: ${signature_path}"
echo "Signer identity: ${signer_identity}"
echo "Namespace: geo-registry-offline-release"
