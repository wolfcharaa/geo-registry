#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)

# shellcheck disable=SC1091
. "${script_dir}/release-lib.sh"

for command_name in awk basename cat chmod cmp df git grep id mkdir mktemp mv rm sha256sum tar tr wc; do
    release_require_command "${command_name}"
done

if [ "$(id -u)" -eq 0 ] || [ -n "${SUDO_USER:-}" ]; then
    release_fail "run as the deployment user, without sudo"
fi

archive_path=${OFFLINE_ARCHIVE_PATH:-}
checksum_path=${OFFLINE_CHECKSUM_PATH:-${archive_path}.sha256}
install_root=${RELEASE_INSTALL_ROOT:-}
dry_run=${OFFLINE_INSTALL_DRY_RUN:-0}
reserve_gb=${RELEASE_INSTALL_RESERVE_GB:-1}
require_signature=${OFFLINE_REQUIRE_SIGNATURE:-0}
case "${dry_run}" in
    0|1) ;;
    *) release_fail "OFFLINE_INSTALL_DRY_RUN must be 0 or 1" ;;
esac
release_validate_size "${reserve_gb}"
case "${require_signature}" in
    0|1) ;;
    *) release_fail "OFFLINE_REQUIRE_SIGNATURE must be 0 or 1" ;;
