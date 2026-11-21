#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
default_project_root=$(CDPATH='' cd -- "${script_dir}/../.." && pwd)
project_root=${RELEASE_PROJECT_ROOT:-${default_project_root}}

# shellcheck disable=SC1091
. "${script_dir}/release-lib.sh"

for command_name in awk basename cp df docker git grep ln mkdir mktemp mv tar tr wc; do
    release_require_command "${command_name}"
done

if [ "$(id -u)" -eq 0 ] || [ -n "${SUDO_USER:-}" ]; then
    release_fail "run as the release user, without sudo"
fi

source_env_file=$(release_resolve_path "${RELEASE_ENV_FILE:-${RELEASE_SOURCE_ENV_FILE:-docker/compose/prod/release.env}}")
release_require_file "${source_env_file}"
compose_file=$(release_resolve_path "${RELEASE_COMPOSE_FILE:-docker/compose/prod/compose.yaml}")
release_require_file "${compose_file}"
capacity_profile_path="${project_root}/config/postgres/prod.env"
release_require_file "${capacity_profile_path}"
quick_guide_path="${project_root}/docs/deployment/offline-release.md"
deploy_guide_path="${project_root}/docs/deployment/release-deploy.md"
installer_path="${script_dir}/install-offline-release.sh"
host_doctor_path="${script_dir}/offline-host-doctor.sh"
checkout_bootstrap_path="${script_dir}/bootstrap-offline-checkout.sh"
release_library_path="${script_dir}/release-lib.sh"
shell_runtime_library_path="${script_dir}/shell-runtime-lib.sh"
release_state_library_path="${script_dir}/release-state-lib.sh"
release_require_file "${quick_guide_path}"
release_require_file "${deploy_guide_path}"
release_require_file "${installer_path}"
release_require_file "${host_doctor_path}"
release_require_file "${checkout_bootstrap_path}"
release_require_file "${release_library_path}"
release_require_file "${shell_runtime_library_path}"
release_require_file "${release_state_library_path}"
release_version=$(release_env_value RELEASE_VERSION "${source_env_file}" || true)
release_validate_version "${release_version}"
platform=${DOCKER_PLATFORM:-linux/amd64}
release_validate_platform "${platform}"
platform_slug=$(printf '%s' "${platform}" | tr / -)
offline_scope=${RELEASE_OFFLINE_SCOPE:-app-update}
release_validate_offline_scope "${offline_scope}"
host_os_contract=preprovisioned
host_os_id=none
host_os_version_id=none
case "${offline_scope}" in
    app-update) ;;
    new-host-core|new-host-opensearch)
        host_os_contract=exact-os-release
        host_os_id=${RELEASE_HOST_OS_ID:-}
        host_os_version_id=${RELEASE_HOST_OS_VERSION_ID:-}
        release_validate_host_os_id "${host_os_id}"
        release_validate_host_os_version_id "${host_os_version_id}"
        ;;
esac
host_min_cpu=$(release_env_value POSTGRES_MIN_CPU "${capacity_profile_path}" || true)
host_recommended_cpu=$(release_env_value POSTGRES_RECOMMENDED_CPU \
    "${capacity_profile_path}" || true)
host_min_memory_gb=$(release_env_value POSTGRES_MIN_MEMORY_GB \
    "${capacity_profile_path}" || true)
host_recommended_memory_gb=$(release_env_value POSTGRES_RECOMMENDED_MEMORY_GB \
    "${capacity_profile_path}" || true)
host_min_free_disk_gb=$(release_env_value POSTGRES_MIN_FREE_DISK_GB \
    "${capacity_profile_path}" || true)
host_recommended_free_disk_gb=$(release_env_value POSTGRES_RECOMMENDED_FREE_DISK_GB \
    "${capacity_profile_path}" || true)
for host_capacity_value in \
    "${host_min_cpu}" "${host_recommended_cpu}" \
    "${host_min_memory_gb}" "${host_recommended_memory_gb}" \
    "${host_min_free_disk_gb}" "${host_recommended_free_disk_gb}"
do
    release_validate_size "${host_capacity_value}"
    [ "${host_capacity_value}" -gt 0 ] \
        || release_fail 'production host capacity values must be positive integers'
done
case "${offline_scope}" in
    app-update) expected_image_count=1 ;;
    new-host-core) expected_image_count=2 ;;
    new-host-opensearch) expected_image_count=3 ;;
esac

[ -z "$(git -C "${project_root}" status --porcelain)" ] \
    || release_fail "repository must be clean before building an offline archive"
