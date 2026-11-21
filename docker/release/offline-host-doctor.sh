#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)

missing_commands=
for command_name in awk basename cat chmod cmp cp curl date df docker find flock \
    git grep id make mkdir mktemp mv openssl readlink realpath rm sed sha256sum \
    sort ss ssh-keygen tar tr uname unzip wc; do
    if ! command -v "${command_name}" >/dev/null 2>&1; then
        if [ -z "${missing_commands}" ]; then
            missing_commands=${command_name}
        else
            missing_commands="${missing_commands},${command_name}"
        fi
    fi
done

if [ -n "${missing_commands}" ]; then
    echo 'Offline host doctor (read-only)'
    echo 'status=blocked'
    echo "missing_commands=${missing_commands}"
    echo 'blockers=host-commands-missing'
    echo 'external_mutations=none'
    exit 1
fi

# shellcheck disable=SC1091
. "${script_dir}/release-lib.sh"

blockers=
add_blocker() {
    if [ -z "${blockers}" ]; then
        blockers=$1
    else
        blockers="${blockers},$1"
    fi
}

field() {
    printf '%s=%s\n' "$1" "$2"
}

normalize_platform() {
    case "$1" in
        linux/amd64|linux/x86_64) printf '%s\n' 'linux/amd64' ;;
        linux/arm64|linux/aarch64) printf '%s\n' 'linux/arm64' ;;
        *) return 1 ;;
    esac
}

