#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
project_root=$(CDPATH='' cd -- "${script_dir}/../../.." && pwd)
temporary_root=$(mktemp -d)

cleanup() {
    rm -rf -- "${temporary_root}"
}
trap cleanup EXIT HUP INT TERM

fake_bin="${temporary_root}/bin"
stage_directory="${temporary_root}/stage"
docker_root="${temporary_root}/docker-root"
docker_log="${temporary_root}/docker.log"
mkdir -p "${fake_bin}" "${stage_directory}" "${docker_root}"

case "$(uname -m)" in
    x86_64|amd64) test_platform=linux/amd64 ;;
    aarch64|arm64) test_platform=linux/arm64 ;;
    *)
        echo 'Offline host doctor test skipped: unsupported test architecture.'
        exit 0
        ;;
esac

cat > "${fake_bin}/docker" <<'EOF'
#!/bin/sh
set -eu

printf '%s\n' "$*" >> "${FAKE_DOCKER_LOG:?}"
case "$*" in
    'context show') printf '%s\n' "${FAKE_DOCKER_CONTEXT:-production}" ;;
    context\ inspect\ *) printf '%s\n' 'unix:///var/run/docker.sock' ;;
    '--version') printf '%s\n' 'Docker version 26.1.0, build test' ;;
    info\ --format\ *)
        printf '%s|%s|%s|%s|%s\n' \
            "${FAKE_DOCKER_PLATFORM:?}" '26.1.0' "${FAKE_DOCKER_ROOT:?}" \
            "${FAKE_DOCKER_CPU:-16}" "${FAKE_DOCKER_MEMORY_BYTES:-68719476736}"
        ;;
    'compose version --short') printf '%s\n' "${FAKE_COMPOSE_VERSION:-2.24.4}" ;;
    'compose config --help') printf '%s\n' 'Usage: docker compose config --hash' ;;
    *)
        echo "Unexpected Docker command: $*" >&2
        exit 1
        ;;
esac
EOF
chmod 0700 "${fake_bin}/docker"

cat > "${stage_directory}/source-manifest.txt" <<EOF
manifest_format=3
release_version=v9.9.9
release_tag=v9.9.9
platform=${test_platform}
offline_scope=new-host-opensearch
image_count=3
archive_size=1
host_doctor=HOST-CHECK.sh
checkout_bootstrap=BOOTSTRAP.sh
host_capacity_profile=postgres-prod
host_min_cpu=1
host_recommended_cpu=2
host_min_memory_gb=1
host_recommended_memory_gb=2
host_min_free_disk_gb=1
host_recommended_free_disk_gb=2
data_bundle=application-postgres
gar_source_bundle=gar-full-xml
EOF

archive_name=release-geo-registry-v9.9.9-new-host-opensearch-offline.tar
archive_path="${temporary_root}/${archive_name}"
tar -cf "${archive_path}" -C "${stage_directory}" source-manifest.txt
archive_sha256=$(sha256sum "${archive_path}" | awk '{print $1}')
printf '%s  %s\n' "${archive_sha256}" "${archive_name}" \
    > "${archive_path}.sha256"

run_doctor() {
    PATH="${fake_bin}:${PATH}" \
    FAKE_DOCKER_LOG="${docker_log}" \
    FAKE_DOCKER_PLATFORM="${test_platform}" \
    FAKE_DOCKER_ROOT="${docker_root}" \
    FAKE_DOCKER_CPU="${TEST_DOCKER_CPU:-16}" \
    FAKE_DOCKER_MEMORY_BYTES="${TEST_DOCKER_MEMORY_BYTES:-68719476736}" \
    FAKE_COMPOSE_VERSION="${TEST_COMPOSE_VERSION:-2.24.4}" \
    FAKE_DOCKER_CONTEXT="${TEST_DOCKER_CONTEXT:-production}" \
    OFFLINE_ARCHIVE_PATH="${archive_path}" \
    OFFLINE_CHECKSUM_PATH="${archive_path}.sha256" \
    OFFLINE_EXPECTED_SCOPE="${TEST_EXPECTED_SCOPE:-new-host-opensearch}" \
    OFFLINE_DELIVERY_INTENT="${TEST_DELIVERY_INTENT:-new-host-restore-and-fresh}" \
    OFFLINE_DOCKER_RESERVE_GB=0 \
    DEPLOY_EXPECTED_DOCKER_CONTEXT="${TEST_EXPECTED_CONTEXT:-production}" \
        "${project_root}/docker/release/offline-host-doctor.sh"
}

ready_output=$(run_doctor)
printf '%s\n' "${ready_output}" | grep -Fq 'status=ready'
printf '%s\n' "${ready_output}" \
    | grep -Fq 'delivery_completeness=core-with-both-data-paths'
printf '%s\n' "${ready_output}" | grep -Fq 'image_count=3'
printf '%s\n' "${ready_output}" | grep -Fq 'application_data_bundle=application-postgres'
printf '%s\n' "${ready_output}" | grep -Fq 'gar_source_bundle=gar-full-xml'
printf '%s\n' "${ready_output}" | grep -Fq 'nominatim_bundle=excluded'
printf '%s\n' "${ready_output}" | grep -Fq 'core_artifact_network_requirement=none'
printf '%s\n' "${ready_output}" | grep -Fq 'host_min_cpu=1'
printf '%s\n' "${ready_output}" | grep -Fq 'host_min_memory_gb=1'
printf '%s\n' "${ready_output}" | grep -Fq 'external_mutations=none'

if scope_output=$(TEST_EXPECTED_SCOPE=new-host-core run_doctor 2>&1); then
    echo 'Offline host doctor test failed: wrong media scope was accepted.' >&2
    exit 1
fi
printf '%s\n' "${scope_output}" | grep -Fq 'offline-scope-mismatch'

if context_output=$(TEST_EXPECTED_CONTEXT=other-target run_doctor 2>&1); then
    echo 'Offline host doctor test failed: wrong Docker context was accepted.' >&2
    exit 1
fi
printf '%s\n' "${context_output}" | grep -Fq 'docker-context-mismatch'

if compose_output=$(TEST_COMPOSE_VERSION=2.23.3 run_doctor 2>&1); then
    echo 'Offline host doctor test failed: unsupported Compose was accepted.' >&2
    exit 1
fi
printf '%s\n' "${compose_output}" | grep -Fq 'compose-version-unsupported'

if cpu_output=$(TEST_DOCKER_CPU=0 run_doctor 2>&1); then
    echo 'Offline host doctor test failed: insufficient Docker CPU was accepted.' >&2
    exit 1
fi
printf '%s\n' "${cpu_output}" | grep -Fq 'docker-cpu-insufficient'

if memory_output=$(TEST_DOCKER_MEMORY_BYTES=1 run_doctor 2>&1); then
    echo 'Offline host doctor test failed: insufficient Docker memory was accepted.' >&2
    exit 1
fi
printf '%s\n' "${memory_output}" | grep -Fq 'docker-memory-insufficient'

if intent_output=$(TEST_DELIVERY_INTENT=update run_doctor 2>&1); then
    echo 'Offline host doctor test failed: update intent accepted new-host media.' >&2
    exit 1
fi
printf '%s\n' "${intent_output}" | grep -Fq 'update-scope-required'

if grep -Eq '(^| )(build|create|load|pull|push|rm|run|start|stop|up)( |$)' \
    "${docker_log}"; then
    echo 'Offline host doctor test failed: read-only check mutated Docker.' >&2
    exit 1
fi

echo 'Offline host readiness and complete-media contract test passed.'
