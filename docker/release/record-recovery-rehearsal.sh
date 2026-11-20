#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# Used by release_resolve_path from release-lib.sh.
# shellcheck disable=SC2034
project_root=$(CDPATH='' cd -- "${script_dir}/../.." && pwd)

# shellcheck disable=SC1091
. "${script_dir}/release-lib.sh"
# shellcheck disable=SC1091
. "${script_dir}/deployment-lib.sh"
# shellcheck disable=SC1091
. "${project_root}/docker/backup/backup-lib.sh"

for command_name in awk chmod date grep id mkdir mktemp mv rm sha256sum tr wc; do
    release_require_command "${command_name}"
done

if [ "$(id -u)" -eq 0 ] || [ -n "${SUDO_USER:-}" ]; then
    release_fail "run as the deployment user, without sudo"
fi

plan_path=${RECOVERY_PLAN_FILE:-}
case "${plan_path}" in
    /*) ;;
    *) release_fail "RECOVERY_PLAN_FILE must be an absolute path" ;;
esac
release_require_file "${plan_path}"
[ "$(release_env_value recovery_plan_format "${plan_path}" || true)" = 1 ] \
    || release_fail "unsupported recovery rehearsal plan format"
[ "$(release_env_value recovery_status "${plan_path}" || true)" = ready ] \
    || release_fail "recovery rehearsal plan is not ready"
[ "$(release_env_value recovery_external_mutations "${plan_path}" || true)" = none ] \
    || release_fail "recovery rehearsal plan mutation boundary is invalid"

source_target=$(release_env_value source_target "${plan_path}" || true)
rehearsal_target=$(release_env_value rehearsal_target "${plan_path}" || true)
deployment_validate_label "${source_target}" \
    || release_fail "recovery plan source target is invalid"
deployment_validate_label "${rehearsal_target}" \
    || release_fail "recovery plan rehearsal target is invalid"
[ "${source_target}" != "${rehearsal_target}" ] \
    || release_fail "recovery rehearsal target must differ from source target"
[ "${RECOVERY_RECORD_CONFIRM:-}" = "record:${rehearsal_target}" ] \
    || release_fail "set RECOVERY_RECORD_CONFIRM=record:${rehearsal_target}"

state_root=$(release_resolve_path "${DEPLOY_STATE_ROOT:-docker/data/deployment}")
expected_evidence_directory="${state_root}/${rehearsal_target}/recovery-rehearsals"
plan_evidence_directory=$(release_env_value evidence_directory "${plan_path}" || true)
[ "${plan_evidence_directory}" = "${expected_evidence_directory}" ] \
    || release_fail "recovery plan evidence directory does not match target state root"
for recovery_directory in \
    "${state_root}" \
    "${state_root}/${rehearsal_target}" \
    "${expected_evidence_directory}"; do
    [ ! -L "${recovery_directory}" ] \
        || release_fail "recovery evidence path must not contain symbolic links"
done

backup_created_at=$(release_env_value recovery_backup_created_at "${plan_path}" || true)
backup_directory=$(release_env_value recovery_backup_directory "${plan_path}" || true)
backup_revision=$(release_env_value recovery_backup_application_revision \
    "${plan_path}" || true)
backup_bytes=$(release_env_value recovery_backup_dump_bytes "${plan_path}" || true)
backup_sha256=$(release_env_value recovery_backup_dump_sha256 "${plan_path}" || true)
off_host_copy=$(release_env_value off_host_copy_reference "${plan_path}" || true)
nominatim_strategy=$(release_env_value nominatim_strategy "${plan_path}" || true)
observation_seconds=$(release_env_value observation_seconds "${plan_path}" || true)
release_validate_git_oid "${backup_revision}"
release_validate_size "${backup_bytes}"
[ "${backup_bytes}" -gt 0 ] \
    || release_fail "recovery backup dump bytes must be positive"
release_validate_sha256 "${backup_sha256}"
backup_validate_bundle "${backup_directory}"
backup_manifest="${backup_directory}/manifest.txt"
[ "$(backup_manifest_value component "${backup_manifest}" || true)" = application-postgres ] \
    || release_fail "recovery evidence requires an application-postgres backup"
[ "$(backup_manifest_value created_at "${backup_manifest}" || true)" = "${backup_created_at}" ] \
    || release_fail "recovery backup creation time changed after planning"
[ "$(backup_manifest_value application_revision "${backup_manifest}" || true)" = "${backup_revision}" ] \
    || release_fail "recovery backup revision changed after planning"
[ "$(backup_manifest_value dump_bytes "${backup_manifest}" || true)" = "${backup_bytes}" ] \
    || release_fail "recovery backup size changed after planning"
[ "$(backup_manifest_value dump_sha256 "${backup_manifest}" || true)" = "${backup_sha256}" ] \
    || release_fail "recovery backup checksum changed after planning"
deployment_validate_label "${off_host_copy}" \
    || release_fail "recovery plan off-host copy reference is invalid"
release_validate_size "${observation_seconds}"
[ "${observation_seconds}" -gt 0 ] \
    || release_fail "recovery observation window must be positive"
case "${nominatim_strategy}" in
    restore) expected_nominatim_result=restored ;;
    rebuild) expected_nominatim_result=rebuilt ;;
    *) release_fail "recovery plan Nominatim strategy is invalid" ;;
esac

recovery_require_status() {
    recovery_status_name=$1
    recovery_status_value=$2
    recovery_status_expected=$3
    [ "${recovery_status_value}" = "${recovery_status_expected}" ] \
        || release_fail "${recovery_status_name} must be ${recovery_status_expected}"
}

recovery_require_status RECOVERY_OFF_HOST_COPY_STATUS \
    "${RECOVERY_OFF_HOST_COPY_STATUS:-}" verified
recovery_require_status RECOVERY_BACKUP_STATUS "${RECOVERY_BACKUP_STATUS:-}" verified
recovery_require_status RECOVERY_RESTORE_STATUS "${RECOVERY_RESTORE_STATUS:-}" passed
recovery_require_status RECOVERY_MIGRATION_STATUS "${RECOVERY_MIGRATION_STATUS:-}" passed
recovery_require_status RECOVERY_GAR_STATUS "${RECOVERY_GAR_STATUS:-}" passed
recovery_require_status RECOVERY_OPENSEARCH_STATUS "${RECOVERY_OPENSEARCH_STATUS:-}" passed
recovery_require_status RECOVERY_ADDRESS_SMOKE_STATUS \
    "${RECOVERY_ADDRESS_SMOKE_STATUS:-}" passed
recovery_require_status RECOVERY_OBSERVATION_STATUS \
    "${RECOVERY_OBSERVATION_STATUS:-}" passed
recovery_require_status RECOVERY_NOMINATIM_STATUS \
    "${RECOVERY_NOMINATIM_STATUS:-}" "${expected_nominatim_result}"

recovery_timestamp_epoch() {
    recovery_timestamp_name=$1
    recovery_timestamp_value=$2
    printf '%s\n' "${recovery_timestamp_value}" \
        | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' \
        || release_fail "${recovery_timestamp_name} must use UTC YYYY-MM-DDTHH:MM:SSZ"
    date -u -d "${recovery_timestamp_value}" '+%s' 2>/dev/null \
        || release_fail "${recovery_timestamp_name} is not a valid UTC timestamp"
}

backup_created_epoch=$(recovery_timestamp_epoch \
    RECOVERY_BACKUP_CREATED_AT "${backup_created_at}")
restore_started_epoch=$(recovery_timestamp_epoch \
    RECOVERY_RESTORE_STARTED_AT "${RECOVERY_RESTORE_STARTED_AT:-}")
smoke_passed_epoch=$(recovery_timestamp_epoch \
    RECOVERY_SMOKE_PASSED_AT "${RECOVERY_SMOKE_PASSED_AT:-}")
cutover_epoch=$(recovery_timestamp_epoch \
    RECOVERY_REHEARSAL_CUTOVER_AT "${RECOVERY_REHEARSAL_CUTOVER_AT:-}")
[ "${restore_started_epoch}" -ge "${backup_created_epoch}" ] \
    || release_fail "restore start precedes backup creation"
[ "${smoke_passed_epoch}" -ge "${restore_started_epoch}" ] \
    || release_fail "bounded smoke pass precedes restore start"
[ "${cutover_epoch}" -ge "${smoke_passed_epoch}" ] \
    || release_fail "rehearsal cutover precedes bounded smoke pass"
rpo_seconds=$((cutover_epoch - backup_created_epoch))
rto_seconds=$((smoke_passed_epoch - restore_started_epoch))

retention_decision=${RECOVERY_RETENTION_DECISION:-}
deployment_validate_label "${retention_decision}" \
    || release_fail "RECOVERY_RETENTION_DECISION must be a non-secret evidence label"
execution_evidence_reference=${RECOVERY_EXECUTION_EVIDENCE_REFERENCE:-}
deployment_validate_label "${execution_evidence_reference}" \
    || release_fail "RECOVERY_EXECUTION_EVIDENCE_REFERENCE must be a non-secret evidence label"

desired_release=$(release_env_value desired_release "${plan_path}" || true)
desired_source_oid=$(release_env_value desired_source_oid "${plan_path}" || true)
desired_config_revision=$(release_env_value desired_config_revision "${plan_path}" || true)
desired_platform=$(release_env_value desired_platform "${plan_path}" || true)
desired_image_id=$(release_env_value desired_image_id "${plan_path}" || true)
[ -n "${desired_release}" ] || release_fail "recovery plan release identity is missing"
[ -n "${desired_source_oid}" ] || release_fail "recovery plan source identity is missing"
[ -n "${desired_config_revision}" ] || release_fail "recovery plan config identity is missing"
release_validate_version "${desired_release}"
release_validate_git_oid "${desired_source_oid}"
case "${desired_config_revision}" in
    sha256:*) release_validate_sha256 "${desired_config_revision#sha256:}" ;;
    *) release_fail "recovery plan config identity must be an exact SHA-256" ;;
esac
release_validate_platform "${desired_platform}"
release_validate_image_id "${desired_image_id}"

mkdir -p "${expected_evidence_directory}"
[ ! -L "${expected_evidence_directory}" ] \
    || release_fail "recovery evidence directory must not be a symbolic link"
recorded_at=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
recorded_stamp=$(date -u '+%Y%m%dT%H%M%SZ')
evidence_path="${expected_evidence_directory}/${recorded_stamp}-recovery-rehearsal-$$.env"
[ ! -e "${evidence_path}" ] \
    || release_fail "recovery rehearsal evidence already exists"
evidence_temporary=$(mktemp \
    "${expected_evidence_directory}/.recovery-rehearsal.XXXXXX")
cleanup() {
    rm -f -- "${evidence_temporary}"
}
trap cleanup EXIT HUP INT TERM
{
    printf '%s\n' 'recovery_evidence_format=1'
    printf '%s\n' 'state=passed'
    printf 'source_target=%s\n' "${source_target}"
    printf 'rehearsal_target=%s\n' "${rehearsal_target}"
    printf 'actor=%s\n' "$(id -un)"
    printf 'recorded_at=%s\n' "${recorded_at}"
    printf 'plan_sha256=%s\n' "$(release_sha256 "${plan_path}")"
    printf 'desired_release=%s\n' "${desired_release}"
    printf 'desired_source_oid=%s\n' "${desired_source_oid}"
    printf 'desired_config_revision=%s\n' "${desired_config_revision}"
    printf 'desired_platform=%s\n' "${desired_platform}"
    printf 'desired_image_id=%s\n' "${desired_image_id}"
    printf 'backup_created_at=%s\n' "${backup_created_at}"
    printf 'backup_directory=%s\n' "${backup_directory}"
    printf 'backup_application_revision=%s\n' "${backup_revision}"
    printf 'backup_dump_bytes=%s\n' "${backup_bytes}"
    printf 'backup_dump_sha256=%s\n' "${backup_sha256}"
    printf 'off_host_copy_reference=%s\n' "${off_host_copy}"
    printf '%s\n' 'off_host_copy_status=verified'
    printf '%s\n' 'backup_status=verified'
    printf 'restore_started_at=%s\n' "${RECOVERY_RESTORE_STARTED_AT}"
    printf '%s\n' 'restore_status=passed'
    printf '%s\n' 'migration_status=passed'
    printf '%s\n' 'gar_status=passed'
    printf '%s\n' 'opensearch_status=passed'
    printf 'smoke_passed_at=%s\n' "${RECOVERY_SMOKE_PASSED_AT}"
    printf '%s\n' 'address_smoke_status=passed'
    printf 'nominatim_strategy=%s\n' "${nominatim_strategy}"
    printf 'nominatim_status=%s\n' "${expected_nominatim_result}"
    printf 'observation_seconds=%s\n' "${observation_seconds}"
    printf '%s\n' 'observation_status=passed'
    printf 'rehearsal_cutover_at=%s\n' "${RECOVERY_REHEARSAL_CUTOVER_AT}"
    printf 'rpo_seconds=%s\n' "${rpo_seconds}"
    printf 'rto_seconds=%s\n' "${rto_seconds}"
    printf 'retention_decision=%s\n' "${retention_decision}"
    printf 'execution_evidence_reference=%s\n' "${execution_evidence_reference}"
} > "${evidence_temporary}"
chmod 0600 "${evidence_temporary}"
mv "${evidence_temporary}" "${evidence_path}"
trap - EXIT HUP INT TERM

echo "Recovery rehearsal evidence recorded: ${evidence_path}"
echo "RPO seconds: ${rpo_seconds}"
echo "RTO seconds: ${rto_seconds}"
