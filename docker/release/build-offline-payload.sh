#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
default_project_root=$(CDPATH='' cd -- "${script_dir}/../.." && pwd)
project_root=${RELEASE_PROJECT_ROOT:-${default_project_root}}

# shellcheck disable=SC1091
. "${script_dir}/release-lib.sh"

for command_name in awk docker git grep mkdir mktemp mv sort tr wc; do
    release_require_command "${command_name}"
done

if [ "$(id -u)" -eq 0 ] || [ -n "${SUDO_USER:-}" ]; then
    release_fail "run as the release user, without sudo"
fi

source_env_file=$(release_resolve_path "${RELEASE_ENV_FILE:-${RELEASE_SOURCE_ENV_FILE:-docker/compose/prod/release.env}}")
release_require_file "${source_env_file}"
compose_file=$(release_resolve_path "${RELEASE_COMPOSE_FILE:-docker/compose/prod/compose.yaml}")
release_require_file "${compose_file}"

release_version=$(release_env_value RELEASE_VERSION "${source_env_file}" || true)
platform=${DOCKER_PLATFORM:-linux/amd64}
release_branch=${RELEASE_BRANCH:-main}
offline_scope=${RELEASE_OFFLINE_SCOPE:-app-update}

release_validate_version "${release_version}"
release_validate_platform "${platform}"
release_validate_offline_scope "${offline_scope}"

platform_slug=$(printf '%s' "${platform}" | tr / -)
artifact_dir=$(release_resolve_path "${RELEASE_ARTIFACT_DIR:-docker/data/release/${release_version}}")
identity_file=$(release_identity_file "${source_env_file}" "${artifact_dir}")
release_require_file "${identity_file}"
image_tag=$(release_env_value APP_IMAGE_TAG "${identity_file}" || true)
image_digest=$(release_env_value APP_IMAGE_DIGEST "${identity_file}" || true)
image_prefix=$(release_env_value DOCKER_IMAGE_PREFIX "${identity_file}" || true)
release_validate_digest "${image_digest}"
release_validate_prefix "${image_prefix}"
expected_tag="${release_version}-${platform_slug}"
[ "${image_tag}" = "${expected_tag}" ] \
    || release_fail "APP_IMAGE_TAG is ${image_tag}, expected ${expected_tag}"

[ -z "$(git -C "${project_root}" status --porcelain)" ] \
    || release_fail "repository must be clean before building release artifacts"
current_branch=$(git -C "${project_root}" branch --show-current)
[ "${current_branch}" = "${release_branch}" ] \
    || release_fail "release payload must be built from ${release_branch}, current branch is ${current_branch:-detached}"

tagged_image="${image_prefix}/app:${image_tag}"
exact_image="${image_prefix}/app@${image_digest}"
release_validate_registry_image "${tagged_image}" "${exact_image}" "${platform}" "${release_version}"

release_commit=$(git -C "${project_root}" rev-parse HEAD)
tag_commit=$(git -C "${project_root}" rev-parse "refs/tags/${release_version}^{commit}" 2>/dev/null || true)
release_validate_git_oid "${release_commit}"
release_validate_git_oid "${tag_commit}"
[ "${tag_commit}" = "${release_commit}" ] \
    || release_fail "annotated tag ${release_version} must point to the current commit"
[ "$(git -C "${project_root}" cat-file -t "refs/tags/${release_version}")" = tag ] \
    || release_fail "${release_version} must be an annotated tag"

application_source_commit=$(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "${exact_image}")
core_commit=$(docker image inspect --format '{{index .Config.Labels "org.geo-registry.message-bus-core.revision"}}' "${exact_image}")
worker_commit=$(docker image inspect --format '{{index .Config.Labels "org.geo-registry.message-bus-worker.revision"}}' "${exact_image}")
image_id=$(docker image inspect --format '{{.Id}}' "${exact_image}")
release_validate_git_oid "${application_source_commit}"
release_validate_git_oid "${core_commit}"
release_validate_git_oid "${worker_commit}"
release_validate_image_id "${image_id}"

