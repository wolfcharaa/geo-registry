#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
project_root=$(CDPATH='' cd -- "${script_dir}/../../.." && pwd)
temporary_root=$(mktemp -d)

cleanup() {
    rm -rf -- "${temporary_root}"
}
trap cleanup EXIT HUP INT TERM

state_root="${temporary_root}/deployment-state"
evidence_directory="${state_root}/moscow-rehearsal/recovery-rehearsals"
backup_directory="${temporary_root}/application-postgres-backup"
mkdir -p "${backup_directory}"
dd if=/dev/zero of="${backup_directory}/application-postgres.dump" \
    bs=1024 count=1 status=none
backup_sha256=$(sha256sum "${backup_directory}/application-postgres.dump" \
    | awk '{print $1}')
cat > "${backup_directory}/manifest.txt" <<EOF
format=geo-registry-postgres-backup-v1
created_at=2026-11-20T12:00:00Z
component=application-postgres
application_revision=dddddddddddddddddddddddddddddddddddddddd
dump_file=application-postgres.dump
dump_bytes=1024
dump_sha256=${backup_sha256}
EOF
plan_path="${temporary_root}/recovery-plan.env"
cat > "${plan_path}" <<EOF
desired_release=v9.9.9
desired_source_oid=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
desired_config_revision=sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
desired_platform=linux/amd64
desired_image_id=sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
recovery_plan_format=1
recovery_status=ready
source_target=moscow-primary
rehearsal_target=moscow-rehearsal
recovery_backup_created_at=2026-11-20T12:00:00Z
recovery_backup_directory=${backup_directory}
recovery_backup_application_revision=dddddddddddddddddddddddddddddddddddddddd
recovery_backup_dump_bytes=1024
recovery_backup_dump_sha256=${backup_sha256}
off_host_copy_reference=vault-copy-20261120
nominatim_strategy=rebuild
observation_seconds=600
evidence_directory=${evidence_directory}
recovery_external_mutations=none
EOF

run_record() {
    test_plan_path=${TEST_PLAN_PATH-${plan_path}}
    test_confirm=${TEST_RECORD_CONFIRM-record:moscow-rehearsal}
    test_gar_status=${TEST_GAR_STATUS-passed}
    test_nominatim_status=${TEST_NOMINATIM_STATUS-rebuilt}
    DEPLOY_STATE_ROOT="${state_root}" \
    RECOVERY_PLAN_FILE="${test_plan_path}" \
    RECOVERY_RECORD_CONFIRM="${test_confirm}" \
    RECOVERY_OFF_HOST_COPY_STATUS=verified \
    RECOVERY_BACKUP_STATUS=verified \
    RECOVERY_RESTORE_STATUS=passed \
    RECOVERY_MIGRATION_STATUS=passed \
    RECOVERY_GAR_STATUS="${test_gar_status}" \
    RECOVERY_OPENSEARCH_STATUS=passed \
    RECOVERY_ADDRESS_SMOKE_STATUS=passed \
    RECOVERY_NOMINATIM_STATUS="${test_nominatim_status}" \
    RECOVERY_OBSERVATION_STATUS=passed \
    RECOVERY_RESTORE_STARTED_AT=2026-11-20T12:10:00Z \
    RECOVERY_SMOKE_PASSED_AT=2026-11-20T12:20:00Z \
    RECOVERY_REHEARSAL_CUTOVER_AT=2026-11-20T12:21:00Z \
    RECOVERY_RETENTION_DECISION=retain-until-2026-12-20 \
    RECOVERY_EXECUTION_EVIDENCE_REFERENCE=rehearsal-run-20261120 \
        "${project_root}/docker/release/record-recovery-rehearsal.sh"
}

record_output=$(run_record)
printf '%s\n' "${record_output}" \
    | grep -Fq 'Recovery rehearsal evidence recorded:'
printf '%s\n' "${record_output}" | grep -Fq 'RPO seconds: 1260'
printf '%s\n' "${record_output}" | grep -Fq 'RTO seconds: 600'
evidence_path=$(find "${evidence_directory}" -type f -name '*-recovery-rehearsal-*.env')
[ -n "${evidence_path}" ]
grep -Fq 'state=passed' "${evidence_path}"
grep -Fq 'plan_sha256=' "${evidence_path}"
grep -Fq 'rpo_seconds=1260' "${evidence_path}"
grep -Fq 'rto_seconds=600' "${evidence_path}"
grep -Fq 'nominatim_status=rebuilt' "${evidence_path}"
grep -Fq 'execution_evidence_reference=rehearsal-run-20261120' "${evidence_path}"
[ "$(stat -c '%a' "${evidence_path}")" = 600 ]

if confirmation_output=$(TEST_RECORD_CONFIRM=wrong run_record 2>&1); then
    echo 'Recovery rehearsal record test failed: invalid confirmation was accepted.' >&2
    exit 1
fi
printf '%s\n' "${confirmation_output}" \
    | grep -Fq 'RECOVERY_RECORD_CONFIRM=record:moscow-rehearsal'

if gar_output=$(TEST_GAR_STATUS=failed run_record 2>&1); then
    echo 'Recovery rehearsal record test failed: failed GAR gate was accepted.' >&2
    exit 1
fi
printf '%s\n' "${gar_output}" | grep -Fq 'RECOVERY_GAR_STATUS must be passed'

if nominatim_output=$(TEST_NOMINATIM_STATUS=restored run_record 2>&1); then
    echo 'Recovery rehearsal record test failed: mismatched Nominatim result was accepted.' >&2
    exit 1
fi
printf '%s\n' "${nominatim_output}" \
    | grep -Fq 'RECOVERY_NOMINATIM_STATUS must be rebuilt'

wrong_plan="${temporary_root}/wrong-plan.env"
sed "s#^evidence_directory=.*#evidence_directory=/tmp/wrong-recovery-evidence#" \
    "${plan_path}" > "${wrong_plan}"
if directory_output=$(TEST_PLAN_PATH="${wrong_plan}" run_record 2>&1); then
    echo 'Recovery rehearsal record test failed: foreign evidence directory was accepted.' >&2
    exit 1
fi
printf '%s\n' "${directory_output}" \
    | grep -Fq 'evidence directory does not match target state root'

printf '%s\n' tampered >> "${backup_directory}/application-postgres.dump"
if backup_output=$(run_record 2>&1); then
    echo 'Recovery rehearsal record test failed: changed backup was accepted.' >&2
    exit 1
fi
printf '%s\n' "${backup_output}" | grep -Fq 'backup dump size does not match'

echo 'Recovery rehearsal evidence record contract test passed.'
