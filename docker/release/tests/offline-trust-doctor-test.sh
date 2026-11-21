#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
project_root=$(CDPATH='' cd -- "${script_dir}/../../.." && pwd)
temporary_root=$(mktemp -d)

cleanup() {
    rm -rf -- "${temporary_root}"
}
trap cleanup EXIT HUP INT TERM

trust_directory="${temporary_root}/trust"
allowed_signers="${trust_directory}/offline-allowed-signers"
first_key="${temporary_root}/first-key"
second_key="${temporary_root}/second-key"
signer_identity=geo-registry-release
expected_owner_uid=$(id -u)
mkdir -p "${trust_directory}"
chmod 0755 "${trust_directory}"

ssh-keygen -q -t ed25519 -N '' -C first-offline-trust-test -f "${first_key}"
ssh-keygen -q -t ed25519 -N '' -C second-offline-trust-test -f "${second_key}"
first_fingerprint=$(ssh-keygen -l -E sha256 -f "${first_key}.pub" | awk '{print $2}')
second_fingerprint=$(ssh-keygen -l -E sha256 -f "${second_key}.pub" | awk '{print $2}')

write_allowed_signer() {
    selected_key=$1
    printf '%s %s\n' "${signer_identity}" "$(cat "${selected_key}.pub")" \
        >"${allowed_signers}"
    chmod 0644 "${allowed_signers}"
}

append_allowed_signer() {
    selected_key=$1
    printf '%s %s\n' "${signer_identity}" "$(cat "${selected_key}.pub")" \
        >>"${allowed_signers}"
}

run_doctor() {
    OFFLINE_ALLOWED_SIGNERS_PATH="${TEST_ALLOWED_SIGNERS_PATH:-${allowed_signers}}" \
    OFFLINE_SIGNER_IDENTITY="${TEST_SIGNER_IDENTITY:-${signer_identity}}" \
    OFFLINE_EXPECTED_SIGNER_FINGERPRINTS="${TEST_EXPECTED_FINGERPRINTS-${first_fingerprint}}" \
    OFFLINE_FORBIDDEN_SIGNER_FINGERPRINTS="${TEST_FORBIDDEN_FINGERPRINTS:-}" \
    OFFLINE_TRUST_EXPECTED_OWNER_UID="${TEST_EXPECTED_OWNER_UID:-${expected_owner_uid}}" \
        "${project_root}/docker/release/offline-trust-doctor.sh"
}

write_allowed_signer "${first_key}"
ready_output=$(run_doctor)
printf '%s\n' "${ready_output}" | grep -Fq 'status=ready'
printf '%s\n' "${ready_output}" | grep -Fq 'signer_key_count=1'
printf '%s\n' "${ready_output}" \
    | grep -Fq "signer_fingerprints=${first_fingerprint}"
printf '%s\n' "${ready_output}" | grep -Fq 'external_mutations=none'

disjoint_output=$(TEST_FORBIDDEN_FINGERPRINTS="${second_fingerprint}" run_doctor)
printf '%s\n' "${disjoint_output}" | grep -Fq 'status=ready'
printf '%s\n' "${disjoint_output}" \
    | grep -Fq "forbidden_signer_fingerprints=${second_fingerprint}"
if overlap_output=$(TEST_FORBIDDEN_FINGERPRINTS="${first_fingerprint}" \
    run_doctor 2>&1); then
    echo 'Offline trust doctor test failed: overlapping trust domains were accepted.' >&2
    exit 1
fi
printf '%s\n' "${overlap_output}" | grep -Fq 'overlaps the forbidden trust domain'

make_ready_output=$(make --no-print-directory -s -C "${project_root}" \
    offline-trust-doctor \
    OFFLINE_ALLOWED_SIGNERS_PATH="${allowed_signers}" \
    OFFLINE_SIGNER_IDENTITY="${signer_identity}" \
    OFFLINE_EXPECTED_SIGNER_FINGERPRINTS="${first_fingerprint}" \
    OFFLINE_TRUST_EXPECTED_OWNER_UID="${expected_owner_uid}")
