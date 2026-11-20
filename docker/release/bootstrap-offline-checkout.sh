#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)

# shellcheck disable=SC1091
. "${script_dir}/release-lib.sh"

for command_name in awk basename chmod cp df flock git grep id ln mkdir mktemp mv rm sha256sum tr wc; do
    release_require_command "${command_name}"
done

if [ "$(id -u)" -eq 0 ] || [ -n "${SUDO_USER:-}" ]; then
    release_fail 'run as the deployment user, without sudo'
fi

release_directory=${RELEASE_EXTRACT_DIR:-}
checkout_path=${RELEASE_CHECKOUT_PATH:-}
dry_run=${OFFLINE_CHECKOUT_DRY_RUN:-0}
checkout_reserve_gb=${OFFLINE_CHECKOUT_RESERVE_GB:-1}
case "${dry_run}" in
    0|1) ;;
    *) release_fail 'OFFLINE_CHECKOUT_DRY_RUN must be 0 or 1' ;;
esac
release_validate_size "${checkout_reserve_gb}"
case "${release_directory}" in
    /) release_fail 'RELEASE_EXTRACT_DIR must not be the filesystem root' ;;
    */) release_fail 'RELEASE_EXTRACT_DIR must not have a trailing slash' ;;
    /*) ;;
    *) release_fail 'RELEASE_EXTRACT_DIR must be an absolute path' ;;
esac
case "${checkout_path}" in
    /) release_fail 'RELEASE_CHECKOUT_PATH must not be the filesystem root' ;;
    */) release_fail 'RELEASE_CHECKOUT_PATH must not have a trailing slash' ;;
    /*) ;;
    *) release_fail 'RELEASE_CHECKOUT_PATH must be an absolute path' ;;
esac
[ -d "${release_directory}" ] \
    || release_fail "installed release directory not found: ${release_directory}"
[ ! -L "${release_directory}" ] \
    || release_fail 'installed release directory must not be a symbolic link'
case "${checkout_path}" in
    "${release_directory}"|"${release_directory}"/*)
        release_fail 'checkout must be outside the installed release directory'
        ;;
esac

checkout_parent=${checkout_path%/*}
[ -n "${checkout_parent}" ] || checkout_parent=/
[ -d "${checkout_parent}" ] \
    || release_fail "checkout parent directory not found: ${checkout_parent}"
[ -w "${checkout_parent}" ] \
    || release_fail "checkout parent directory is not writable: ${checkout_parent}"
[ ! -e "${checkout_path}" ] \
    || release_fail "checkout destination already exists: ${checkout_path}"
[ ! -L "${checkout_path}" ] \
    || release_fail "checkout destination already exists: ${checkout_path}"

manifest_path="${release_directory}/source-manifest.txt"
identity_path="${release_directory}/release-artifact.env"
release_require_file "${manifest_path}"
release_require_file "${identity_path}"
[ "$(release_manifest_value manifest_format "${manifest_path}" || true)" = 3 ] \
    || release_fail 'offline checkout bootstrap requires manifest format 3'
[ "$(release_manifest_value checkout_bootstrap "${manifest_path}" || true)" = \
    BOOTSTRAP.sh ] \
    || release_fail 'offline manifest does not declare the checkout bootstrap capability'

release_version=$(release_manifest_value release_version "${manifest_path}" || true)
release_validate_version "${release_version}"
[ "$(basename "${release_directory}")" = "${release_version}" ] \
    || release_fail 'installed release directory name does not match manifest version'
release_oid=$(release_manifest_value git_commit "${manifest_path}" || true)
release_validate_git_oid "${release_oid}"
platform=$(release_manifest_value platform "${manifest_path}" || true)
release_validate_platform "${platform}"
platform_slug=$(printf '%s' "${platform}" | tr / -)
config_revision=$(release_manifest_value config_revision "${manifest_path}" || true)
case "${config_revision}" in
    sha256:*) release_validate_sha256 "${config_revision#sha256:}" ;;
    *) release_fail 'offline checkout bootstrap requires a prepared config revision' ;;
esac

bundle_name=$(release_manifest_value git_bundle "${manifest_path}" || true)
[ "${bundle_name}" = "release-geo-registry-${release_version}.bundle" ] \
    || release_fail 'offline Git bundle name does not match release version'
bundle_path="${release_directory}/${bundle_name}"
release_require_file "${bundle_path}"
[ "$(release_sha256 "${bundle_path}")" = \
    "$(release_manifest_value git_bundle_sha256 "${manifest_path}" || true)" ] \
    || release_fail 'offline Git bundle checksum does not match manifest'

archive_name=$(release_manifest_value archive "${manifest_path}" || true)
[ "${archive_name}" = "source-${platform_slug}.tar" ] \
    || release_fail 'offline image archive name does not match platform'
archive_path="${release_directory}/${archive_name}"
release_require_file "${archive_path}"
[ "$(release_file_size "${archive_path}")" = \
    "$(release_manifest_value archive_size "${manifest_path}" || true)" ] \
    || release_fail 'offline image archive size does not match manifest'
[ "$(release_sha256 "${archive_path}")" = \
    "$(release_manifest_value archive_sha256 "${manifest_path}" || true)" ] \
    || release_fail 'offline image archive checksum does not match manifest'

release_device=$(df -Pk "${archive_path}" | awk 'END {print $1}')
checkout_device=$(df -Pk "${checkout_parent}" | awk 'END {print $1}')
checkout_available_kb=$(df -Pk "${checkout_parent}" | awk 'END {print $4}')
release_validate_size "${checkout_available_kb}"
checkout_available_bytes=$((checkout_available_kb * 1024))
checkout_copy_required_bytes=$((
    $(release_file_size "${archive_path}")
    + checkout_reserve_gb * 1024 * 1024 * 1024
))
archive_transport_plan=hardlink
if [ "${release_device}" != "${checkout_device}" ]; then
    archive_transport_plan=copy
    [ "${checkout_available_bytes}" -ge "${checkout_copy_required_bytes}" ] \
        || release_fail "checkout filesystem needs image archive bytes plus ${checkout_reserve_gb} GiB reserve"
fi

release_validate_artifact_identity \
    "${identity_path}" "${release_version}" "${platform}" \
    "${release_oid}" "${config_revision}"

verifier_directory=$(mktemp -d)
staging_directory=
cleanup() {
    rm -rf -- "${verifier_directory}"
    if [ -n "${staging_directory}" ]; then
        case "${staging_directory}" in
            "${checkout_parent}"/.geo-registry-checkout.*)
                rm -rf -- "${staging_directory}"
                ;;
        esac
    fi
}
trap cleanup EXIT HUP INT TERM

git -C "${verifier_directory}" init --bare --quiet checkout-verifier.git
git -C "${verifier_directory}/checkout-verifier.git" bundle verify "${bundle_path}" \
    >/dev/null 2>&1 \
    || release_fail 'offline Git bundle verification failed'
git -C "${verifier_directory}/checkout-verifier.git" fetch --quiet \
    "${bundle_path}" "refs/tags/${release_version}:refs/tags/${release_version}" \
    || release_fail 'offline Git bundle does not contain the declared release tag'
[ "$(git -C "${verifier_directory}/checkout-verifier.git" cat-file -t \
    "refs/tags/${release_version}")" = tag ] \
    || release_fail 'offline release tag must be annotated'
[ "$(git -C "${verifier_directory}/checkout-verifier.git" rev-parse \
    "refs/tags/${release_version}^{commit}")" = "${release_oid}" ] \
    || release_fail 'offline Git tag does not peel to manifest commit'

if [ "${dry_run}" = 1 ]; then
    echo 'Offline checkout verified; dry-run creates no checkout.'
    echo "Release: ${release_version} (${platform})"
    echo "Checkout destination: ${checkout_path}"
    echo "Image archive transport plan: ${archive_transport_plan}"
    echo "Checkout filesystem available bytes: ${checkout_available_bytes}"
    echo "Copy-required bytes: ${checkout_copy_required_bytes}"
    exit 0
fi

release_acquire_output_lock \
    "${checkout_parent}/.offline-checkout-${release_version}.lock" \
    bootstrap-offline-checkout "${release_version}" "${platform}"
[ ! -e "${checkout_path}" ] \
    || release_fail "checkout destination already exists: ${checkout_path}"
[ ! -L "${checkout_path}" ] \
    || release_fail "checkout destination already exists: ${checkout_path}"

staging_directory=$(mktemp -d "${checkout_parent}/.geo-registry-checkout.XXXXXX")
chmod 0700 "${staging_directory}"
git -C "${staging_directory}" init --quiet
git -C "${staging_directory}" fetch --quiet \
    "${bundle_path}" "refs/tags/${release_version}:refs/tags/${release_version}"
git -C "${staging_directory}" checkout --detach --quiet "${release_version}"
[ "$(git -C "${staging_directory}" rev-parse HEAD)" = "${release_oid}" ] \
    || release_fail 'created checkout does not match manifest commit'
[ "$(git -C "${staging_directory}" cat-file -t "refs/tags/${release_version}")" = tag ] \
    || release_fail 'created checkout lost the annotated release tag'

artifact_directory="${staging_directory}/docker/data/release/${release_version}"
mkdir -p "${artifact_directory}"
cp "${manifest_path}" "${artifact_directory}/source-manifest.txt"
cp "${identity_path}" "${artifact_directory}/release-artifact.env"
archive_transport=hardlink
if ! ln "${archive_path}" "${artifact_directory}/${archive_name}" 2>/dev/null; then
    archive_transport=copy
    cp "${archive_path}" "${artifact_directory}/${archive_name}"
fi
[ "$(release_sha256 "${artifact_directory}/${archive_name}")" = \
    "$(release_manifest_value archive_sha256 "${manifest_path}" || true)" ] \
    || release_fail 'published checkout image archive checksum changed'

mv "${staging_directory}" "${checkout_path}"
staging_directory=

echo "Offline checkout created: ${checkout_path}"
echo "Release: ${release_version} (${platform})"
echo "Image archive transport: ${archive_transport}"