image_count=1
postgres_image_reference=none
postgres_image_digest=none
postgres_image_id=none
postgres_image_platform=none
opensearch_image_reference=none
opensearch_image_digest=none
opensearch_image_id=none
opensearch_image_platform=none
if [ "${offline_scope}" != app-update ]; then
    render_env_file=$(release_resolve_path \
        "${RELEASE_RENDER_ENV_FILE:-config/prod.secrets.env.example}")
    release_require_file "${render_env_file}"
    rendered_images=$(COMPOSE_PROFILES='' docker compose \
        --env-file "${render_env_file}" \
        --env-file "${identity_file}" \
        --file "${compose_file}" \
        config --images | sort -u)
    rendered_application_count=0
    rendered_support_count=0
    for rendered_image in ${rendered_images}; do
        if [ "${rendered_image}" = "${tagged_image}" ]; then
            rendered_application_count=$((rendered_application_count + 1))
        else
            rendered_support_count=$((rendered_support_count + 1))
            postgres_image_reference=${rendered_image}
        fi
    done
    [ "${rendered_application_count}" -eq 1 ] \
        || release_fail "rendered core Compose model must contain the frozen application image"
    [ "${rendered_support_count}" -eq 1 ] \
        || release_fail "rendered core Compose model must contain exactly one non-application image"
    case "${postgres_image_reference}" in
        *@sha256:*) ;;
        *) release_fail "rendered PostgreSQL image must use an exact sha256 digest" ;;
    esac
    postgres_image_digest=${postgres_image_reference}
    release_validate_digest "${postgres_image_digest##*@}"
    postgres_image_id=$(docker image inspect --format '{{.Id}}' \
        "${postgres_image_reference}" 2>/dev/null || true)
    postgres_image_platform=$(docker image inspect \
        --format '{{.Os}}/{{.Architecture}}' \
        "${postgres_image_reference}" 2>/dev/null || true)
    release_validate_image_id "${postgres_image_id}"
    [ "${postgres_image_platform}" = "${platform}" ] \
        || release_fail "PostgreSQL image platform is ${postgres_image_platform:-unavailable}, expected ${platform}"
    image_count=2
fi
if [ "${offline_scope}" = new-host-opensearch ]; then
    rendered_profile_images=$(COMPOSE_PROFILES=opensearch docker compose \
        --env-file "${render_env_file}" \
        --env-file "${identity_file}" \
        --file "${compose_file}" \
        config --images | sort -u)
    rendered_profile_application_count=0
    rendered_profile_postgres_count=0
    rendered_opensearch_count=0
    for rendered_profile_image in ${rendered_profile_images}; do
        if [ "${rendered_profile_image}" = "${tagged_image}" ]; then
            rendered_profile_application_count=$((rendered_profile_application_count + 1))
        elif [ "${rendered_profile_image}" = "${postgres_image_reference}" ]; then
            rendered_profile_postgres_count=$((rendered_profile_postgres_count + 1))
        else
            rendered_opensearch_count=$((rendered_opensearch_count + 1))
            opensearch_image_reference=${rendered_profile_image}
        fi
    done
    [ "${rendered_profile_application_count}" -eq 1 ] \
        || release_fail "rendered OpenSearch Compose profile must contain the frozen application image"
    [ "${rendered_profile_postgres_count}" -eq 1 ] \
        || release_fail "rendered OpenSearch Compose profile must contain the frozen PostgreSQL image"
    [ "${rendered_opensearch_count}" -eq 1 ] \
        || release_fail "rendered OpenSearch Compose profile must contain exactly one additional image"
    case "${opensearch_image_reference}" in
        *@sha256:*) ;;
        *) release_fail "rendered OpenSearch image must use an exact sha256 digest" ;;
    esac
    opensearch_image_digest=${opensearch_image_reference}
    release_validate_digest "${opensearch_image_digest##*@}"
    opensearch_image_id=$(docker image inspect --format '{{.Id}}' \
        "${opensearch_image_reference}" 2>/dev/null || true)
    opensearch_image_platform=$(docker image inspect \
        --format '{{.Os}}/{{.Architecture}}' \
        "${opensearch_image_reference}" 2>/dev/null || true)
    release_validate_image_id "${opensearch_image_id}"
    [ "${opensearch_image_platform}" = "${platform}" ] \
        || release_fail "OpenSearch image platform is ${opensearch_image_platform:-unavailable}, expected ${platform}"
    image_count=3