printf '%s\n' "${make_ready_output}" | grep -Fq 'status=ready'

append_allowed_signer "${second_key}"
rotation_output=$(TEST_EXPECTED_FINGERPRINTS="${second_fingerprint},${first_fingerprint}" \
    run_doctor)
printf '%s\n' "${rotation_output}" | grep -Fq 'signer_key_count=2'
printf '%s\n' "${rotation_output}" | grep -Fq "${first_fingerprint}"
printf '%s\n' "${rotation_output}" | grep -Fq "${second_fingerprint}"

if unexpected_key_output=$(run_doctor 2>&1); then
    echo 'Offline trust doctor test failed: an unexpected additional key was accepted.' >&2
    exit 1
fi
printf '%s\n' "${unexpected_key_output}" \
    | grep -Fq 'fingerprint set does not match'

write_allowed_signer "${first_key}"
if wrong_fingerprint_output=$(TEST_EXPECTED_FINGERPRINTS="${second_fingerprint}" \
    run_doctor 2>&1); then
    echo 'Offline trust doctor test failed: a wrong fingerprint was accepted.' >&2
    exit 1
fi
printf '%s\n' "${wrong_fingerprint_output}" \
    | grep -Fq 'fingerprint set does not match'

if missing_fingerprint_output=$(TEST_EXPECTED_FINGERPRINTS='' run_doctor 2>&1); then
    echo 'Offline trust doctor test failed: an empty fingerprint set was accepted.' >&2
    exit 1
fi
printf '%s\n' "${missing_fingerprint_output}" \
    | grep -Fq 'must contain one or two unique SHA256 fingerprints'

if wrong_principal_output=$(TEST_SIGNER_IDENTITY=other-release \
    run_doctor 2>&1); then
    echo 'Offline trust doctor test failed: a wrong principal was accepted.' >&2
    exit 1
fi
printf '%s\n' "${wrong_principal_output}" \
    | grep -Fq 'one or two exact ssh-ed25519 keys'

printf 'cert-authority %s %s\n' "${signer_identity}" "$(cat "${first_key}.pub")" \
    >"${allowed_signers}"
if options_output=$(run_doctor 2>&1); then
    echo 'Offline trust doctor test failed: allowed_signers options were accepted.' >&2
    exit 1
fi
printf '%s\n' "${options_output}" \
    | grep -Fq 'one or two exact ssh-ed25519 keys'

write_allowed_signer "${first_key}"
chmod 0664 "${allowed_signers}"
if writable_output=$(run_doctor 2>&1); then
    echo 'Offline trust doctor test failed: a group-writable trust file was accepted.' >&2
    exit 1
fi
printf '%s\n' "${writable_output}" | grep -Fq 'writable by group or others'

chmod 0644 "${allowed_signers}"
chmod 0775 "${trust_directory}"
if writable_directory_output=$(run_doctor 2>&1); then
    echo 'Offline trust doctor test failed: a group-writable trust directory was accepted.' >&2
    exit 1
fi
printf '%s\n' "${writable_directory_output}" \
    | grep -Fq 'directory must not be writable by group or others'

chmod 0755 "${trust_directory}"
if owner_output=$(TEST_EXPECTED_OWNER_UID=999999 run_doctor 2>&1); then
    echo 'Offline trust doctor test failed: a wrong expected owner UID was accepted.' >&2
    exit 1
fi
printf '%s\n' "${owner_output}" | grep -Fq 'owner UID does not match'

allowed_signers_link="${temporary_root}/allowed-signers-link"
ln -s "${allowed_signers}" "${allowed_signers_link}"
if symlink_output=$(TEST_ALLOWED_SIGNERS_PATH="${allowed_signers_link}" \
    run_doctor 2>&1); then
    echo 'Offline trust doctor test failed: a trust-file symlink was accepted.' >&2
    exit 1
fi
printf '%s\n' "${symlink_output}" | grep -Fq 'must not be a symbolic link'

echo 'Offline signing trust doctor contract test passed.'