release_commit=$(git -C "${project_root}" rev-parse HEAD)
tag_commit=$(git -C "${project_root}" rev-parse "refs/tags/${release_version}^{commit}" 2>/dev/null || true)
release_validate_git_oid "${release_commit}"
release_validate_git_oid "${tag_commit}"
[ "${tag_commit}" = "${release_commit}" ] \
    || release_fail "annotated tag ${release_version} must point to the current commit"
[ "$(git -C "${project_root}" cat-file -t "refs/tags/${release_version}")" = tag ] \
    || release_fail "${release_version} must be an annotated tag"

branch=$(git -C "${project_root}" branch --show-current)
[ -n "${branch}" ] || release_fail "offline archive must be built from a branch checkout"
release_branch=${RELEASE_BRANCH:-main}
[ "${branch}" = "${release_branch}" ] \
    || release_fail "offline archive must be built from ${release_branch}, current branch is ${branch}"

artifact_dir=$(release_resolve_path "${RELEASE_ARTIFACT_DIR:-docker/data/release/${release_version}}")
mkdir -p "${artifact_dir}"
release_acquire_output_lock \
    "${artifact_dir}/.release-${platform_slug}.lock" \
    build-offline-archive "${release_version}" "${platform}"

archive_name="source-${platform_slug}.tar"
archive_path="${artifact_dir}/${archive_name}"
manifest_path="${artifact_dir}/source-manifest.txt"
phase_manifest_path="${artifact_dir}/phase-manifest.txt"
outer_path=$(release_resolve_path "${OFFLINE_ARCHIVE_PATH:-release-geo-registry-${release_version}-${offline_scope}-offline.tar}")
checksum_path="${outer_path}.sha256"

include_application_data=${RELEASE_INCLUDE_APPLICATION_DATA:-0}
case "${include_application_data}" in
    0|1) ;;
    *) release_fail "RELEASE_INCLUDE_APPLICATION_DATA must be 0 or 1" ;;
esac
case "${include_application_data}" in
    1) requested_data_bundle=application-postgres ;;
    *) requested_data_bundle=none ;;
esac

include_gar_source=${RELEASE_INCLUDE_GAR_SOURCE:-0}
case "${include_gar_source}" in
    0|1) ;;
    *) release_fail "RELEASE_INCLUDE_GAR_SOURCE must be 0 or 1" ;;
esac
if [ "${include_gar_source}" = 1 ] && [ "${offline_scope}" = app-update ]; then
    release_fail "raw GAR source requires new-host-core or new-host-opensearch scope"
fi
case "${include_gar_source}" in
    1) requested_gar_source_bundle=gar-full-xml ;;
    *) requested_gar_source_bundle=none ;;
esac