fi

git -C "${project_root}" cat-file -e "${application_source_commit}^{commit}" 2>/dev/null \
    || release_fail "image source revision is not available in the application repository"
source_identity_format=$(release_source_identity_format "${source_env_file}")
if [ "${source_identity_format}" = 2 ]; then
    release_validate_prepared_source_files "${source_env_file}" "${compose_file}"
    [ "${application_source_commit}" = "${release_commit}" ] \
        || release_fail "prepared release image source must equal the tagged release commit"
elif [ "${application_source_commit}" != "${release_commit}" ]; then
    release_changed_files=$(git -C "${project_root}" diff --name-only "${application_source_commit}" "${release_commit}")
    expected_release_files=$(printf '%s\n' docker/compose/prod/compose.yaml docker/compose/prod/release.env)
    case "${release_changed_files}" in
        docker/compose/prod/release.env|"${expected_release_files}") ;;
        *) release_fail "release commit differs from image source beyond the frozen release identity" ;;
    esac
fi
archive_name="source-${platform_slug}.tar"
archive_path="${artifact_dir}/${archive_name}"
manifest_path="${artifact_dir}/source-manifest.txt"
phase_manifest_path="${artifact_dir}/phase-manifest.txt"
mkdir -p "${artifact_dir}"
release_acquire_output_lock \
    "${artifact_dir}/.release-${platform_slug}.lock" \
    build-offline-payload "${release_version}" "${platform}"

config_revision=$(release_config_revision \
    "${compose_file}" "${source_env_file}")
if [ "${source_identity_format}" = 2 ]; then
    manifest_config_revision=${config_revision}
else
    manifest_config_revision=${release_commit}
fi
release_validate_artifact_identity \
    "${identity_file}" "${release_version}" "${platform}" \
    "${release_commit}" "${config_revision}" "${image_id}"