sanitize_endpoint() {
    endpoint=$1
    case "${endpoint}" in
        *://*@*)
            scheme=${endpoint%%://*}
            endpoint_host=${endpoint#*://}
            endpoint_host=${endpoint_host#*@}
            printf '%s://%s\n' "${scheme}" "${endpoint_host}"
            ;;
        *) printf '%s\n' "${endpoint}" ;;
    esac
}

version_at_least() {
    awk -v actual="$1" -v required="$2" 'BEGIN {
        actual_count = split(actual, actual_parts, ".")
        required_count = split(required, required_parts, ".")
        if (actual_count < 2 || required_count < 2) {
            exit 1
        }
        for (part_index = 1; part_index <= 3; part_index++) {
            if (actual_parts[part_index] == "") actual_parts[part_index] = 0
            if (required_parts[part_index] == "") required_parts[part_index] = 0
            if (actual_parts[part_index] !~ /^[0-9]+$/ || required_parts[part_index] !~ /^[0-9]+$/) {
                exit 1
            }
            if ((actual_parts[part_index] + 0) > (required_parts[part_index] + 0)) exit 0
            if ((actual_parts[part_index] + 0) < (required_parts[part_index] + 0)) exit 1
        }
        exit 0
    }'
}

os_release_value() {
    os_release_key=$1
    os_release_file=$2
    awk -F= -v key="${os_release_key}" '
        BEGIN { single_quote = sprintf("%c", 39) }
        $1 == key {
            value = substr($0, index($0, "=") + 1)
            first = substr(value, 1, 1)
            last = substr(value, length(value), 1)
            if (length(value) >= 2 \
                && ((first == "\"" && last == "\"") \
                    || (first == single_quote && last == single_quote))) {
                value = substr(value, 2, length(value) - 2)
            }
            print value
            found = 1
            exit
        }
        END { if (!found) exit 1 }
    ' "${os_release_file}"
}

archive_path=${OFFLINE_ARCHIVE_PATH:-}
checksum_path=${OFFLINE_CHECKSUM_PATH:-${archive_path}.sha256}
expected_scope=${OFFLINE_EXPECTED_SCOPE:-}
delivery_intent=${OFFLINE_DELIVERY_INTENT:-}
expected_context=${DEPLOY_EXPECTED_DOCKER_CONTEXT:-}
docker_reserve_gb=${OFFLINE_DOCKER_RESERVE_GB:-1}

case "${archive_path}" in
    /*) ;;
    *) release_fail 'OFFLINE_ARCHIVE_PATH must be an absolute path' ;;
esac
case "${checksum_path}" in
    /*) ;;
    *) release_fail 'OFFLINE_CHECKSUM_PATH must be an absolute path' ;;
esac
release_require_file "${archive_path}"
release_require_file "${checksum_path}"
release_validate_size "${docker_reserve_gb}"

case "${expected_scope}" in
    app-update|new-host-core|new-host-opensearch) ;;
    '') add_blocker expected-scope-missing ;;
    *) add_blocker expected-scope-invalid ;;
esac
case "${delivery_intent}" in
    update|new-host-restore|new-host-fresh|new-host-restore-and-fresh) ;;
    '') add_blocker delivery-intent-missing ;;
    *) add_blocker delivery-intent-invalid ;;
esac
case "${expected_context}" in
    '') add_blocker expected-context-missing ;;
    *[!0-9A-Za-z._-]*|[!0-9A-Za-z]*) add_blocker expected-context-invalid ;;
esac

manifest_path=$(mktemp)
cleanup() {
    rm -f -- "${manifest_path}"
}
trap cleanup EXIT HUP INT TERM

[ "$(wc -l < "${checksum_path}" | tr -d '[:space:]')" = 1 ] \
    || release_fail 'offline checksum sidecar must contain exactly one line'
[ "$(awk 'NR == 1 {print NF}' "${checksum_path}")" = 2 ] \
    || release_fail 'offline checksum sidecar must contain checksum and archive name'
expected_outer_sha256=$(awk 'NR == 1 {print $1}' "${checksum_path}")
expected_outer_name=$(awk 'NR == 1 {print $2}' "${checksum_path}")
release_validate_sha256 "${expected_outer_sha256}"
[ "${expected_outer_name}" = "$(basename "${archive_path}")" ] \
    || release_fail 'offline checksum sidecar names a different archive'
[ "$(release_sha256 "${archive_path}")" = "${expected_outer_sha256}" ] \
    || release_fail 'offline transport archive checksum does not match'

tar -xOf "${archive_path}" source-manifest.txt > "${manifest_path}" 2>/dev/null \
    || release_fail 'offline transport does not contain a readable source-manifest.txt'
[ "$(release_manifest_value manifest_format "${manifest_path}" || true)" = 3 ] \
    || release_fail 'offline host doctor requires manifest format 3'
release_version=$(release_manifest_value release_version "${manifest_path}" || true)
release_validate_version "${release_version}"
platform=$(release_manifest_value platform "${manifest_path}" || true)
release_validate_platform "${platform}"
offline_scope=$(release_manifest_value offline_scope "${manifest_path}" || true)
release_validate_offline_scope "${offline_scope}"
image_count=$(release_manifest_value image_count "${manifest_path}" || true)
release_validate_size "${image_count}"
data_bundle=$(release_manifest_value data_bundle "${manifest_path}" || true)
gar_source_bundle=$(release_manifest_value gar_source_bundle "${manifest_path}" || true)
host_doctor=$(release_manifest_value host_doctor "${manifest_path}" || true)
docker_archive_size=$(release_manifest_value archive_size "${manifest_path}" || true)
release_validate_size "${docker_archive_size}"
[ "${host_doctor}" = HOST-CHECK.sh ] || add_blocker host-doctor-capability-missing
checkout_bootstrap=$(release_manifest_value checkout_bootstrap \
    "${manifest_path}" || true)
[ "${checkout_bootstrap}" = BOOTSTRAP.sh ] \
    || add_blocker checkout-bootstrap-capability-missing
host_os_contract=$(release_manifest_value host_os_contract \
    "${manifest_path}" || true)
release_host_os_id=$(release_manifest_value host_os_id "${manifest_path}" || true)
release_host_os_version_id=$(release_manifest_value host_os_version_id \
    "${manifest_path}" || true)
case "${offline_scope}:${host_os_contract}" in
    app-update:preprovisioned)
        [ "${release_host_os_id}:${release_host_os_version_id}" = none:none ] \
            || add_blocker host-os-contract-invalid
        ;;
    new-host-core:exact-os-release|new-host-opensearch:exact-os-release)
        release_validate_host_os_id "${release_host_os_id}"
        release_validate_host_os_version_id "${release_host_os_version_id}"
        ;;
    *) add_blocker host-os-contract-invalid ;;
esac
host_capacity_profile=$(release_manifest_value host_capacity_profile \
    "${manifest_path}" || true)
[ "${host_capacity_profile}" = postgres-prod ] \
    || add_blocker host-capacity-profile-invalid
host_min_cpu=$(release_manifest_value host_min_cpu "${manifest_path}" || true)
host_recommended_cpu=$(release_manifest_value host_recommended_cpu \
    "${manifest_path}" || true)
host_min_memory_gb=$(release_manifest_value host_min_memory_gb \
    "${manifest_path}" || true)
host_recommended_memory_gb=$(release_manifest_value host_recommended_memory_gb \
    "${manifest_path}" || true)
host_min_free_disk_gb=$(release_manifest_value host_min_free_disk_gb \
    "${manifest_path}" || true)
host_recommended_free_disk_gb=$(release_manifest_value host_recommended_free_disk_gb \
    "${manifest_path}" || true)
for host_capacity_value in \
    "${host_min_cpu}" "${host_recommended_cpu}" \
    "${host_min_memory_gb}" "${host_recommended_memory_gb}" \
    "${host_min_free_disk_gb}" "${host_recommended_free_disk_gb}"
do
    release_validate_size "${host_capacity_value}"
    [ "${host_capacity_value}" -gt 0 ] \
        || release_fail 'host capacity values must be positive integers'
done

case "${offline_scope}" in
    app-update) expected_image_count=1 ;;
    new-host-core) expected_image_count=2 ;;
    new-host-opensearch) expected_image_count=3 ;;
esac
[ "${image_count}" -eq "${expected_image_count}" ] \
    || add_blocker scope-image-count-mismatch
if [ -n "${expected_scope}" ] && [ "${offline_scope}" != "${expected_scope}" ]; then
    add_blocker offline-scope-mismatch
fi

case "${data_bundle}" in
    none|application-postgres) ;;
    *) add_blocker application-data-bundle-invalid ;;
esac
case "${gar_source_bundle}" in
    none|gar-full-xml) ;;
    *) add_blocker gar-source-bundle-invalid ;;
esac

delivery_completeness=unclassified
case "${delivery_intent}" in
    update)
        delivery_completeness=application-update
        [ "${offline_scope}" = app-update ] || add_blocker update-scope-required
        ;;
    new-host-restore)
        delivery_completeness=core-with-restorable-data
        case "${offline_scope}" in
            new-host-core|new-host-opensearch) ;;
            *) add_blocker new-host-scope-required ;;
        esac
        [ "${data_bundle}" = application-postgres ] \
            || add_blocker application-backup-required
        ;;
    new-host-fresh)
        delivery_completeness=core-with-fresh-source
        case "${offline_scope}" in
            new-host-core|new-host-opensearch) ;;
            *) add_blocker new-host-scope-required ;;
        esac
        [ "${gar_source_bundle}" = gar-full-xml ] \
            || add_blocker gar-source-required
        ;;
    new-host-restore-and-fresh)
        delivery_completeness=core-with-both-data-paths
        case "${offline_scope}" in
            new-host-core|new-host-opensearch) ;;
            *) add_blocker new-host-scope-required ;;
        esac
        [ "${data_bundle}" = application-postgres ] \
            || add_blocker application-backup-required
        [ "${gar_source_bundle}" = gar-full-xml ] \
            || add_blocker gar-source-required
        ;;
esac

host_os=$(uname -s 2>/dev/null || true)
[ "${host_os}" = Linux ] || add_blocker host-os-unsupported
host_os_release_path=unavailable
host_os_id=unavailable
host_os_version_id=unavailable
if [ -r /etc/os-release ]; then
    host_os_release_path=/etc/os-release
elif [ -r /usr/lib/os-release ]; then
    host_os_release_path=/usr/lib/os-release
fi
if [ "${host_os_release_path}" = unavailable ]; then
    if [ "${host_os_contract}" = exact-os-release ]; then
        add_blocker host-os-release-unavailable
    fi
else
    host_os_id=$(os_release_value ID "${host_os_release_path}" || true)
    host_os_version_id=$(os_release_value VERSION_ID \
        "${host_os_release_path}" || true)
    case "${host_os_id}" in
        '')
            host_os_id=unavailable
            if [ "${host_os_contract}" = exact-os-release ]; then
                add_blocker host-os-id-unavailable
            fi
            ;;
        *)
            if [ "${host_os_contract}" = exact-os-release ]; then
                release_validate_host_os_id "${host_os_id}"
            fi
            ;;
    esac
    case "${host_os_version_id}" in
        '')
            host_os_version_id=unavailable
            if [ "${host_os_contract}" = exact-os-release ]; then
                add_blocker host-os-version-id-unavailable
            fi
            ;;
        *)
            if [ "${host_os_contract}" = exact-os-release ]; then
                release_validate_host_os_version_id "${host_os_version_id}"
            fi
            ;;
    esac
fi
if [ "${host_os_contract}" = exact-os-release ]; then
    [ "${host_os_id}" = "${release_host_os_id}" ] \
        || add_blocker host-os-id-mismatch
    [ "${host_os_version_id}" = "${release_host_os_version_id}" ] \
        || add_blocker host-os-version-id-mismatch
fi

current_context=$(docker context show 2>/dev/null || true)
if [ -z "${current_context}" ]; then
    current_context=unavailable
    add_blocker docker-context-unavailable
elif [ -n "${expected_context}" ] && [ "${current_context}" != "${expected_context}" ]; then
    add_blocker docker-context-mismatch
fi
context_endpoint=unavailable
if [ "${current_context}" != unavailable ]; then
    raw_context_endpoint=$(docker context inspect "${current_context}" \
        --format '{{(index .Endpoints "docker").Host}}' 2>/dev/null || true)
    if [ -z "${raw_context_endpoint}" ]; then
        add_blocker docker-context-endpoint-unavailable
    else
        context_endpoint=$(sanitize_endpoint "${raw_context_endpoint}")
        case "${raw_context_endpoint}" in
            unix:///*) ;;
            *) add_blocker docker-context-not-local ;;
        esac
    fi
fi

docker_client=$(docker --version 2>/dev/null | sed 's/,.*//' || true)
if [ -z "${docker_client}" ]; then
    docker_client=unavailable
    add_blocker docker-client-unavailable
fi

engine_info=$(docker info \
    --format '{{.OSType}}/{{.Architecture}}|{{.ServerVersion}}|{{.DockerRootDir}}|{{.NCPU}}|{{.MemTotal}}' \
    2>/dev/null || true)
host_platform=unavailable
docker_server=unavailable
docker_root=unavailable
docker_cpu=unavailable
docker_memory_bytes=unavailable
docker_available_bytes=unavailable
docker_image_required_bytes=$((docker_archive_size + docker_reserve_gb * 1024 * 1024 * 1024))
docker_capacity_required_bytes=$((host_min_free_disk_gb * 1024 * 1024 * 1024))
docker_required_bytes=${docker_image_required_bytes}
if [ "${docker_capacity_required_bytes}" -gt "${docker_required_bytes}" ]; then
    docker_required_bytes=${docker_capacity_required_bytes}
fi
if [ -n "${engine_info}" ]; then
    IFS='|' read -r discovered_platform docker_server docker_root docker_cpu \
        docker_memory_bytes <<EOF
${engine_info}
EOF
    if host_platform=$(normalize_platform "${discovered_platform}"); then
        [ "${host_platform}" = "${platform}" ] || add_blocker docker-platform-mismatch
    else
        host_platform=unsupported
        add_blocker docker-host-platform-unsupported
    fi
    [ -n "${docker_server}" ] || add_blocker docker-server-version-unavailable
    case "${docker_cpu}" in
        ''|*[!0-9]*) add_blocker docker-cpu-unavailable ;;
        *)
            [ "${docker_cpu}" -ge "${host_min_cpu}" ] \
                || add_blocker docker-cpu-insufficient
            ;;
    esac
    case "${docker_memory_bytes}" in
        ''|*[!0-9]*) add_blocker docker-memory-unavailable ;;
        *)
            [ "${docker_memory_bytes}" -ge \
                "$((host_min_memory_gb * 1024 * 1024 * 1024))" ] \
                || add_blocker docker-memory-insufficient
            ;;
    esac
    if [ -n "${docker_root}" ] && docker_available_kb=$(df -Pk "${docker_root}" \
        2>/dev/null | awk 'END {print $4}'); then
        if printf '%s\n' "${docker_available_kb}" | grep -Eq '^[0-9]+$'; then
            docker_available_bytes=$((docker_available_kb * 1024))
            [ "${docker_available_bytes}" -ge "${docker_required_bytes}" ] \
                || add_blocker docker-storage-insufficient
        else
            add_blocker docker-storage-unavailable
        fi
    else
        add_blocker docker-storage-unavailable
    fi
