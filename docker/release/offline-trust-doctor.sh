#!/bin/sh
set -eu

trust_fail() {
    echo "Offline trust error: $*" >&2
    exit 1
}

for command_name in awk cmp comm find id mktemp realpath rm sort ssh-keygen stat tr wc; do
    command -v "${command_name}" >/dev/null 2>&1 \
        || trust_fail "required command is missing: ${command_name}"
done

if [ "$(id -u)" -eq 0 ] || [ -n "${SUDO_USER:-}" ]; then
    trust_fail 'run as the deployment user, without sudo'
fi

allowed_signers_path=${OFFLINE_ALLOWED_SIGNERS_PATH:-}
signer_identity=${OFFLINE_SIGNER_IDENTITY:-}
expected_fingerprints=${OFFLINE_EXPECTED_SIGNER_FINGERPRINTS:-}
forbidden_fingerprints=${OFFLINE_FORBIDDEN_SIGNER_FINGERPRINTS:-}
expected_owner_uid=${OFFLINE_TRUST_EXPECTED_OWNER_UID:-0}

case "${allowed_signers_path}" in
    /*) ;;
    *) trust_fail 'OFFLINE_ALLOWED_SIGNERS_PATH must be an absolute path' ;;
esac
case "${allowed_signers_path}" in
    *[!0-9A-Za-z_./-]*)
        trust_fail 'OFFLINE_ALLOWED_SIGNERS_PATH must use a safe canonical path'
        ;;
esac
case "${signer_identity}" in
    ''|*[!0-9A-Za-z._@+-]*)
        trust_fail 'OFFLINE_SIGNER_IDENTITY must use a safe non-empty principal'
        ;;
esac
case "${expected_owner_uid}" in
    ''|*[!0-9]*)
        trust_fail 'OFFLINE_TRUST_EXPECTED_OWNER_UID must be a numeric UID'
        ;;
esac
case "${expected_fingerprints}" in
    *'
'*|*''*)
        trust_fail 'OFFLINE_EXPECTED_SIGNER_FINGERPRINTS must stay on one line'
        ;;
esac
case "${forbidden_fingerprints}" in
    *'
'*|*''*)
        trust_fail 'OFFLINE_FORBIDDEN_SIGNER_FINGERPRINTS must stay on one line'
        ;;
esac

[ -f "${allowed_signers_path}" ] \
    || trust_fail "allowed signers file not found: ${allowed_signers_path}"
[ ! -L "${allowed_signers_path}" ] \
    || trust_fail 'allowed signers file must not be a symbolic link'
[ -r "${allowed_signers_path}" ] \
    || trust_fail 'allowed signers file is not readable by the deployment user'
resolved_allowed_signers_path=$(realpath "${allowed_signers_path}")
[ "${resolved_allowed_signers_path}" = "${allowed_signers_path}" ] \
    || trust_fail 'allowed signers path must be canonical and contain no symbolic links'

allowed_signers_directory=${allowed_signers_path%/*}
[ -n "${allowed_signers_directory}" ] || allowed_signers_directory=/
[ -d "${allowed_signers_directory}" ] \
    || trust_fail "allowed signers directory not found: ${allowed_signers_directory}"

file_owner_uid=$(stat -c '%u' "${allowed_signers_path}")
directory_owner_uid=$(stat -c '%u' "${allowed_signers_directory}")
[ "${file_owner_uid}" = "${expected_owner_uid}" ] \
    || trust_fail "allowed signers file owner UID does not match the approved owner"
[ "${directory_owner_uid}" = "${expected_owner_uid}" ] \
    || trust_fail "allowed signers directory owner UID does not match the approved owner"
[ -z "$(find "${allowed_signers_path}" -maxdepth 0 -perm /022 -print -quit)" ] \
    || trust_fail 'allowed signers file must not be writable by group or others'
[ -z "$(find "${allowed_signers_directory}" -maxdepth 0 -perm /022 -print -quit)" ] \
    || trust_fail 'allowed signers directory must not be writable by group or others'
if [ "$(id -u)" != "${expected_owner_uid}" ]; then
    [ ! -w "${allowed_signers_path}" ] \
        || trust_fail 'allowed signers file is writable by the deployment user'
    [ ! -w "${allowed_signers_directory}" ] \
        || trust_fail 'allowed signers directory is writable by the deployment user'
fi

temporary_directory=$(mktemp -d)
cleanup() {
    rm -rf -- "${temporary_directory}"
}
trap cleanup EXIT HUP INT TERM

expected_unsorted="${temporary_directory}/expected-unsorted"
expected_sorted="${temporary_directory}/expected-sorted"
allowed_keys="${temporary_directory}/allowed-keys"
public_key="${temporary_directory}/public-key"
actual_unsorted="${temporary_directory}/actual-unsorted"
actual_sorted="${temporary_directory}/actual-sorted"
forbidden_unsorted="${temporary_directory}/forbidden-unsorted"
forbidden_sorted="${temporary_directory}/forbidden-sorted"
forbidden_overlap="${temporary_directory}/forbidden-overlap"

if ! printf '%s\n' "${expected_fingerprints}" | awk -F, '
    NF < 1 || NF > 2 { exit 1 }
    {
        for (position = 1; position <= NF; position++) {
            fingerprint = $position
            if (length(fingerprint) != 50 \
                || substr(fingerprint, 1, 7) != "SHA256:" \
                || substr(fingerprint, 8) !~ /^[0-9A-Za-z+\/]+$/ \
                || seen[fingerprint]++) {
                exit 1
            }
            print fingerprint
        }
    }
' >"${expected_unsorted}"; then
    trust_fail 'OFFLINE_EXPECTED_SIGNER_FINGERPRINTS must contain one or two unique SHA256 fingerprints separated by a comma'
fi
sort "${expected_unsorted}" >"${expected_sorted}"

if ! awk -v principal="${signer_identity}" '
    /^[[:space:]]*$/ || /^[[:space:]]*#/ { next }
    {
        if (NF < 3 \
            || $1 != principal \
            || $2 != "ssh-ed25519" \
            || $3 !~ /^[0-9A-Za-z+\/=]+$/) {
            exit 1
        }
        print $2 " " $3
        key_count++
    }
    END {
        if (key_count < 1 || key_count > 2) {
            exit 1
        }
    }
' "${allowed_signers_path}" >"${allowed_keys}"; then
    trust_fail 'allowed signers must contain one or two exact ssh-ed25519 keys for the approved principal without options or wildcards'
fi

while IFS= read -r allowed_key; do
    printf '%s\n' "${allowed_key}" >"${public_key}"
    if ! fingerprint_output=$(ssh-keygen -l -E sha256 -f "${public_key}" 2>/dev/null); then
        trust_fail 'allowed signers contains an invalid ssh-ed25519 public key'
    fi
    fingerprint=$(printf '%s\n' "${fingerprint_output}" \
        | awk 'NR == 1 { print $2 }')
    case "${fingerprint}" in
        SHA256:*) ;;
        *) trust_fail 'ssh-keygen returned an invalid SHA256 fingerprint' ;;
    esac
    printf '%s\n' "${fingerprint}" >>"${actual_unsorted}"
done <"${allowed_keys}"

sort -u "${actual_unsorted}" >"${actual_sorted}"
allowed_key_count=$(wc -l <"${allowed_keys}" | tr -d '[:space:]')
actual_key_count=$(wc -l <"${actual_sorted}" | tr -d '[:space:]')
[ "${allowed_key_count}" = "${actual_key_count}" ] \
    || trust_fail 'allowed signers contains a duplicate public key'
cmp -s "${expected_sorted}" "${actual_sorted}" \
    || trust_fail 'allowed signer fingerprint set does not match the independently approved set'
forbidden_fingerprint_set=none
if [ -n "${forbidden_fingerprints}" ]; then
    if ! printf '%s\n' "${forbidden_fingerprints}" | awk -F, '
        NF < 1 || NF > 2 { exit 1 }
        {
            for (position = 1; position <= NF; position++) {
                fingerprint = $position
                if (length(fingerprint) != 50 \
                    || substr(fingerprint, 1, 7) != "SHA256:" \
                    || substr(fingerprint, 8) !~ /^[0-9A-Za-z+\/]+$/ \
                    || seen[fingerprint]++) {
                    exit 1
                }
                print fingerprint
            }
        }
    ' >"${forbidden_unsorted}"; then
        trust_fail 'OFFLINE_FORBIDDEN_SIGNER_FINGERPRINTS must contain one or two unique SHA256 fingerprints separated by a comma'
    fi
    sort "${forbidden_unsorted}" >"${forbidden_sorted}"
    comm -12 "${actual_sorted}" "${forbidden_sorted}" >"${forbidden_overlap}"
    [ ! -s "${forbidden_overlap}" ] \
        || trust_fail 'allowed signer fingerprint set overlaps the forbidden trust domain'
    forbidden_fingerprint_set=$(awk '
        BEGIN { separator = "" }
        {
            printf "%s%s", separator, $0
            separator = ","
        }
        END { print "" }
    ' "${forbidden_sorted}")
fi

fingerprint_set=$(awk '
    BEGIN { separator = "" }
    {
        printf "%s%s", separator, $0
        separator = ","
    }
    END { print "" }
' "${actual_sorted}")

echo 'status=ready'
echo "allowed_signers_path=${allowed_signers_path}"
echo "signer_identity=${signer_identity}"
echo "signer_key_count=${actual_key_count}"
echo "signer_fingerprints=${fingerprint_set}"
echo "forbidden_signer_fingerprints=${forbidden_fingerprint_set}"
echo "trust_owner_uid=${expected_owner_uid}"
echo 'key_algorithm=ssh-ed25519'
echo 'external_mutations=none'