if [ -f "${phase_manifest_path}" ]; then
    phase_manifest_format=$(release_manifest_value phase_manifest_format "${phase_manifest_path}" || true)
    release_validate_phase_manifest_format "${phase_manifest_format}"
    if [ "${phase_manifest_format}" = 2 ]; then
        release_phase_manifest_expect "${phase_manifest_path}" release_version "${release_version}"
        release_phase_manifest_expect "${phase_manifest_path}" platform "${platform}"
        if [ "$(release_manifest_value built_state "${phase_manifest_path}" || true)" = verified ]; then
            release_phase_manifest_expect "${phase_manifest_path}" built_source_oid "${application_source_commit}"
            release_phase_manifest_expect "${phase_manifest_path}" built_image_reference "${tagged_image}"
            release_phase_manifest_expect "${phase_manifest_path}" built_image_digest "${exact_image}"
            release_phase_manifest_expect "${phase_manifest_path}" built_image_id "${image_id}"
        fi
        if [ "$(release_manifest_value frozen_state "${phase_manifest_path}" || true)" = verified ]; then
            release_phase_manifest_expect "${phase_manifest_path}" frozen_source_oid "${application_source_commit}"
            release_phase_manifest_expect "${phase_manifest_path}" frozen_config_revision "${config_revision}"
            release_phase_manifest_expect "${phase_manifest_path}" frozen_image_reference "${tagged_image}"
            release_phase_manifest_expect "${phase_manifest_path}" frozen_image_digest "${exact_image}"
        fi
        if [ "$(release_manifest_value offline_payload_state "${phase_manifest_path}" || true)" = verified ]; then
            release_phase_manifest_expect "${phase_manifest_path}" offline_payload_scope "${offline_scope}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_payload_image_count "${image_count}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_payload_postgres_image_reference "${postgres_image_reference}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_payload_postgres_image_id "${postgres_image_id}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_payload_release_oid "${release_commit}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_payload_config_revision "${config_revision}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_payload_image_reference "${tagged_image}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_payload_image_digest "${exact_image}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_payload_image_id "${image_id}"
            release_phase_manifest_expect "${phase_manifest_path}" offline_payload_archive "${archive_name}"
            release_require_file "${archive_path}"
            release_require_file "${manifest_path}"
            expected_archive_size=$(release_manifest_value offline_payload_archive_size "${phase_manifest_path}" || true)
            expected_archive_sha256=$(release_manifest_value offline_payload_archive_sha256 "${phase_manifest_path}" || true)
            release_validate_size "${expected_archive_size}"
            [ "$(release_file_size "${archive_path}")" = "${expected_archive_size}" ] \
                || release_fail "verified offline payload size changed; refusing an implicit rebuild"
            [ "$(release_sha256 "${archive_path}")" = "${expected_archive_sha256}" ] \
                || release_fail "verified offline payload checksum changed; refusing an implicit rebuild"
            [ "$(release_manifest_value git_commit "${manifest_path}" || true)" = "${release_commit}" ] \
                || release_fail "verified offline payload manifest commit changed"
            [ "$(release_manifest_value offline_scope "${manifest_path}" || true)" = "${offline_scope}" ] \
                || release_fail "verified offline payload manifest scope changed"
            [ "$(release_manifest_value image_1_id "${manifest_path}" || true)" = "${image_id}" ] \
                || release_fail "verified offline payload manifest image ID changed"
            [ "$(release_manifest_value image_1_platform "${manifest_path}" || true)" = "${platform}" ] \
                || release_fail "verified offline payload application platform changed"
            [ "$(release_manifest_value image_count "${manifest_path}" || true)" = "${image_count}" ] \
                || release_fail "verified offline payload manifest image count changed"
            if [ "${offline_scope}" != app-update ]; then
                [ "$(release_manifest_value image_2_reference "${manifest_path}" || true)" = "${postgres_image_reference}" ] \
                    || release_fail "verified offline payload PostgreSQL reference changed"
                [ "$(release_manifest_value image_2_id "${manifest_path}" || true)" = "${postgres_image_id}" ] \
                    || release_fail "verified offline payload PostgreSQL image ID changed"
                [ "$(release_manifest_value image_2_platform "${manifest_path}" || true)" = "${postgres_image_platform}" ] \
                    || release_fail "verified offline payload PostgreSQL platform changed"
            fi
            if [ "${offline_scope}" = new-host-opensearch ]; then
                [ "$(release_manifest_value image_3_reference "${manifest_path}" || true)" = "${opensearch_image_reference}" ] \
                    || release_fail "verified offline payload OpenSearch reference changed"
                [ "$(release_manifest_value image_3_id "${manifest_path}" || true)" = "${opensearch_image_id}" ] \
                    || release_fail "verified offline payload OpenSearch image ID changed"
                [ "$(release_manifest_value image_3_platform "${manifest_path}" || true)" = "${opensearch_image_platform}" ] \
                    || release_fail "verified offline payload OpenSearch platform changed"
            fi

            echo "Reusing verified offline image payload: ${archive_path}"
            echo "Manifest: ${manifest_path}"
            echo "Archive SHA-256: ${expected_archive_sha256}"
            exit 0
        fi
    fi
fi

archive_temporary=$(mktemp "${artifact_dir}/.${archive_name}.tmp.XXXXXX")
manifest_temporary=$(mktemp "${artifact_dir}/.source-manifest.tmp.XXXXXX")
cleanup() {
    rm -f "${archive_temporary}" "${manifest_temporary}"
}
trap cleanup EXIT INT TERM

set -- docker save --output "${archive_temporary}" "${tagged_image}"
if [ "${offline_scope}" != app-update ]; then
    set -- "$@" "${postgres_image_reference}"
fi
if [ "${offline_scope}" = new-host-opensearch ]; then
    set -- "$@" "${opensearch_image_reference}"