gar_source_archive_path=
gar_source_archive_sha256=none
gar_source_archive_size=
gar_source_version_id=
gar_source_release_date=
gar_source_url=
gar_source_acquired_at=
if [ "${include_gar_source}" = 1 ]; then
    for command_name in realpath unzip; do
        release_require_command "${command_name}"
    done
    gar_source_archive_input=${RELEASE_GAR_SOURCE_ARCHIVE:-}
    case "${gar_source_archive_input}" in
        /*) ;;
        *) release_fail "RELEASE_GAR_SOURCE_ARCHIVE must be an absolute path" ;;
    esac
    release_require_file "${gar_source_archive_input}"
    gar_source_archive_path=$(realpath "${gar_source_archive_input}")
    case "${gar_source_archive_path}" in
        "${project_root}"/*)
            release_fail "GAR source archive must be stored outside the Git checkout"
            ;;
    esac
    [ "$(basename "${gar_source_archive_path}")" = gar-full.zip ] \
        || release_fail "GAR source archive must be named gar-full.zip"
    [ -r "${gar_source_archive_path}" ] \
        || release_fail "GAR source archive is not readable: ${gar_source_archive_path}"

    gar_source_version_id=${RELEASE_GAR_VERSION_ID:-}
    case "${gar_source_version_id}" in
        ''|0|*[!0-9]*) release_fail "RELEASE_GAR_VERSION_ID must be a positive integer" ;;
        *) ;;
    esac
    gar_source_release_date=${RELEASE_GAR_RELEASE_DATE:-}
    printf '%s\n' "${gar_source_release_date}" \
        | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' \
        || release_fail "RELEASE_GAR_RELEASE_DATE must use YYYY-MM-DD"
    gar_source_url=${RELEASE_GAR_SOURCE_URL:-}
    printf '%s\n' "${gar_source_url}" | grep -Eq '^https://[^[:space:]]+$' \
        || release_fail "RELEASE_GAR_SOURCE_URL must be the explicit HTTPS full XML URL"
    gar_source_acquired_at=${RELEASE_GAR_ACQUIRED_AT:-}
    printf '%s\n' "${gar_source_acquired_at}" \
        | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' \
        || release_fail "RELEASE_GAR_ACQUIRED_AT must use UTC YYYY-MM-DDTHH:MM:SSZ"

    expected_gar_source_sha256=${RELEASE_GAR_SOURCE_SHA256:-}
    release_validate_sha256 "${expected_gar_source_sha256}"
    gar_source_archive_sha256=$(release_sha256 "${gar_source_archive_path}")
    [ "${gar_source_archive_sha256}" = "${expected_gar_source_sha256}" ] \
        || release_fail "GAR source archive checksum does not match RELEASE_GAR_SOURCE_SHA256"
    unzip -tq "${gar_source_archive_path}" >/dev/null \
        || release_fail "GAR source archive failed ZIP integrity verification"
    unzip -Z1 "${gar_source_archive_path}" | awk '
        /(^|\/)\.\.(\/|$)|^\/|\\/ { unsafe = 1 }
        {
            name = $0
            sub(/^.*\//, "", name)
            if (name ~ /^AS_.*\.(XML|xml)$/) {
                gar_xml = 1
            }
        }
        END { exit unsafe || !gar_xml }
    ' || release_fail "GAR source ZIP has unsafe paths or no GAR XML members"
    gar_source_archive_size=$(release_file_size "${gar_source_archive_path}")
fi

config_revision=$(release_config_revision \
    "${compose_file}" "${source_env_file}")
source_identity_format=$(release_source_identity_format "${source_env_file}")
identity_file=$(release_identity_file "${source_env_file}" "${artifact_dir}")
if [ "${source_identity_format}" = 2 ]; then
    release_validate_prepared_source_files "${source_env_file}" "${compose_file}"
    manifest_config_revision=${config_revision}
    release_validate_artifact_identity \
        "${identity_file}" "${release_version}" "${platform}" \
        "${release_commit}" "${config_revision}"
    artifact_identity_sha256=$(release_sha256 "${identity_file}")
else
    manifest_config_revision=${release_commit}
    artifact_identity_sha256=legacy-tracked-release-env
fi
if [ -f "${phase_manifest_path}" ]; then
    phase_manifest_format=$(release_manifest_value phase_manifest_format "${phase_manifest_path}" || true)
    release_validate_phase_manifest_format "${phase_manifest_format}"
    if [ "${phase_manifest_format}" = 2 ]; then
        release_phase_manifest_expect "${phase_manifest_path}" release_version "${release_version}"
        release_phase_manifest_expect "${phase_manifest_path}" platform "${platform}"
        if [ "$(release_manifest_value offline_payload_state "${phase_manifest_path}" || true)" = verified ]; then
            release_phase_manifest_expect "${phase_manifest_path}" offline_payload_scope "${offline_scope}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_payload_release_oid "${release_commit}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_payload_config_revision "${config_revision}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_payload_archive "${archive_name}"
        fi
        if [ "$(release_manifest_value offline_export_state "${phase_manifest_path}" || true)" = verified ]; then
            release_phase_manifest_expect "${phase_manifest_path}" offline_export_scope "${offline_scope}"
            release_phase_manifest_expect "${phase_manifest_path}" \
                offline_export_host_os_contract "${host_os_contract}"
            release_phase_manifest_expect "${phase_manifest_path}" \
                offline_export_host_os_id "${host_os_id}"
            release_phase_manifest_expect "${phase_manifest_path}" \
                offline_export_host_os_version_id "${host_os_version_id}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_export_image_count "${expected_image_count}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_export_release_oid "${release_commit}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_export_config_revision "${config_revision}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_export_data_bundle "${requested_data_bundle}"
            phase_gar_source_bundle=$(release_manifest_value \
                offline_export_gar_source_bundle "${phase_manifest_path}" || true)
            [ "${phase_gar_source_bundle:-none}" = "${requested_gar_source_bundle}" ] \
                || release_fail "phase binding offline_export_gar_source_bundle does not match requested GAR source"
            if [ "${include_gar_source}" = 1 ]; then
                release_phase_manifest_expect "${phase_manifest_path}" \
                    offline_export_gar_source_sha256 "${gar_source_archive_sha256}"
                release_phase_manifest_expect "${phase_manifest_path}" \
                    offline_export_gar_source_version_id "${gar_source_version_id}"
                release_phase_manifest_expect "${phase_manifest_path}" \
                    offline_export_gar_source_release_date "${gar_source_release_date}"
                release_phase_manifest_expect "${phase_manifest_path}" \
                    offline_export_gar_source_url "${gar_source_url}"
                release_phase_manifest_expect "${phase_manifest_path}" \
                    offline_export_gar_source_acquired_at "${gar_source_acquired_at}"
            fi
            release_phase_manifest_expect "${phase_manifest_path}" offline_export_artifact_identity_sha256 "${artifact_identity_sha256}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_export_path "${outer_path}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_export_checksum_path "${checksum_path}"
            release_require_file "${outer_path}"
            release_require_file "${checksum_path}"
            expected_outer_size=$(release_manifest_value offline_export_size "${phase_manifest_path}" || true)
            expected_outer_sha256=$(release_manifest_value offline_export_sha256 "${phase_manifest_path}" || true)
            release_validate_size "${expected_outer_size}"
            [ "$(release_file_size "${outer_path}")" = "${expected_outer_size}" ] \
                || release_fail "verified offline transport size changed; refusing an implicit rebuild"
            [ "$(release_sha256 "${outer_path}")" = "${expected_outer_sha256}" ] \
                || release_fail "verified offline transport checksum changed; refusing an implicit rebuild"
            [ "$(awk '{print $1; exit}' "${checksum_path}")" = "${expected_outer_sha256}" ] \
                || release_fail "verified offline checksum sidecar changed"

            echo "Reusing verified offline release archive: ${outer_path}"
            echo "SHA-256: ${expected_outer_sha256}"
            echo "Checksum file: ${checksum_path}"
            exit 0
        fi
    fi
fi

[ ! -e "${outer_path}" ] || release_fail "offline archive already exists: ${outer_path}"
[ ! -e "${checksum_path}" ] || release_fail "offline checksum already exists: ${checksum_path}"
release_require_file "${archive_path}"
release_require_file "${manifest_path}"
manifest_format=$(release_manifest_value manifest_format "${manifest_path}" || true)
release_validate_manifest_format "${manifest_format}"
if [ "${offline_scope}" != app-update ] && [ "${manifest_format}" != 3 ]; then
    release_fail "new-host offline scopes require manifest format 3"
fi
[ "$(release_manifest_value release_version "${manifest_path}" || true)" = "${release_version}" ] \
    || release_fail "manifest release version does not match"
[ "$(release_manifest_value git_commit "${manifest_path}" || true)" = "${release_commit}" ] \
    || release_fail "manifest Git commit does not match current checkout"
[ "$(release_manifest_value platform "${manifest_path}" || true)" = "${platform}" ] \
    || release_fail "manifest platform does not match"
[ "$(release_manifest_value archive "${manifest_path}" || true)" = "${archive_name}" ] \
    || release_fail "manifest archive name does not match"
if [ "${manifest_format}" = 3 ]; then
    [ "$(release_manifest_value offline_scope "${manifest_path}" || true)" = "${offline_scope}" ] \
        || release_fail "manifest offline scope does not match requested transport scope"
    [ "$(release_manifest_value release_tag "${manifest_path}" || true)" = "${release_version}" ] \
        || release_fail "manifest release tag does not match"
    [ "$(release_manifest_value config_revision "${manifest_path}" || true)" = "${manifest_config_revision}" ] \
        || release_fail "manifest config revision does not match prepared source"
    [ "$(release_manifest_value image_count "${manifest_path}" || true)" = "${expected_image_count}" ] \
        || release_fail "manifest image count does not match offline scope"
    [ "$(release_manifest_value image_1_reference "${manifest_path}" || true)" = \
        "$(release_manifest_value image_tag "${manifest_path}" || true)" ] \
        || release_fail "manifest image reference fields do not match"
    [ "$(release_manifest_value image_1_digest "${manifest_path}" || true)" = \
        "$(release_manifest_value image_digest "${manifest_path}" || true)" ] \
        || release_fail "manifest image digest fields do not match"
    release_validate_image_id \
        "$(release_manifest_value image_1_id "${manifest_path}" || true)"
    manifest_application_platform=$(release_manifest_value image_1_platform \
        "${manifest_path}" || true)
    if [ -n "${manifest_application_platform}" ]; then
        [ "${manifest_application_platform}" = "${platform}" ] \
            || release_fail "manifest application platform does not match"
    fi
    if [ "${offline_scope}" != app-update ]; then
        [ "$(release_manifest_value image_2_role "${manifest_path}" || true)" = postgres ] \
            || release_fail "new-host scope second image must own the postgres role"
        [ "$(release_manifest_value image_2_reference "${manifest_path}" || true)" = \
            "$(release_manifest_value image_2_digest "${manifest_path}" || true)" ] \
            || release_fail "new-host scope PostgreSQL reference and digest must match"
        [ "$(release_manifest_value image_2_platform "${manifest_path}" || true)" = "${platform}" ] \
            || release_fail "new-host scope PostgreSQL platform does not match"
        manifest_postgres_digest=$(release_manifest_value image_2_digest \
            "${manifest_path}" || true)
        release_validate_digest "${manifest_postgres_digest##*@}"
        release_validate_image_id \
            "$(release_manifest_value image_2_id "${manifest_path}" || true)"
    fi
    if [ "${offline_scope}" = new-host-opensearch ]; then
        [ "$(release_manifest_value image_3_role "${manifest_path}" || true)" = opensearch ] \
            || release_fail "new-host-opensearch third image must own the opensearch role"
        [ "$(release_manifest_value image_3_reference "${manifest_path}" || true)" = \
            "$(release_manifest_value image_3_digest "${manifest_path}" || true)" ] \
            || release_fail "new-host-opensearch reference and digest must match"
        [ "$(release_manifest_value image_3_platform "${manifest_path}" || true)" = "${platform}" ] \
            || release_fail "new-host-opensearch platform does not match"
        manifest_opensearch_digest=$(release_manifest_value image_3_digest \
            "${manifest_path}" || true)
        release_validate_digest "${manifest_opensearch_digest##*@}"
        release_validate_image_id \
            "$(release_manifest_value image_3_id "${manifest_path}" || true)"
    fi
    [ "$(release_manifest_value assurance "${manifest_path}" || true)" = integrity-only ] \
        || release_fail "manifest assurance must be integrity-only"
    if [ "${source_identity_format}" = 2 ]; then
        [ "$(release_env_value APP_IMAGE_TAG "${identity_file}" || true)" = \
            "${release_version}-${platform_slug}" ] \
            || release_fail "artifact identity image tag does not match release"
        [ "$(release_manifest_value image_1_reference "${manifest_path}" || true)" = \
            "$(release_env_value DOCKER_IMAGE_PREFIX "${identity_file}" || true)/app:$(release_env_value APP_IMAGE_TAG "${identity_file}" || true)" ] \
            || release_fail "artifact identity image reference does not match manifest"
        [ "$(release_manifest_value image_1_digest "${manifest_path}" || true)" = \
            "$(release_env_value DOCKER_IMAGE_PREFIX "${identity_file}" || true)/app@$(release_env_value APP_IMAGE_DIGEST "${identity_file}" || true)" ] \
            || release_fail "artifact identity image digest does not match manifest"
        [ "$(release_manifest_value image_1_id "${manifest_path}" || true)" = \
            "$(release_env_value APP_IMAGE_ID "${identity_file}" || true)" ] \
            || release_fail "artifact identity image ID does not match manifest"
    fi
    expected_archive_size=$(release_manifest_value archive_size "${manifest_path}" || true)
    release_validate_size "${expected_archive_size}"
    [ "$(release_file_size "${archive_path}")" = "${expected_archive_size}" ] \
        || release_fail "image archive size does not match manifest"
fi
expected_archive_sha256=$(release_manifest_value archive_sha256 "${manifest_path}" || true)
[ "$(release_sha256 "${archive_path}")" = "${expected_archive_sha256}" ] \
    || release_fail "image archive checksum does not match before transport packaging"

data_archive_name=application-postgres-backup.tar
data_archive_path="${artifact_dir}/${data_archive_name}"
data_archive_sha256=
data_dump_sha256=
data_created_at=
if [ "${include_application_data}" = 1 ]; then
    data_backup_directory=${RELEASE_DATA_BACKUP_DIR:-}
    if [ -z "${data_backup_directory}" ]; then
        data_backup_output=$(
            BACKUP_COMPONENT=application-postgres \
            BACKUP_ROOT="${artifact_dir}" \
            BACKUP_CONTAINER="${RELEASE_DATA_CONTAINER:-}" \
            BACKUP_RESERVE_GB="${RELEASE_DATA_RESERVE_GB:-10}" \
            BACKUP_APPLICATION_REVISION="${release_commit}" \
                "${project_root}/docker/backup/create-postgres-backup.sh"
        )
        printf '%s\n' "${data_backup_output}"
        data_backup_directory=$(printf '%s\n' "${data_backup_output}" | awk -F': ' '$1 == "Backup created" {print substr($0, index($0, ": ") + 2)}')
        [ -n "${data_backup_directory}" ] \
            || release_fail "application PostgreSQL backup path was not reported"
    else
        data_backup_directory=$(release_resolve_path "${data_backup_directory}")
    fi

    BACKUP_DIR="${data_backup_directory}" VERIFY_CONTAINER="${RELEASE_DATA_CONTAINER:-}" \
        "${project_root}/docker/backup/verify-postgres-backup.sh"
    data_manifest_path="${data_backup_directory}/manifest.txt"
    [ "$(release_manifest_value component "${data_manifest_path}" || true)" = application-postgres ] \
        || release_fail "release data backup must contain application-postgres"
    [ "$(release_manifest_value application_revision "${data_manifest_path}" || true)" = "${release_commit}" ] \
        || release_fail "release data backup revision does not match the release commit"
    data_dump_sha256=$(release_manifest_value dump_sha256 "${data_manifest_path}" || true)
    data_created_at=$(release_manifest_value created_at "${data_manifest_path}" || true)

    data_archive_temporary=$(mktemp "${artifact_dir}/.${data_archive_name}.tmp.XXXXXX")
    cleanup_data_archive() {
        rm -f "${data_archive_temporary}"
    }
    trap cleanup_data_archive EXIT INT TERM
    tar -cf "${data_archive_temporary}" -C "${data_backup_directory}" \
        application-postgres.dump manifest.txt
    data_members=$(tar -tf "${data_archive_temporary}")
    expected_data_members=$(printf '%s\n' application-postgres.dump manifest.txt)
    [ "${data_members}" = "${expected_data_members}" ] \
        || release_fail "application PostgreSQL backup archive contains unexpected members"
    data_archive_sha256=$(release_sha256 "${data_archive_temporary}")
    mv "${data_archive_temporary}" "${data_archive_path}"
    trap - EXIT INT TERM
fi

gar_source_manifest_name=gar-source-manifest.txt
gar_source_manifest_path="${artifact_dir}/${gar_source_manifest_name}"
gar_source_manifest_sha256=
if [ "${include_gar_source}" = 1 ]; then
    gar_source_manifest_temporary=$(mktemp \
        "${artifact_dir}/.${gar_source_manifest_name}.tmp.XXXXXX")
    cleanup_gar_source_manifest() {
        rm -f "${gar_source_manifest_temporary}"
    }
    trap cleanup_gar_source_manifest EXIT INT TERM
    {
        printf '%s\n' 'gar_source_manifest_format=1'
        printf '%s\n' 'source_kind=gar-full-xml'
        printf 'version_id=%s\n' "${gar_source_version_id}"
        printf 'release_date=%s\n' "${gar_source_release_date}"
        printf 'source_url=%s\n' "${gar_source_url}"
        printf '%s\n' 'archive=gar-full.zip'
        printf 'archive_size=%s\n' "${gar_source_archive_size}"
        printf 'archive_sha256=%s\n' "${gar_source_archive_sha256}"
        printf 'acquired_at=%s\n' "${gar_source_acquired_at}"
        printf '%s\n' 'assurance=integrity-only'
    } > "${gar_source_manifest_temporary}"
    mv "${gar_source_manifest_temporary}" "${gar_source_manifest_path}"
    trap - EXIT INT TERM
    gar_source_manifest_sha256=$(release_sha256 "${gar_source_manifest_path}")
fi

bundle_name="release-geo-registry-${release_version}.bundle"
bundle_path="${artifact_dir}/${bundle_name}"
stage_dir=$(mktemp -d "${artifact_dir}/.offline-stage.XXXXXX")
bundle_temporary=$(mktemp "${artifact_dir}/.${bundle_name}.tmp.XXXXXX")
manifest_temporary=$(mktemp "${artifact_dir}/.source-manifest.bundle.tmp.XXXXXX")
outer_temporary="${outer_path}.tmp"
checksum_temporary="${checksum_path}.tmp"
verifier_dir=
outer_published=0
cleanup() {
    rm -rf "${stage_dir}"
    if [ -n "${verifier_dir}" ]; then
        rm -rf "${verifier_dir}"
    fi
    rm -f "${bundle_temporary}" "${manifest_temporary}" "${outer_temporary}" "${checksum_temporary}"
    if [ "${outer_published}" = 1 ]; then
        rm -f "${outer_path}" "${checksum_path}"
    fi
}
trap cleanup EXIT INT TERM

git -C "${project_root}" bundle create "${bundle_temporary}" \
    "refs/heads/${branch}" "refs/tags/${release_version}"

verifier_dir=$(mktemp -d "${artifact_dir}/.bundle-verifier.XXXXXX")
git init --bare --quiet "${verifier_dir}"
git -C "${verifier_dir}" bundle verify "${bundle_temporary}" >/dev/null
rm -rf "${verifier_dir}"
verifier_dir=

mv "${bundle_temporary}" "${bundle_path}"
bundle_sha256=$(release_sha256 "${bundle_path}")

awk -F= '$1 !~ /^(git_bundle|git_bundle_sha256|host_doctor|checkout_bootstrap|host_os_contract|host_os_id|host_os_version_id|host_capacity_profile|host_min_cpu|host_recommended_cpu|host_min_memory_gb|host_recommended_memory_gb|host_min_free_disk_gb|host_recommended_free_disk_gb|data_bundle|data_archive|data_archive_sha256|data_created_at|data_dump_sha256|gar_source_bundle|gar_source_archive|gar_source_archive_size|gar_source_archive_sha256|gar_source_manifest|gar_source_manifest_sha256|gar_source_version_id|gar_source_release_date|gar_source_url|gar_source_acquired_at)$/' \
    "${manifest_path}" > "${manifest_temporary}"
{
    printf 'git_bundle=%s\n' "${bundle_name}"
    printf 'git_bundle_sha256=%s\n' "${bundle_sha256}"
    printf '%s\n' 'host_doctor=HOST-CHECK.sh'
    printf '%s\n' 'checkout_bootstrap=BOOTSTRAP.sh'
    printf 'host_os_contract=%s\n' "${host_os_contract}"
    printf 'host_os_id=%s\n' "${host_os_id}"
    printf 'host_os_version_id=%s\n' "${host_os_version_id}"
    printf '%s\n' 'host_capacity_profile=postgres-prod'
    printf 'host_min_cpu=%s\n' "${host_min_cpu}"
    printf 'host_recommended_cpu=%s\n' "${host_recommended_cpu}"
    printf 'host_min_memory_gb=%s\n' "${host_min_memory_gb}"
    printf 'host_recommended_memory_gb=%s\n' "${host_recommended_memory_gb}"
    printf 'host_min_free_disk_gb=%s\n' "${host_min_free_disk_gb}"
    printf 'host_recommended_free_disk_gb=%s\n' "${host_recommended_free_disk_gb}"
    if [ "${include_application_data}" = 1 ]; then
        printf '%s\n' 'data_bundle=application-postgres'
        printf 'data_archive=%s\n' "${data_archive_name}"
        printf 'data_archive_sha256=%s\n' "${data_archive_sha256}"
        printf 'data_created_at=%s\n' "${data_created_at}"
        printf 'data_dump_sha256=%s\n' "${data_dump_sha256}"
    else
        printf '%s\n' 'data_bundle=none'
    fi
    if [ "${include_gar_source}" = 1 ]; then
        printf '%s\n' 'gar_source_bundle=gar-full-xml'
        printf '%s\n' 'gar_source_archive=gar-full.zip'
        printf 'gar_source_archive_size=%s\n' "${gar_source_archive_size}"
        printf 'gar_source_archive_sha256=%s\n' "${gar_source_archive_sha256}"
        printf 'gar_source_manifest=%s\n' "${gar_source_manifest_name}"
        printf 'gar_source_manifest_sha256=%s\n' "${gar_source_manifest_sha256}"
        printf 'gar_source_version_id=%s\n' "${gar_source_version_id}"
        printf 'gar_source_release_date=%s\n' "${gar_source_release_date}"
        printf 'gar_source_url=%s\n' "${gar_source_url}"
        printf 'gar_source_acquired_at=%s\n' "${gar_source_acquired_at}"
    else
        printf '%s\n' 'gar_source_bundle=none'
    fi
} >> "${manifest_temporary}"
mv "${manifest_temporary}" "${manifest_path}"

ln "${archive_path}" "${stage_dir}/${archive_name}"
ln "${manifest_path}" "${stage_dir}/source-manifest.txt"
ln "${bundle_path}" "${stage_dir}/${bundle_name}"
if [ "${source_identity_format}" = 2 ]; then
    ln "${identity_file}" "${stage_dir}/release-artifact.env"
fi
cp "${quick_guide_path}" "${stage_dir}/RELEASE.md"
cp "${deploy_guide_path}" "${stage_dir}/DEPLOY.md"
cp "${installer_path}" "${stage_dir}/INSTALL.sh"
cp "${host_doctor_path}" "${stage_dir}/HOST-CHECK.sh"
cp "${checkout_bootstrap_path}" "${stage_dir}/BOOTSTRAP.sh"
cp "${release_library_path}" "${stage_dir}/release-lib.sh"
cp "${shell_runtime_library_path}" "${stage_dir}/shell-runtime-lib.sh"
cp "${release_state_library_path}" "${stage_dir}/release-state-lib.sh"

if [ "${include_application_data}" = 1 ]; then
    ln "${data_archive_path}" "${stage_dir}/${data_archive_name}"
fi
if [ "${include_gar_source}" = 1 ]; then
    ln "${gar_source_manifest_path}" "${stage_dir}/${gar_source_manifest_name}"
fi

set -- "${bundle_name}" "${archive_name}"
if [ "${include_application_data}" = 1 ]; then
    set -- "$@" "${data_archive_name}"
fi
set -- "$@" source-manifest.txt
if [ "${source_identity_format}" = 2 ]; then
    set -- "$@" release-artifact.env
fi
set -- "$@" INSTALL.sh HOST-CHECK.sh BOOTSTRAP.sh release-lib.sh shell-runtime-lib.sh release-state-lib.sh
set -- "$@" RELEASE.md DEPLOY.md
if [ "${include_gar_source}" = 1 ]; then
    set -- "$@" "${gar_source_manifest_name}"
fi

offline_reserve_gb=${RELEASE_OFFLINE_RESERVE_GB:-1}
release_validate_size "${offline_reserve_gb}"
outer_directory=${outer_path%/*}
[ -d "${outer_directory}" ] \
    || release_fail "offline archive parent directory does not exist: ${outer_directory}"
required_outer_bytes=0
for offline_member in "$@"; do
    offline_member_size=$(release_file_size "${stage_dir}/${offline_member}")
    required_outer_bytes=$((required_outer_bytes + offline_member_size))
done
if [ "${include_gar_source}" = 1 ]; then
    required_outer_bytes=$((required_outer_bytes + gar_source_archive_size))
fi
reserve_outer_bytes=$((offline_reserve_gb * 1024 * 1024 * 1024))
required_outer_bytes=$((required_outer_bytes + reserve_outer_bytes))
available_outer_kb=$(df -Pk "${outer_directory}" | awk 'END {print $4}')
release_validate_size "${available_outer_kb}"
available_outer_bytes=$((available_outer_kb * 1024))
[ "${available_outer_bytes}" -ge "${required_outer_bytes}" ] \
    || release_fail "offline archive filesystem needs exact member bytes plus ${offline_reserve_gb} GiB reserve"

tar -cf "${outer_temporary}" -C "${stage_dir}" "$@"
if [ "${include_gar_source}" = 1 ]; then
    tar -rf "${outer_temporary}" -C "${gar_source_archive_path%/*}" gar-full.zip
    set -- "$@" gar-full.zip
fi

actual_members=$(tar -tf "${outer_temporary}")
expected_members=$(printf '%s\n' "$@")
[ "${actual_members}" = "${expected_members}" ] \
    || release_fail "offline archive contains an unexpected member list"

outer_sha256=$(release_sha256 "${outer_temporary}")
printf '%s  %s\n' "${outer_sha256}" "$(basename "${outer_path}")" > "${checksum_temporary}"
mv "${outer_temporary}" "${outer_path}"
outer_published=1
mv "${checksum_temporary}" "${checksum_path}"
outer_published=0
trap - EXIT INT TERM
rm -rf "${stage_dir}"

outer_size=$(release_file_size "${outer_path}")
release_phase_manifest_update "${phase_manifest_path}" \
    phase_manifest_format 2 \
    phase offline-exported \
    release_version "${release_version}" \
    platform "${platform}" \
    release_oid "${release_commit}" \
    release_config_revision "${config_revision}" \
    offline_export_state verified \
    offline_export_scope "${offline_scope}" \
    offline_export_host_os_contract "${host_os_contract}" \
    offline_export_host_os_id "${host_os_id}" \
    offline_export_host_os_version_id "${host_os_version_id}" \
    offline_export_image_count "${expected_image_count}" \
    offline_export_release_oid "${release_commit}" \
    offline_export_config_revision "${config_revision}" \
    offline_export_data_bundle "${requested_data_bundle}" \
    offline_export_gar_source_bundle "${requested_gar_source_bundle}" \
    offline_export_gar_source_sha256 "${gar_source_archive_sha256}" \
    offline_export_gar_source_version_id "${gar_source_version_id:-none}" \
    offline_export_gar_source_release_date "${gar_source_release_date:-none}" \
    offline_export_gar_source_url "${gar_source_url:-none}" \
    offline_export_gar_source_acquired_at "${gar_source_acquired_at:-none}" \
    offline_export_path "${outer_path}" \
    offline_export_size "${outer_size}" \
    offline_export_sha256 "${outer_sha256}" \
    offline_export_checksum_path "${checksum_path}" \
    offline_export_bundle "${bundle_name}" \
    offline_export_bundle_sha256 "${bundle_sha256}" \
    offline_export_manifest_sha256 "$(release_sha256 "${manifest_path}")" \
    offline_export_artifact_identity_sha256 "${artifact_identity_sha256}" \
    offline_export_verified_at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
    offline_export_verified_by "$(id -un)"

echo "Offline release archive created: ${outer_path}"
echo "Offline scope: ${offline_scope} (${expected_image_count} images)"
echo "Host OS contract: ${host_os_contract} (${host_os_id}/${host_os_version_id})"
echo "GAR source bundle: ${requested_gar_source_bundle}"
echo "Offline filesystem free bytes before assembly: ${available_outer_bytes}"
echo "SHA-256: ${outer_sha256}"
echo "Checksum file: ${checksum_path}"