else
    add_blocker docker-engine-unavailable
fi

minimum_compose_version=2.24.4
compose_version=$(docker compose version --short 2>/dev/null || true)
compose_version=${compose_version#v}
if [ -z "${compose_version}" ]; then
    compose_version=unavailable
    add_blocker compose-unavailable
elif ! version_at_least "${compose_version}" "${minimum_compose_version}"; then
    add_blocker compose-version-unsupported
fi
compose_hash_capability=unavailable
compose_config_help=$(docker compose config --help 2>/dev/null || true)
if printf '%s\n' "${compose_config_help}" | grep -Fq -- '--hash'; then
    compose_hash_capability=available
else
    add_blocker compose-hash-unavailable
fi

doctor_status=ready
if [ -n "${blockers}" ]; then
    doctor_status=blocked
else
    blockers=none
fi

case "${offline_scope}" in
    app-update) artifact_network_requirement=preexisting-support-images-required ;;
    new-host-core|new-host-opensearch) artifact_network_requirement=none ;;
esac

echo 'Offline host doctor (read-only)'
field status "${doctor_status}"
field release_version "${release_version}"
field offline_scope "${offline_scope}"
field expected_scope "${expected_scope:-unset}"
field delivery_intent "${delivery_intent:-unset}"
field delivery_completeness "${delivery_completeness}"
field checkout_bootstrap "${checkout_bootstrap:-unavailable}"
field image_count "${image_count}"
field application_data_bundle "${data_bundle}"
field gar_source_bundle "${gar_source_bundle}"
field opensearch_index 'rebuild-from-postgresql'
field nominatim_bundle excluded
field core_artifact_network_requirement "${artifact_network_requirement}"
field host_os "${host_os:-unavailable}"
field host_os_release_path "${host_os_release_path}"
field host_os_id "${host_os_id}"
field host_os_version_id "${host_os_version_id}"
field release_host_os_contract "${host_os_contract:-unavailable}"
field release_host_os_id "${release_host_os_id:-unavailable}"
field release_host_os_version_id "${release_host_os_version_id:-unavailable}"
field host_platform "${host_platform}"
field release_platform "${platform}"
field expected_docker_context "${expected_context:-unset}"
field docker_context "${current_context}"
field docker_context_endpoint "${context_endpoint}"
field docker_client "${docker_client}"
field docker_server "${docker_server:-unavailable}"
field compose_version "${compose_version}"
field compose_minimum "${minimum_compose_version}"
field compose_hash_capability "${compose_hash_capability}"
field host_capacity_profile "${host_capacity_profile}"
field host_min_cpu "${host_min_cpu}"
field host_recommended_cpu "${host_recommended_cpu}"
field host_min_memory_gb "${host_min_memory_gb}"
field host_recommended_memory_gb "${host_recommended_memory_gb}"
field host_min_free_disk_gb "${host_min_free_disk_gb}"
field host_recommended_free_disk_gb "${host_recommended_free_disk_gb}"
field docker_cpu "${docker_cpu}"
field docker_memory_bytes "${docker_memory_bytes}"
field docker_root "${docker_root:-unavailable}"
field docker_archive_bytes "${docker_archive_size}"
field docker_reserve_gb "${docker_reserve_gb}"
field docker_image_required_bytes "${docker_image_required_bytes}"
field docker_required_bytes "${docker_required_bytes}"
field docker_available_bytes "${docker_available_bytes}"
field transport_checksum verified
field blockers "${blockers}"
field external_mutations none
field last_safe_abort before-install

if [ "${doctor_status}" != ready ]; then
    echo 'Offline host doctor is blocked; no target state was changed.' >&2
    exit 1
fi