fi
"$@"
archive_sha256=$(release_sha256 "${archive_temporary}")
archive_size=$(release_file_size "${archive_temporary}")
mv "${archive_temporary}" "${archive_path}"

{
    printf '%s\n' 'manifest_format=3'
    printf 'offline_scope=%s\n' "${offline_scope}"
    printf 'release_tag=%s\n' "${release_version}"
    printf 'release_version=%s\n' "${release_version}"
    printf 'git_commit=%s\n' "${release_commit}"
    printf 'config_revision=%s\n' "${manifest_config_revision}"
    printf 'application_source_commit=%s\n' "${application_source_commit}"
    printf 'message_bus_core_commit=%s\n' "${core_commit}"
    printf 'message_bus_worker_commit=%s\n' "${worker_commit}"
    printf 'platform=%s\n' "${platform}"
    printf 'platform_slug=%s\n' "${platform_slug}"
    printf 'archive=%s\n' "${archive_name}"
    printf 'archive_size=%s\n' "${archive_size}"
    printf 'archive_sha256=%s\n' "${archive_sha256}"
    printf 'image_count=%s\n' "${image_count}"
    printf '%s\n' 'image_1_role=application'
    printf 'image_1_reference=%s\n' "${tagged_image}"
    printf 'image_1_digest=%s\n' "${exact_image}"
    printf 'image_1_id=%s\n' "${image_id}"
    printf 'image_1_platform=%s\n' "${platform}"
    if [ "${offline_scope}" != app-update ]; then
        printf '%s\n' 'image_2_role=postgres'
        printf 'image_2_reference=%s\n' "${postgres_image_reference}"
        printf 'image_2_digest=%s\n' "${postgres_image_digest}"
        printf 'image_2_id=%s\n' "${postgres_image_id}"
        printf 'image_2_platform=%s\n' "${postgres_image_platform}"
    fi
    if [ "${offline_scope}" = new-host-opensearch ]; then
        printf '%s\n' 'image_3_role=opensearch'
        printf 'image_3_reference=%s\n' "${opensearch_image_reference}"
        printf 'image_3_digest=%s\n' "${opensearch_image_digest}"
        printf 'image_3_id=%s\n' "${opensearch_image_id}"
        printf 'image_3_platform=%s\n' "${opensearch_image_platform}"
    fi
    printf 'image_tag=%s\n' "${tagged_image}"
    printf 'image_digest=%s\n' "${exact_image}"
    printf '%s\n' 'assurance=integrity-only'
} > "${manifest_temporary}"

mv "${manifest_temporary}" "${manifest_path}"
trap - EXIT INT TERM

release_phase_manifest_update "${phase_manifest_path}" \
    phase_manifest_format 2 \
    phase offline-payload \
    release_version "${release_version}" \
    platform "${platform}" \
    release_oid "${release_commit}" \
    release_config_revision "${config_revision}" \
    application_source_oid "${application_source_commit}" \
    offline_payload_state verified \
    offline_payload_scope "${offline_scope}" \
    offline_payload_image_count "${image_count}" \
    offline_payload_postgres_image_reference "${postgres_image_reference}" \
    offline_payload_postgres_image_id "${postgres_image_id}" \
    offline_payload_release_oid "${release_commit}" \
    offline_payload_config_revision "${config_revision}" \
    offline_payload_image_reference "${tagged_image}" \
    offline_payload_image_digest "${exact_image}" \
    offline_payload_image_id "${image_id}" \
    offline_payload_archive "${archive_name}" \
    offline_payload_archive_size "${archive_size}" \
    offline_payload_archive_sha256 "${archive_sha256}" \
    offline_payload_assurance integrity-only \
    offline_payload_verified_at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
    offline_payload_verified_by "$(id -un)"

echo "Offline image payload created: ${archive_path}"
echo "Offline scope: ${offline_scope} (${image_count} images)"
echo "Manifest: ${manifest_path}"
echo "Archive SHA-256: ${archive_sha256}"