esac
case "${archive_path}" in
    /*) ;;
    *) release_fail "OFFLINE_ARCHIVE_PATH must be an absolute path" ;;
esac
case "${checksum_path}" in
    /*) ;;
    *) release_fail "OFFLINE_CHECKSUM_PATH must be an absolute path" ;;
esac
case "${install_root}" in
    /) release_fail "RELEASE_INSTALL_ROOT must not be the filesystem root" ;;
    /*) ;;
    *) release_fail "RELEASE_INSTALL_ROOT must be an absolute path" ;;
esac
release_require_file "${archive_path}"
release_require_file "${checksum_path}"
[ -d "${install_root}" ] \
    || release_fail "RELEASE_INSTALL_ROOT is not a directory: ${install_root}"
[ -w "${install_root}" ] \
    || release_fail "RELEASE_INSTALL_ROOT is not writable: ${install_root}"

signature_path=${OFFLINE_SIGNATURE_PATH:-}
legacy_allowed_signers_path=${OFFLINE_ALLOWED_SIGNERS_PATH:-}
legacy_signer_identity=${OFFLINE_SIGNER_IDENTITY:-}
allowed_signers_path=${OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH:-${legacy_allowed_signers_path}}
signer_identity=${OFFLINE_RELEASE_SIGNER_IDENTITY:-${legacy_signer_identity}}
[ -z "${OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH:-}" ] \
    || [ -z "${legacy_allowed_signers_path}" ] \
    || [ "${OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH}" = "${legacy_allowed_signers_path}" ] \
    || release_fail 'conflicting offline release allowed-signers paths were provided'
[ -z "${OFFLINE_RELEASE_SIGNER_IDENTITY:-}" ] \
    || [ -z "${legacy_signer_identity}" ] \
    || [ "${OFFLINE_RELEASE_SIGNER_IDENTITY}" = "${legacy_signer_identity}" ] \
    || release_fail 'conflicting offline release signer identities were provided'
signature_requested=0
if [ "${require_signature}" = 1 ] \
    || [ -n "${signature_path}" ] \
    || [ -n "${allowed_signers_path}" ] \
    || [ -n "${signer_identity}" ]; then
    signature_requested=1
fi
if [ "${signature_requested}" = 0 ] && [ -e "${checksum_path}.sig" ]; then
    release_fail "offline signature sidecar is present but trust parameters are not configured"
fi
transport_assurance=integrity-only
if [ "${signature_requested}" = 1 ]; then
    [ -n "${signature_path}" ] || signature_path="${checksum_path}.sig"
    case "${signature_path}" in
        /*) ;;
        *) release_fail "OFFLINE_SIGNATURE_PATH must be an absolute path" ;;
    esac
    case "${allowed_signers_path}" in
        /*) ;;
        *) release_fail "OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH must be an absolute path" ;;
    esac
    case "${signer_identity}" in
        ''|*[!0-9A-Za-z._@+-]*)
            release_fail "OFFLINE_RELEASE_SIGNER_IDENTITY must use a safe non-empty principal"
            ;;
    esac
    release_require_file "${signature_path}"
    release_require_file "${allowed_signers_path}"
    release_require_command ssh-keygen
    ssh-keygen -Y verify -f "${allowed_signers_path}" \
        -I "${signer_identity}" -n geo-registry-offline-release \
        -s "${signature_path}" < "${checksum_path}" >/dev/null 2>&1 \
        || release_fail "offline checksum publisher signature verification failed"
    transport_assurance=publisher-authenticated
fi

[ "$(wc -l < "${checksum_path}" | tr -d '[:space:]')" = 1 ] \
    || release_fail "offline checksum sidecar must contain exactly one line"
[ "$(awk 'NR == 1 {print NF}' "${checksum_path}")" = 2 ] \
    || release_fail "offline checksum sidecar must contain checksum and archive name"
expected_outer_sha256=$(awk 'NR == 1 {print $1}' "${checksum_path}")
expected_outer_name=$(awk 'NR == 1 {print $2}' "${checksum_path}")
release_validate_sha256 "${expected_outer_sha256}"
[ "${expected_outer_name}" = "$(basename "${archive_path}")" ] \
    || release_fail "offline checksum sidecar names a different archive"
[ "$(release_sha256 "${archive_path}")" = "${expected_outer_sha256}" ] \
    || release_fail "offline transport archive checksum does not match"

members_path=$(mktemp)
manifest_temporary=$(mktemp)
verifier_directory=$(mktemp -d)
staging_directory=
cleanup() {
    rm -f -- "${members_path}" "${manifest_temporary}"
    rm -rf -- "${verifier_directory}"
    if [ -n "${staging_directory}" ]; then
        case "${staging_directory}" in
            "${install_root}"/.geo-registry-offline.*) rm -rf -- "${staging_directory}" ;;
        esac
    fi
}
trap cleanup EXIT HUP INT TERM

tar -tf "${archive_path}" > "${members_path}"
[ -s "${members_path}" ] || release_fail "offline transport archive is empty"
awk '
    $0 == "" || $0 == "." || $0 == ".." || $0 ~ /\// || seen[$0]++ { exit 1 }
' "${members_path}" \
    || release_fail "offline transport members must be unique flat names"
tar -tvf "${archive_path}" | awk '
    substr($1, 1, 1) != "-" { exit 1 }
' || release_fail "offline transport members must all be regular files"
[ "$(grep -Fxc source-manifest.txt "${members_path}")" = 1 ] \
    || release_fail "offline transport must contain one source-manifest.txt"
tar -xOf "${archive_path}" source-manifest.txt > "${manifest_temporary}"

[ "$(release_manifest_value manifest_format "${manifest_temporary}" || true)" = 3 ] \
    || release_fail "offline installation requires manifest format 3"
release_version=$(release_manifest_value release_version "${manifest_temporary}" || true)
release_validate_version "${release_version}"
[ "$(release_manifest_value release_tag "${manifest_temporary}" || true)" = "${release_version}" ] \
    || release_fail "offline release tag does not match release version"
release_oid=$(release_manifest_value git_commit "${manifest_temporary}" || true)
release_validate_git_oid "${release_oid}"
platform=$(release_manifest_value platform "${manifest_temporary}" || true)
release_validate_platform "${platform}"
platform_slug=$(printf '%s' "${platform}" | tr / -)
offline_scope=$(release_manifest_value offline_scope "${manifest_temporary}" || true)
release_validate_offline_scope "${offline_scope}"
config_revision=$(release_manifest_value config_revision "${manifest_temporary}" || true)
case "${config_revision}" in
    sha256:*) release_validate_sha256 "${config_revision#sha256:}" ;;
    *) release_fail "offline installation requires a prepared config revision" ;;
esac
[ "$(release_manifest_value assurance "${manifest_temporary}" || true)" = integrity-only ] \
    || release_fail "offline manifest assurance must be integrity-only"

archive_name=$(release_manifest_value archive "${manifest_temporary}" || true)
[ "${archive_name}" = "source-${platform_slug}.tar" ] \
    || release_fail "offline image archive name does not match platform"
bundle_name=$(release_manifest_value git_bundle "${manifest_temporary}" || true)
[ "${bundle_name}" = "release-geo-registry-${release_version}.bundle" ] \
    || release_fail "offline Git bundle name does not match release version"
[ "$(basename "${archive_path}")" = \
    "release-geo-registry-${release_version}-${offline_scope}-offline.tar" ] \
    || release_fail "offline transport archive name does not match manifest identity"

data_bundle=$(release_manifest_value data_bundle "${manifest_temporary}" || true)
case "${data_bundle}" in
    none) data_archive_name= ;;
    application-postgres)
        data_archive_name=$(release_manifest_value data_archive "${manifest_temporary}" || true)
        [ "${data_archive_name}" = application-postgres-backup.tar ] \
            || release_fail "offline PostgreSQL data archive name is invalid"
        ;;
    *) release_fail "unsupported offline data bundle: ${data_bundle:-missing}" ;;
esac
gar_source_bundle=$(release_manifest_value gar_source_bundle "${manifest_temporary}" || true)
case "${gar_source_bundle}" in
    none) gar_manifest_name=; gar_archive_name= ;;
    gar-full-xml)
        gar_manifest_name=$(release_manifest_value gar_source_manifest \
            "${manifest_temporary}" || true)
        gar_archive_name=$(release_manifest_value gar_source_archive \
            "${manifest_temporary}" || true)
        [ "${gar_manifest_name}" = gar-source-manifest.txt ] \
            || release_fail "offline GAR source manifest name is invalid"
        [ "${gar_archive_name}" = gar-full.zip ] \
            || release_fail "offline GAR source archive name is invalid"
        ;;
    *) release_fail "unsupported offline GAR source bundle: ${gar_source_bundle:-missing}" ;;
esac
host_doctor=$(release_manifest_value host_doctor "${manifest_temporary}" || true)
case "${host_doctor}" in
    '') ;;
    HOST-CHECK.sh) ;;
    *) release_fail "unsupported offline host doctor: ${host_doctor}" ;;
esac
checkout_bootstrap=$(release_manifest_value checkout_bootstrap \
    "${manifest_temporary}" || true)
case "${checkout_bootstrap}" in
    '') ;;
    BOOTSTRAP.sh) ;;
    *) release_fail "unsupported offline checkout bootstrap: ${checkout_bootstrap}" ;;
esac
if [ -n "${host_doctor}" ] && [ -z "${checkout_bootstrap}" ]; then
    release_fail 'offline host doctor media must include checkout bootstrap capability'
fi
if [ -n "${host_doctor}" ]; then
    host_os_contract=$(release_manifest_value host_os_contract \
        "${manifest_temporary}" || true)
    host_os_id=$(release_manifest_value host_os_id "${manifest_temporary}" || true)
    host_os_version_id=$(release_manifest_value host_os_version_id \
        "${manifest_temporary}" || true)
    case "${offline_scope}:${host_os_contract}" in
        app-update:preprovisioned)
            [ "${host_os_id}:${host_os_version_id}" = none:none ] \
                || release_fail 'preprovisioned host OS contract must not claim an exact os-release'
            ;;
        new-host-core:exact-os-release|new-host-opensearch:exact-os-release)
            release_validate_host_os_id "${host_os_id}"
            release_validate_host_os_version_id "${host_os_version_id}"
            ;;
        *)
            release_fail 'offline scope has an invalid host OS contract'
            ;;
    esac
    [ "$(release_manifest_value host_capacity_profile "${manifest_temporary}" || true)" = \
        postgres-prod ] \
        || release_fail 'offline host doctor requires postgres-prod capacity profile'
    for host_capacity_key in host_min_cpu host_recommended_cpu \
        host_min_memory_gb host_recommended_memory_gb \
        host_min_free_disk_gb host_recommended_free_disk_gb
    do
        host_capacity_value=$(release_manifest_value "${host_capacity_key}" \
            "${manifest_temporary}" || true)
        release_validate_size "${host_capacity_value}"
        [ "${host_capacity_value}" -gt 0 ] \
            || release_fail "${host_capacity_key} must be a positive integer"
    done
fi

set -- "${bundle_name}" "${archive_name}"
if [ -n "${data_archive_name}" ]; then
    set -- "$@" "${data_archive_name}"
fi
set -- "$@" source-manifest.txt release-artifact.env
set -- "$@" INSTALL.sh
if [ -n "${host_doctor}" ]; then
    set -- "$@" "${host_doctor}"
fi
if [ -n "${checkout_bootstrap}" ]; then
    set -- "$@" "${checkout_bootstrap}"
fi
set -- "$@" release-lib.sh shell-runtime-lib.sh release-state-lib.sh
set -- "$@" RELEASE.md DEPLOY.md
if [ -n "${gar_manifest_name}" ]; then
    set -- "$@" "${gar_manifest_name}" "${gar_archive_name}"
fi
actual_members=$(cat "${members_path}")
expected_members=$(printf '%s\n' "$@")
[ "${actual_members}" = "${expected_members}" ] \
    || release_fail "offline transport archive contains an unexpected member list"

archive_size=$(release_file_size "${archive_path}")
available_kb=$(df -Pk "${install_root}" | awk 'END {print $4}')
release_validate_size "${available_kb}"
available_bytes=$((available_kb * 1024))
required_bytes=$((archive_size + reserve_gb * 1024 * 1024 * 1024))
[ "${available_bytes}" -ge "${required_bytes}" ] \
    || release_fail "RELEASE_INSTALL_ROOT needs transport bytes plus ${reserve_gb} GiB reserve"

final_directory="${install_root}/${release_version}"
[ ! -e "${final_directory}" ] \
    || release_fail "offline release destination already exists: ${final_directory}"
if [ "${dry_run}" = 0 ]; then
    release_acquire_output_lock \
        "${install_root}/.offline-import-${release_version}.lock" \
        install-offline-release "${release_version}" "${platform}"
    [ ! -e "${final_directory}" ] \
        || release_fail "offline release destination already exists: ${final_directory}"
    staging_directory=$(mktemp -d "${install_root}/.geo-registry-offline.XXXXXX")
    chmod 0700 "${staging_directory}"
    tar -xf "${archive_path}" -C "${staging_directory}"
    cmp "${manifest_temporary}" "${staging_directory}/source-manifest.txt" >/dev/null \
        || release_fail "extracted source manifest differs from verified transport member"
fi

offline_member_sha256() {
    if [ "${dry_run}" = 0 ]; then
        release_sha256 "${staging_directory}/$1"
        return
    fi
    tar -xOf "${archive_path}" "$1" | sha256sum | awk '{print $1}'
}
offline_member_size() {
    if [ "${dry_run}" = 0 ]; then
        release_file_size "${staging_directory}/$1"
        return
    fi
    tar -tvf "${archive_path}" "$1" | awk 'NR == 1 {print $3}'
}

[ "$(offline_member_size "${archive_name}")" = \
    "$(release_manifest_value archive_size "${manifest_temporary}" || true)" ] \
    || release_fail "offline image archive size does not match manifest"
[ "$(offline_member_sha256 "${archive_name}")" = \
    "$(release_manifest_value archive_sha256 "${manifest_temporary}" || true)" ] \
    || release_fail "offline image archive checksum does not match manifest"
if [ "${dry_run}" = 1 ]; then
    tar -xOf "${archive_path}" "${bundle_name}" > "${verifier_directory}/${bundle_name}"
    tar -xOf "${archive_path}" release-artifact.env \
        > "${verifier_directory}/release-artifact.env"
    verified_bundle_path="${verifier_directory}/${bundle_name}"
    verified_identity_path="${verifier_directory}/release-artifact.env"
else
    verified_bundle_path="${staging_directory}/${bundle_name}"
    verified_identity_path="${staging_directory}/release-artifact.env"
fi
[ "$(release_sha256 "${verified_bundle_path}")" = \
    "$(release_manifest_value git_bundle_sha256 "${manifest_temporary}" || true)" ] \
    || release_fail "offline Git bundle checksum does not match manifest"

release_validate_artifact_identity \
    "${verified_identity_path}" "${release_version}" "${platform}" \
    "${release_oid}" "${config_revision}"
git -C "${verifier_directory}" init --bare --quiet bundle-verifier.git
git -C "${verifier_directory}/bundle-verifier.git" bundle verify "${verified_bundle_path}" \
    >/dev/null 2>&1 \
    || release_fail "offline Git bundle verification failed"
git -C "${verifier_directory}/bundle-verifier.git" fetch --quiet \
    "${verified_bundle_path}" "refs/tags/${release_version}:refs/tags/${release_version}" \
    || release_fail "offline Git bundle does not contain the declared release tag"
[ "$(git -C "${verifier_directory}/bundle-verifier.git" rev-parse \
    "refs/tags/${release_version}^{commit}")" = "${release_oid}" ] \
    || release_fail "offline Git tag does not peel to manifest commit"
rm -rf -- "${verifier_directory}/bundle-verifier.git"

if [ -n "${data_archive_name}" ]; then
    [ "$(offline_member_sha256 "${data_archive_name}")" = \
        "$(release_manifest_value data_archive_sha256 "${manifest_temporary}" || true)" ] \
        || release_fail "offline PostgreSQL data archive checksum does not match manifest"
fi
if [ -n "${gar_manifest_name}" ]; then
    [ "$(offline_member_sha256 "${gar_manifest_name}")" = \
        "$(release_manifest_value gar_source_manifest_sha256 "${manifest_temporary}" || true)" ] \
        || release_fail "offline GAR source manifest checksum does not match"
    [ "$(offline_member_size "${gar_archive_name}")" = \
        "$(release_manifest_value gar_source_archive_size "${manifest_temporary}" || true)" ] \
        || release_fail "offline GAR source archive size does not match"
    [ "$(offline_member_sha256 "${gar_archive_name}")" = \
        "$(release_manifest_value gar_source_archive_sha256 "${manifest_temporary}" || true)" ] \
        || release_fail "offline GAR source archive checksum does not match"
fi
release_guide_size=$(offline_member_size RELEASE.md)
release_validate_size "${release_guide_size}"
[ "${release_guide_size}" -gt 0 ] \
    || release_fail "offline media guide is empty"
deploy_guide_size=$(offline_member_size DEPLOY.md)
release_validate_size "${deploy_guide_size}"
[ "${deploy_guide_size}" -gt 0 ] \
    || release_fail "offline deploy guide is empty"
set -- INSTALL.sh release-lib.sh shell-runtime-lib.sh release-state-lib.sh
if [ -n "${host_doctor}" ]; then
    set -- "$@" "${host_doctor}"
fi
if [ -n "${checkout_bootstrap}" ]; then
    set -- "$@" "${checkout_bootstrap}"
fi
for tooling_member in "$@"; do
    tooling_member_size=$(offline_member_size "${tooling_member}")
    release_validate_size "${tooling_member_size}"
    [ "${tooling_member_size}" -gt 0 ] \
        || release_fail "offline tooling member is empty: ${tooling_member}"
done

if [ "${dry_run}" = 1 ]; then
    echo "Offline release verified; dry-run publishes no release directory."
    echo "Release: ${release_version} (${offline_scope}, ${platform})"
    echo "Transport assurance: ${transport_assurance}"
    exit 0
fi

[ "$(release_sha256 "${staging_directory}/source-manifest.txt")" = \
    "$(release_sha256 "${manifest_temporary}")" ] \
    || release_fail "published source manifest checksum changed during extraction"
mv "${staging_directory}" "${final_directory}"
staging_directory=

echo "Offline release installed: ${final_directory}"
echo "Release: ${release_version} (${offline_scope}, ${platform})"
echo "Transport assurance: ${transport_assurance}"
