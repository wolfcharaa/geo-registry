SHELL := /bin/sh

COMPOSE := docker/compose/dev.sh
INTEGRATION_COMPOSE := docker/compose/integration.sh
PRODUCTION_COMPOSE := docker/compose/prod.sh
POSTGRES_TUNING_CHECK := docker/scripts/postgres-tuning-check.sh
WORKER_CLI := $(COMPOSE) run --rm --no-deps app bin/app
DATA_HOST_PATH ?= $(CURDIR)/docker/data
LOAD_CHECK_URL ?= http://127.0.0.1:8080/health/live
LOAD_CHECK_REQUESTS ?= 1000
LOAD_CHECK_CONCURRENCY ?= 32
LOAD_CHECK_MAX_FAILURES ?= 0
LOAD_CHECK_MAX_P95_MS ?= 250
ADDRESS_LOAD_BASE_URL ?= http://host.docker.internal:8080
ADDRESS_LOAD_CONTRACT ?= target
ADDRESS_LOAD_VARIANT ?= unspecified
ADDRESS_LOAD_VUS ?= 16
ADDRESS_LOAD_DURATION ?= 30s
ADDRESS_LOAD_TIMEOUT ?= 10s
ADDRESS_LOAD_MAX_P95_MS ?= 750
ADDRESS_LOAD_MAX_P99_MS ?= 1500

export HOST_UID ?= $(shell id -u)
export HOST_GID ?= $(shell id -g)
export DEPLOY_TARGET
export DEPLOY_EXPECTED_DOCKER_CONTEXT
export DEPLOY_CONFIRM_TARGET

guard-user:
	@if [ "$$(id -u)" -eq 0 ] || [ -n "$${SUDO_USER:-}" ]; then \
		echo "Run development commands as the host user, without sudo." >&2; \
		exit 1; \
	fi
.PHONY: guard-user

guard-worker-instance:
	@if [ -z "$(WORKER_INSTANCE_ID)" ]; then \
		echo "Set WORKER_INSTANCE_ID to an exact active instance from make worker-status." >&2; \
		exit 1; \
	fi
.PHONY: guard-worker-instance

config: ## Create local configuration when it is missing
	@test -f config/.env || cp config/.env.example config/.env
.PHONY: config

build: ## Build the PHP development image
	$(COMPOSE) build app
.PHONY: build

build-production: guard-user ## Build the self-contained production image from locked Composer packages
	DOCKER_IMAGE_PREFIX="$(DOCKER_IMAGE_PREFIX)" RELEASE_VERSION="$(RELEASE_VERSION)" \
		DOCKER_PLATFORM="$(DOCKER_PLATFORM)" RELEASE_BRANCH="$(RELEASE_BRANCH)" \
		docker/scripts/build-production-image.sh
.PHONY: build-production

release-plan: guard-user ## Show immutable source, config and artifact inputs without mutating state
	DOCKER_IMAGE_PREFIX="$(DOCKER_IMAGE_PREFIX)" RELEASE_VERSION="$(RELEASE_VERSION)" \
		DOCKER_PLATFORM="$(DOCKER_PLATFORM)" RELEASE_BRANCH="$(RELEASE_BRANCH)" \
		RELEASE_OFFLINE_SCOPE="$(RELEASE_OFFLINE_SCOPE)" \
		docker/release/release-plan.sh
.PHONY: release-plan

prepare-release-source: guard-user ## Prepare tracked source identity for review before commit and tag
	DOCKER_IMAGE_PREFIX="$(DOCKER_IMAGE_PREFIX)" RELEASE_VERSION="$(RELEASE_VERSION)" \
		DOCKER_PLATFORM="$(DOCKER_PLATFORM)" RELEASE_BRANCH="$(RELEASE_BRANCH)" \
		docker/release/prepare-release-source.sh
.PHONY: prepare-release-source

freeze-release: guard-user ## Freeze exact artifact identity without changing tracked source or refs
	DOCKER_IMAGE_PREFIX="$(DOCKER_IMAGE_PREFIX)" RELEASE_VERSION="$(RELEASE_VERSION)" APP_IMAGE_DIGEST="$(APP_IMAGE_DIGEST)" \
		DOCKER_PLATFORM="$(DOCKER_PLATFORM)" RELEASE_BRANCH="$(RELEASE_BRANCH)" \
		docker/release/freeze-release.sh
.PHONY: freeze-release

release-payload: guard-user ## Save the selected offline image scope and write its checksum manifest
	DOCKER_PLATFORM="$(DOCKER_PLATFORM)" RELEASE_ARTIFACT_DIR="$(RELEASE_ARTIFACT_DIR)" \
		RELEASE_OFFLINE_SCOPE="$(RELEASE_OFFLINE_SCOPE)" \
		RELEASE_BRANCH="$(RELEASE_BRANCH)" docker/release/build-offline-payload.sh
.PHONY: release-payload

release-publish: guard-user ## Push the frozen exact application image to its configured registry
	DOCKER_PLATFORM="$(DOCKER_PLATFORM)" RELEASE_BRANCH="$(RELEASE_BRANCH)" \
		docker/release/publish-release-image.sh
.PHONY: release-publish

release-candidates: guard-user ## Preview retained release candidates without deleting artifacts
	RELEASE_ARTIFACT_ROOT="$(RELEASE_ARTIFACT_ROOT)" \
		RELEASE_CANDIDATE_TTL_DAYS="$(RELEASE_CANDIDATE_TTL_DAYS)" \
		docker/release/release-candidates.sh
.PHONY: release-candidates

release-pull: guard-user ## Explicitly pull and verify the frozen exact application image
	DOCKER_PLATFORM="$(DOCKER_PLATFORM)" docker/release/pull-release-image.sh
.PHONY: release-pull

shell-check: guard-user ## Syntax-check and lint every tracked or unignored POSIX shell script
	docker/scripts/check-shell.sh
.PHONY: shell-check

release-check: guard-user shell-check ## Run shell quality and release contract tests
	docker/release/tests/generic-smoke-test.sh
	docker/release/tests/backup-progress-test.sh
	docker/release/tests/change-release-offline-test.sh
	docker/release/tests/deployment-data-status-test.sh
	docker/release/tests/deployment-backup-test.sh
	docker/release/tests/deployment-evidence-test.sh
	docker/release/tests/deployment-lock-test.sh
	docker/release/tests/deployment-port-preflight-test.sh
	docker/release/tests/deployment-smoke-test.sh
	docker/release/tests/deploy-plan-test.sh
	docker/release/tests/deploy-start-test.sh
	docker/release/tests/production-compose-target-test.sh
	docker/release/tests/publish-release-image-test.sh
	docker/release/tests/release-output-state-test.sh
	docker/release/tests/release-plan-test.sh
	docker/release/tests/recovery-rehearsal-plan-test.sh
	docker/release/tests/recovery-rehearsal-record-test.sh
	docker/release/tests/release-source-preparation-test.sh
	docker/release/tests/init-deployment-test.sh
	docker/release/tests/offline-gar-source-test.sh
	docker/release/tests/offline-checkout-bootstrap-test.sh
	docker/release/tests/offline-host-doctor-test.sh
	docker/release/tests/offline-media-chunks-test.sh
	docker/release/tests/offline-release-install-test.sh
	docker/release/tests/offline-trust-doctor-test.sh
	docker/release/tests/restore-progress-test.sh
	docker/release/tests/update-deployment-test.sh
	test -f docs/deployment/offline-release.md
	test -f docs/deployment/deploy-from-sources.md
	test -f docs/deployment/deploy-with-backup.md
	test -f docs/deployment/README.md
	test -f docs/deployment/network-access.md
	test -f docs/deployment/nominatim-lifecycle.md
	test -f docs/deployment/offline-new-host.md
	test -f docs/deployment/release-deploy.md
	test -f docs/deployment/offline-signing-trust.md
	test -f docs/deployment/troubleshooting.md
	test -f docs/README.md
	test -f docs/reference/gar-import.md
	test -f docs/migration/deployment-hardening-roadmap.md
.PHONY: release-check

release-offline: release-payload ## Assemble the selected scoped offline transport archive
	DOCKER_PLATFORM="$(DOCKER_PLATFORM)" RELEASE_ARTIFACT_DIR="$(RELEASE_ARTIFACT_DIR)" \
		RELEASE_OFFLINE_SCOPE="$(RELEASE_OFFLINE_SCOPE)" \
		RELEASE_HOST_OS_ID="$(RELEASE_HOST_OS_ID)" \
		RELEASE_HOST_OS_VERSION_ID="$(RELEASE_HOST_OS_VERSION_ID)" \
		OFFLINE_ARCHIVE_PATH="$(OFFLINE_ARCHIVE_PATH)" \
		RELEASE_BRANCH="$(RELEASE_BRANCH)" \
		RELEASE_INCLUDE_APPLICATION_DATA="$(RELEASE_INCLUDE_APPLICATION_DATA)" \
		RELEASE_DATA_BACKUP_DIR="$(RELEASE_DATA_BACKUP_DIR)" \
		RELEASE_DATA_CONTAINER="$(RELEASE_DATA_CONTAINER)" \
		RELEASE_DATA_RESERVE_GB="$(RELEASE_DATA_RESERVE_GB)" \
		RELEASE_OFFLINE_RESERVE_GB="$(RELEASE_OFFLINE_RESERVE_GB)" \
		RELEASE_INCLUDE_GAR_SOURCE="$(RELEASE_INCLUDE_GAR_SOURCE)" \
		RELEASE_GAR_SOURCE_ARCHIVE="$(RELEASE_GAR_SOURCE_ARCHIVE)" \
		RELEASE_GAR_SOURCE_SHA256="$(RELEASE_GAR_SOURCE_SHA256)" \
		RELEASE_GAR_VERSION_ID="$(RELEASE_GAR_VERSION_ID)" \
		RELEASE_GAR_RELEASE_DATE="$(RELEASE_GAR_RELEASE_DATE)" \
		RELEASE_GAR_SOURCE_URL="$(RELEASE_GAR_SOURCE_URL)" \
		RELEASE_GAR_ACQUIRED_AT="$(RELEASE_GAR_ACQUIRED_AT)" \
		docker/release/build-offline-archive.sh
.PHONY: release-offline

sign-offline-release: guard-user ## Create a detached SSH signature for one verified offline checksum sidecar
	OFFLINE_CHECKSUM_PATH="$(OFFLINE_CHECKSUM_PATH)" \
		OFFLINE_RELEASE_SIGNING_KEY="$(OFFLINE_RELEASE_SIGNING_KEY)" \
		OFFLINE_RELEASE_SIGNER_IDENTITY="$(OFFLINE_RELEASE_SIGNER_IDENTITY)" \
		docker/release/sign-offline-release.sh
.PHONY: sign-offline-release

release-media: guard-user ## Split one verified offline archive into removable-media-safe chunks
	OFFLINE_ARCHIVE_PATH="$(OFFLINE_ARCHIVE_PATH)" \
		OFFLINE_CHECKSUM_PATH="$(OFFLINE_CHECKSUM_PATH)" \
		OFFLINE_SIGNATURE_PATH="$(OFFLINE_SIGNATURE_PATH)" \
		OFFLINE_MEDIA_ROOT="$(OFFLINE_MEDIA_ROOT)" \
		OFFLINE_MEDIA_CHUNK_SIZE_BYTES="$(OFFLINE_MEDIA_CHUNK_SIZE_BYTES)" \
		OFFLINE_MEDIA_RESERVE_GB="$(OFFLINE_MEDIA_RESERVE_GB)" \
		OFFLINE_MEDIA_REQUIRE_SIGNATURE="$(OFFLINE_MEDIA_REQUIRE_SIGNATURE)" \
		OFFLINE_MEDIA_SIGNING_KEY="$(OFFLINE_MEDIA_SIGNING_KEY)" \
		OFFLINE_MEDIA_SIGNER_IDENTITY="$(OFFLINE_MEDIA_SIGNER_IDENTITY)" \
		OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH="$(OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH)" \
		OFFLINE_RELEASE_SIGNER_IDENTITY="$(OFFLINE_RELEASE_SIGNER_IDENTITY)" \
		docker/release/build-offline-media.sh
.PHONY: release-media

assemble-offline-media: guard-user ## Verify chunks and atomically reconstruct one offline archive
	OFFLINE_MEDIA_DIR="$(OFFLINE_MEDIA_DIR)" \
		OFFLINE_ASSEMBLY_ROOT="$(OFFLINE_ASSEMBLY_ROOT)" \
		OFFLINE_ASSEMBLY_RESERVE_GB="$(OFFLINE_ASSEMBLY_RESERVE_GB)" \
		OFFLINE_ASSEMBLY_DRY_RUN="$(OFFLINE_ASSEMBLY_DRY_RUN)" \
		OFFLINE_REQUIRE_SIGNATURE="$(OFFLINE_REQUIRE_SIGNATURE)" \
		OFFLINE_MEDIA_ALLOWED_SIGNERS_PATH="$(OFFLINE_MEDIA_ALLOWED_SIGNERS_PATH)" \
		OFFLINE_MEDIA_SIGNER_IDENTITY="$(OFFLINE_MEDIA_SIGNER_IDENTITY)" \
		OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH="$(OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH)" \
		OFFLINE_RELEASE_SIGNER_IDENTITY="$(OFFLINE_RELEASE_SIGNER_IDENTITY)" \
		docker/release/assemble-offline-media.sh
.PHONY: assemble-offline-media

offline-host-doctor: guard-user ## Check complete offline media and target host readiness without mutations
	OFFLINE_ARCHIVE_PATH="$(OFFLINE_ARCHIVE_PATH)" \
		OFFLINE_CHECKSUM_PATH="$(OFFLINE_CHECKSUM_PATH)" \
		OFFLINE_EXPECTED_SCOPE="$(OFFLINE_EXPECTED_SCOPE)" \
		OFFLINE_DELIVERY_INTENT="$(OFFLINE_DELIVERY_INTENT)" \
		OFFLINE_DOCKER_RESERVE_GB="$(OFFLINE_DOCKER_RESERVE_GB)" \
		DEPLOY_EXPECTED_DOCKER_CONTEXT="$(DEPLOY_EXPECTED_DOCKER_CONTEXT)" \
		docker/release/offline-host-doctor.sh
.PHONY: offline-host-doctor

offline-trust-doctor: guard-user ## Validate the independently provisioned offline signing trust anchor
	OFFLINE_ALLOWED_SIGNERS_PATH="$(OFFLINE_ALLOWED_SIGNERS_PATH)" \
		OFFLINE_SIGNER_IDENTITY="$(OFFLINE_SIGNER_IDENTITY)" \
		OFFLINE_EXPECTED_SIGNER_FINGERPRINTS="$(OFFLINE_EXPECTED_SIGNER_FINGERPRINTS)" \
		OFFLINE_FORBIDDEN_SIGNER_FINGERPRINTS="$(OFFLINE_FORBIDDEN_SIGNER_FINGERPRINTS)" \
		OFFLINE_TRUST_EXPECTED_OWNER_UID="$(OFFLINE_TRUST_EXPECTED_OWNER_UID)" \
		docker/release/offline-trust-doctor.sh
.PHONY: offline-trust-doctor

verify-offline-release: guard-user ## Verify an offline transport archive without publishing its release directory
	OFFLINE_ARCHIVE_PATH="$(OFFLINE_ARCHIVE_PATH)" \
		OFFLINE_CHECKSUM_PATH="$(OFFLINE_CHECKSUM_PATH)" \
		OFFLINE_SIGNATURE_PATH="$(OFFLINE_SIGNATURE_PATH)" \
		OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH="$(OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH)" \
		OFFLINE_RELEASE_SIGNER_IDENTITY="$(OFFLINE_RELEASE_SIGNER_IDENTITY)" \
		OFFLINE_REQUIRE_SIGNATURE="$(OFFLINE_REQUIRE_SIGNATURE)" \
		RELEASE_INSTALL_ROOT="$(RELEASE_INSTALL_ROOT)" \
		RELEASE_INSTALL_RESERVE_GB="$(RELEASE_INSTALL_RESERVE_GB)" \
		OFFLINE_INSTALL_DRY_RUN=1 docker/release/install-offline-release.sh
.PHONY: verify-offline-release

install-offline-release: guard-user ## Verify and atomically publish one versioned offline release directory
	OFFLINE_ARCHIVE_PATH="$(OFFLINE_ARCHIVE_PATH)" \
		OFFLINE_CHECKSUM_PATH="$(OFFLINE_CHECKSUM_PATH)" \
		OFFLINE_SIGNATURE_PATH="$(OFFLINE_SIGNATURE_PATH)" \
		OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH="$(OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH)" \
		OFFLINE_RELEASE_SIGNER_IDENTITY="$(OFFLINE_RELEASE_SIGNER_IDENTITY)" \
		OFFLINE_REQUIRE_SIGNATURE="$(OFFLINE_REQUIRE_SIGNATURE)" \
		RELEASE_INSTALL_ROOT="$(RELEASE_INSTALL_ROOT)" \
		RELEASE_INSTALL_RESERVE_GB="$(RELEASE_INSTALL_RESERVE_GB)" \
		docker/release/install-offline-release.sh
.PHONY: install-offline-release

extract-release-data: guard-user ## Verify and extract the optional PostgreSQL backup from an unpacked release
	RELEASE_EXTRACT_DIR="$(RELEASE_EXTRACT_DIR)" BACKUP_ROOT="$(BACKUP_ROOT)" \
		RELEASE_DATA_DRY_RUN="$(RELEASE_DATA_DRY_RUN)" docker/release/extract-release-data.sh
.PHONY: extract-release-data

extract-release-gar-source: guard-user ## Verify and publish the optional raw GAR source from an unpacked release
	RELEASE_EXTRACT_DIR="$(RELEASE_EXTRACT_DIR)" GAR_SOURCE_ROOT="$(GAR_SOURCE_ROOT)" \
		RELEASE_GAR_SOURCE_DRY_RUN="$(RELEASE_GAR_SOURCE_DRY_RUN)" \
		GAR_SOURCE_RESERVE_GB="$(GAR_SOURCE_RESERVE_GB)" \
		docker/release/extract-release-gar-source.sh
.PHONY: extract-release-gar-source

deploy-init: guard-user ## Create one protected production config with generated managed PostgreSQL passwords
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" docker/release/init-deployment.sh
.PHONY: deploy-init

deploy-doctor: guard-user ## Check the explicit deployment target and Docker capabilities without mutations
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" RELEASE_ENV_FILE="$(RELEASE_ENV_FILE)" \
		DEPLOY_TARGET="$(DEPLOY_TARGET)" \
		DEPLOY_EXPECTED_DOCKER_CONTEXT="$(DEPLOY_EXPECTED_DOCKER_CONTEXT)" \
		docker/release/deploy-doctor.sh
.PHONY: deploy-doctor

deploy-plan: guard-user ## Show target, identity, config, scope and data gates without mutations
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" RELEASE_ENV_FILE="$(RELEASE_ENV_FILE)" \
		RELEASE_ARTIFACT_DIR="$(RELEASE_ARTIFACT_DIR)" DOCKER_PLATFORM="$(DOCKER_PLATFORM)" \
		DEPLOY_TARGET="$(DEPLOY_TARGET)" \
		DEPLOY_EXPECTED_DOCKER_CONTEXT="$(DEPLOY_EXPECTED_DOCKER_CONTEXT)" \
		DEPLOY_DATA_MODE="$(DEPLOY_DATA_MODE)" \
		DEPLOY_SERVICE_SCOPE="$(DEPLOY_SERVICE_SCOPE)" \
		DEPLOY_BACKUP_DIR="$(DEPLOY_BACKUP_DIR)" \
		DEPLOY_SCHEMA_COMPATIBILITY="$(DEPLOY_SCHEMA_COMPATIBILITY)" \
		docker/release/deploy-plan.sh
.PHONY: deploy-plan

recovery-rehearsal-plan: guard-user ## Validate an isolated recovery rehearsal contract without mutations
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" RELEASE_ENV_FILE="$(RELEASE_ENV_FILE)" \
		RELEASE_ARTIFACT_DIR="$(RELEASE_ARTIFACT_DIR)" DOCKER_PLATFORM="$(DOCKER_PLATFORM)" \
		DEPLOY_TARGET="$(DEPLOY_TARGET)" \
		DEPLOY_EXPECTED_DOCKER_CONTEXT="$(DEPLOY_EXPECTED_DOCKER_CONTEXT)" \
		DEPLOY_BACKUP_DIR="$(DEPLOY_BACKUP_DIR)" \
		RECOVERY_SOURCE_TARGET="$(RECOVERY_SOURCE_TARGET)" \
		RECOVERY_OFF_HOST_COPY_REFERENCE="$(RECOVERY_OFF_HOST_COPY_REFERENCE)" \
		RECOVERY_NOMINATIM_STRATEGY="$(RECOVERY_NOMINATIM_STRATEGY)" \
		RECOVERY_OBSERVATION_SECONDS="$(RECOVERY_OBSERVATION_SECONDS)" \
		docker/release/recovery-rehearsal-plan.sh
.PHONY: recovery-rehearsal-plan

recovery-rehearsal-record: guard-user ## Validate completed recovery gates and atomically record measured RPO/RTO evidence
	DEPLOY_STATE_ROOT="$(DEPLOY_STATE_ROOT)" \
		RECOVERY_PLAN_FILE="$(RECOVERY_PLAN_FILE)" \
		RECOVERY_RECORD_CONFIRM="$(RECOVERY_RECORD_CONFIRM)" \
		RECOVERY_OFF_HOST_COPY_STATUS="$(RECOVERY_OFF_HOST_COPY_STATUS)" \
		RECOVERY_BACKUP_STATUS="$(RECOVERY_BACKUP_STATUS)" \
		RECOVERY_RESTORE_STATUS="$(RECOVERY_RESTORE_STATUS)" \
		RECOVERY_MIGRATION_STATUS="$(RECOVERY_MIGRATION_STATUS)" \
		RECOVERY_GAR_STATUS="$(RECOVERY_GAR_STATUS)" \
		RECOVERY_OPENSEARCH_STATUS="$(RECOVERY_OPENSEARCH_STATUS)" \
		RECOVERY_ADDRESS_SMOKE_STATUS="$(RECOVERY_ADDRESS_SMOKE_STATUS)" \
		RECOVERY_NOMINATIM_STATUS="$(RECOVERY_NOMINATIM_STATUS)" \
		RECOVERY_OBSERVATION_STATUS="$(RECOVERY_OBSERVATION_STATUS)" \
		RECOVERY_RESTORE_STARTED_AT="$(RECOVERY_RESTORE_STARTED_AT)" \
		RECOVERY_SMOKE_PASSED_AT="$(RECOVERY_SMOKE_PASSED_AT)" \
		RECOVERY_REHEARSAL_CUTOVER_AT="$(RECOVERY_REHEARSAL_CUTOVER_AT)" \
		RECOVERY_RETENTION_DECISION="$(RECOVERY_RETENTION_DECISION)" \
		RECOVERY_EXECUTION_EVIDENCE_REFERENCE="$(RECOVERY_EXECUTION_EVIDENCE_REFERENCE)" \
		docker/release/record-recovery-rehearsal.sh
.PHONY: recovery-rehearsal-record

deploy-image: guard-user ## Pull or load and verify the frozen application image automatically
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" DOCKER_PLATFORM="$(DOCKER_PLATFORM)" \
		RELEASE_ARTIFACT_DIR="$(RELEASE_ARTIFACT_DIR)" docker/release/prepare-deployment-image.sh
.PHONY: deploy-image

deploy-port-preflight: guard-user ## Fail early when the configured production HTTP host port is unavailable
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" docker/release/deployment-port-preflight.sh
.PHONY: deploy-port-preflight

deploy-smoke: guard-user ## Probe bounded health and address search through the production HTTP binding
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" docker/release/deployment-smoke.sh
.PHONY: deploy-smoke

deploy-restore: guard-user ## Discover, verify and restore release PostgreSQL data through production Compose
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" docker/release/restore-deployment-data.sh $(DEPLOY_RESTORE_FLAGS)
.PHONY: deploy-restore

data-restore: deploy-restore ## Restore the canonical PostgreSQL backup through the linear production workflow
.PHONY: data-restore

data-restore-status: guard-user ## Show managed PostgreSQL restore state and the safe next action
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" docker/release/deployment-data-status.sh
.PHONY: data-restore-status

data-init: guard-user ## Create a fresh managed PostgreSQL database and apply migrations
	@echo "==> Initializing an empty managed PostgreSQL database"
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" docker/release/initialize-deployment-data.sh
.PHONY: data-init

data-backup-preflight: guard-user ## Verify capacity and source of the managed production database
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" BACKUP_ROOT="$(BACKUP_ROOT)" \
		DEPLOY_BACKUP_DRY_RUN=1 docker/release/create-deployment-backup.sh
.PHONY: data-backup-preflight

data-backup: guard-user ## Create a verified backup of the managed production database
	@echo "==> Creating a verified PostgreSQL backup; periodic progress follows"
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" BACKUP_ROOT="$(BACKUP_ROOT)" \
		docker/release/create-deployment-backup.sh
.PHONY: data-backup

data-gar-releases: guard-user ## Show official GAR releases and full XML URLs
	$(PRODUCTION_COMPOSE) run --rm --no-deps maintenance bin/app gar:releases --json
.PHONY: data-gar-releases

data-gar-download: guard-user ## Download and atomically extract one official GAR full XML archive
	@test -n "$(GAR_URL)" || { echo "Set GAR_URL to the full_xml_url returned by make data-gar-releases." >&2; exit 1; }
	@echo "==> Downloading and verifying the selected official GAR release"
	$(PRODUCTION_COMPOSE) run --rm --no-deps \
		--env GAR_URL="$(GAR_URL)" --env GAR_SHA256="$(GAR_SHA256)" \
		maintenance /usr/local/bin/download-gar
.PHONY: data-gar-download

data-gar-extract: guard-user ## Verify and atomically extract an already transferred GAR full XML archive
	@test -n "$(GAR_ARCHIVE)" || { echo "Set GAR_ARCHIVE to the transferred ZIP path below /data/gar." >&2; exit 1; }
	@test -n "$(GAR_SHA256)" || { echo "Set GAR_SHA256 from gar-source-manifest.txt." >&2; exit 1; }
	@echo "==> Verifying and extracting the transferred GAR release without network access"
	$(PRODUCTION_COMPOSE) run --rm --no-deps \
		--env GAR_URL="" --env GAR_ARCHIVE="$(GAR_ARCHIVE)" \
		--env GAR_DESTINATION="$(GAR_DESTINATION)" \
		--env GAR_SHA256="$(GAR_SHA256)" maintenance /usr/local/bin/download-gar
.PHONY: data-gar-extract

data-gar-import: guard-user ## Import GAR regions 50/77 through COPY workers
	@echo "==> Importing GAR regions 50 and 77 with four COPY workers"
	@echo "==> For a live checkpoint snapshot, run 'make data-status' in a second terminal"
	$(PRODUCTION_COMPOSE) run --rm --no-deps maintenance \
		bin/app gar:import /data/gar/full --regions=50,77 --batch-size=50000 --workers=4
.PHONY: data-gar-import

data-address-rebuild: guard-user ## Build and validate the partitioned PostgreSQL address search model
	@echo "==> [1/3] Building the partitioned PostgreSQL address search projection"
	@echo "==> For a live checkpoint snapshot, run 'make data-status' in a second terminal"
	$(PRODUCTION_COMPOSE) run --rm --no-deps maintenance \
		bin/app gar:address-search:rebuild --batch-size=50000
	@echo "==> [2/3] Running deep integrity checks for regions 50 and 77"
	$(PRODUCTION_COMPOSE) run --rm --no-deps maintenance \
		bin/app gar:integrity --regions=50,77 --deep --only-failed
	@echo "==> [3/3] Checking exact regional projection parity"
	$(PRODUCTION_COMPOSE) run --rm --no-deps maintenance \
		bin/app gar:status --regions=50,77 --exact
.PHONY: data-address-rebuild

data-datamos-download: guard-user ## Download the official Moscow address snapshot into the maintenance data directory
	@echo "==> Downloading the official Data.Mos address snapshot"
	$(PRODUCTION_COMPOSE) run --rm --no-deps maintenance \
		bin/app datamos:address-registry:download /data/datamos/addressreestr.jsonl.gz
.PHONY: data-datamos-download

data-datamos-import: guard-user ## Import and enrich the address model from the downloaded Data.Mos snapshot
	@echo "==> Importing Data.Mos rows and enriching address search"
	$(PRODUCTION_COMPOSE) run --rm --no-deps maintenance \
		bin/app datamos:address-registry:import /data/datamos/addressreestr.jsonl.gz \
		--require-manifest --batch-size=5000 --truncate --enrich
.PHONY: data-datamos-import

data-opensearch: guard-user ## Start OpenSearch and rebuild its projection from PostgreSQL
	@echo "==> [1/3] Starting OpenSearch and waiting for health"
	$(PRODUCTION_COMPOSE) --profile opensearch up --detach --wait opensearch
	@echo "==> [2/3] Building a new versioned OpenSearch index from PostgreSQL"
	$(PRODUCTION_COMPOSE) run --rm --no-deps --env OPENSEARCH_ENABLED=1 maintenance \
		bin/app opensearch:reindex --batch-size=10000 --concurrency=8
	@echo "==> [3/3] Checking index, alias and source/target parity"
	$(PRODUCTION_COMPOSE) run --rm --no-deps --env OPENSEARCH_ENABLED=1 \
		maintenance bin/app opensearch:status
.PHONY: data-opensearch

data-status: guard-user ## Show live GAR import/rebuild checkpoints and active PostgreSQL work
	@echo "==> GAR operation checkpoints for regions 50 and 77"
	$(PRODUCTION_COMPOSE) run --rm --no-deps maintenance \
		bin/app gar:status --regions=50,77
	@echo "==> Active PostgreSQL statements, operations and GAR workers"
	$(PRODUCTION_COMPOSE) run --rm --no-deps maintenance bin/app gar:activity
.PHONY: data-status

deploy-start: guard-user ## Verify restored data, activate the immutable application and run bounded smoke
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" RELEASE_ENV_FILE="$(RELEASE_ENV_FILE)" \
		RELEASE_ARTIFACT_DIR="$(RELEASE_ARTIFACT_DIR)" DOCKER_PLATFORM="$(DOCKER_PLATFORM)" \
		docker/release/deploy-start.sh
.PHONY: deploy-start

deploy-update-preflight: guard-user ## Verify an existing managed deployment without changing it
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" DEPLOY_UPDATE_DRY_RUN=1 \
		DOCKER_PLATFORM="$(DOCKER_PLATFORM)" RELEASE_ARTIFACT_DIR="$(RELEASE_ARTIFACT_DIR)" \
		DEPLOY_BACKUP_DIR="$(DEPLOY_BACKUP_DIR)" \
		DEPLOY_SCHEMA_COMPATIBILITY="$(DEPLOY_SCHEMA_COMPATIBILITY)" \
		docker/release/update-deployment.sh
.PHONY: deploy-update-preflight

deploy-update: guard-user ## Quiesce and update an existing managed deployment in place
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" DOCKER_PLATFORM="$(DOCKER_PLATFORM)" \
		RELEASE_ARTIFACT_DIR="$(RELEASE_ARTIFACT_DIR)" \
		DEPLOY_BACKUP_DIR="$(DEPLOY_BACKUP_DIR)" \
		DEPLOY_SCHEMA_COMPATIBILITY="$(DEPLOY_SCHEMA_COMPATIBILITY)" \
		docker/release/update-deployment.sh $(DEPLOY_UPDATE_FLAGS)
.PHONY: deploy-update

deploy-handover: guard-user ## Record an explicit recovery branch and release a partial-state block
	COMPOSE_ENV_FILE="$(COMPOSE_ENV_FILE)" RELEASE_ENV_FILE="$(RELEASE_ENV_FILE)" \
		RELEASE_ARTIFACT_DIR="$(RELEASE_ARTIFACT_DIR)" \
		DEPLOY_RECOVERY_BRANCH="$(DEPLOY_RECOVERY_BRANCH)" \
		DEPLOY_HANDOVER_CONFIRM="$(DEPLOY_HANDOVER_CONFIRM)" \
		docker/release/deployment-handover.sh
.PHONY: deploy-handover

change-release: guard-user ## Verify/load the frozen image and recreate application processes only
	DOCKER_PLATFORM="$(DOCKER_PLATFORM)" RELEASE_ARTIFACT_DIR="$(RELEASE_ARTIFACT_DIR)" \
		docker/release/change-release.sh
.PHONY: change-release

verify-release: guard-user ## Verify the frozen release and payload without changing containers
	RELEASE_DRY_RUN=1 DOCKER_PLATFORM="$(DOCKER_PLATFORM)" \
		RELEASE_ARTIFACT_DIR="$(RELEASE_ARTIFACT_DIR)" docker/release/change-release.sh
.PHONY: verify-release

backup-data-preflight: guard-user ## Check PostgreSQL/Nominatim source and backup capacity without writing a dump
	BACKUP_DRY_RUN=1 BACKUP_COMPONENT="$(BACKUP_COMPONENT)" BACKUP_ROOT="$(BACKUP_ROOT)" \
		BACKUP_CONTAINER="$(BACKUP_CONTAINER)" BACKUP_DATABASE_NAME="$(BACKUP_DATABASE_NAME)" \
		BACKUP_DATABASE_USER="$(BACKUP_DATABASE_USER)" BACKUP_APPLICATION_REVISION="$(BACKUP_APPLICATION_REVISION)" \
		BACKUP_PROVENANCE_NAME="$(BACKUP_PROVENANCE_NAME)" \
		BACKUP_PROVENANCE_SHA256="$(BACKUP_PROVENANCE_SHA256)" \
		docker/backup/create-postgres-backup.sh
.PHONY: backup-data-preflight

backup-data: guard-user ## Create a verified application PostgreSQL or Nominatim logical backup
	BACKUP_COMPONENT="$(BACKUP_COMPONENT)" BACKUP_ROOT="$(BACKUP_ROOT)" \
		BACKUP_CONTAINER="$(BACKUP_CONTAINER)" BACKUP_DATABASE_NAME="$(BACKUP_DATABASE_NAME)" \
		BACKUP_DATABASE_USER="$(BACKUP_DATABASE_USER)" BACKUP_APPLICATION_REVISION="$(BACKUP_APPLICATION_REVISION)" \
		BACKUP_PROVENANCE_NAME="$(BACKUP_PROVENANCE_NAME)" \
		BACKUP_PROVENANCE_SHA256="$(BACKUP_PROVENANCE_SHA256)" \
		docker/backup/create-postgres-backup.sh
.PHONY: backup-data

verify-data-backup: guard-user ## Verify backup bytes, checksum and pg_restore table of contents read-only
	BACKUP_DIR="$(BACKUP_DIR)" VERIFY_CONTAINER="$(VERIFY_CONTAINER)" \
		docker/backup/verify-postgres-backup.sh
.PHONY: verify-data-backup

restore-data-preflight: guard-user ## Validate a shadow restore target without creating a database
	RESTORE_DRY_RUN=1 BACKUP_DIR="$(BACKUP_DIR)" RESTORE_CONTAINER="$(RESTORE_CONTAINER)" \
		RESTORE_DATABASE="$(RESTORE_DATABASE)" RESTORE_DATABASE_OWNER="$(RESTORE_DATABASE_OWNER)" \
		RESTORE_ADMIN_USER="$(RESTORE_ADMIN_USER)" docker/backup/restore-postgres-shadow.sh
.PHONY: restore-data-preflight

restore-data-shadow: guard-user ## Restore a backup only into an explicitly confirmed absent shadow database
	BACKUP_DIR="$(BACKUP_DIR)" RESTORE_CONTAINER="$(RESTORE_CONTAINER)" \
		RESTORE_DATABASE="$(RESTORE_DATABASE)" RESTORE_DATABASE_OWNER="$(RESTORE_DATABASE_OWNER)" \
		RESTORE_ADMIN_USER="$(RESTORE_ADMIN_USER)" RESTORE_CONFIRM="$(RESTORE_CONFIRM)" \
		docker/backup/restore-postgres-shadow.sh
.PHONY: restore-data-shadow

install: guard-user ## Install Composer dependencies
	$(COMPOSE) run --rm --no-deps app composer install
.PHONY: install

up: guard-user ## Start all services without rebuilding images
	$(COMPOSE) up --detach --no-build --remove-orphans
.PHONY: up

down: ## Stop services without deleting persistent data
	$(COMPOSE) down --remove-orphans
.PHONY: down

restart: down up ## Restart the development stack
.PHONY: restart

migrate: guard-user ## Apply application database migrations
	$(COMPOSE) run --rm --no-deps app bin/app migrate:up --force-yes
.PHONY: migrate

datamos-download: guard-user ## Download an official Data.Mos snapshot and provenance manifest
	$(COMPOSE) run --rm --no-deps --env DATAMOS_API_KEY \
		--volume "$(DATA_HOST_PATH):/data:rw" app \
		bin/app datamos:address-registry:download \
		/data/datamos/addressreestr.jsonl.gz $(DATAMOS_DOWNLOAD_FLAGS)
.PHONY: datamos-download

worker-up: guard-user ## Migrate and start both durable worker services
	$(COMPOSE) up --detach --no-build postgres
	$(MAKE) migrate
	$(COMPOSE) --profile worker up --detach --no-build worker-address worker-runtime
.PHONY: worker-up

worker-down: ## Stop both durable worker services
	$(COMPOSE) --profile worker stop worker-address worker-runtime
.PHONY: worker-down

worker-logs: ## Follow both durable worker service logs
	$(COMPOSE) --profile worker logs --follow worker-address worker-runtime
.PHONY: worker-logs

worker-status: guard-user ## Show durable worker and child status
	$(WORKER_CLI) worker:status --group=geo-registry --children
.PHONY: worker-status

worker-pause: guard-user ## Pause new claims for both workers
	$(WORKER_CLI) worker:pause --worker-name=geo-registry-address --reason="make worker-pause"
	$(WORKER_CLI) worker:pause --worker-name=geo-registry-runtime --reason="make worker-pause"
.PHONY: worker-pause

worker-resume: guard-user ## Resume claims for both workers
	$(WORKER_CLI) worker:resume --worker-name=geo-registry-address --reason="make worker-resume"
	$(WORKER_CLI) worker:resume --worker-name=geo-registry-runtime --reason="make worker-resume"
.PHONY: worker-resume

worker-drain: guard-user guard-worker-instance ## Drain one exact worker instance after its current job
	$(WORKER_CLI) worker:drain --worker-instance-id="$(WORKER_INSTANCE_ID)" --reason="make worker-drain"
.PHONY: worker-drain

worker-restart: guard-user guard-worker-instance ## Restart one exact worker instance under its supervisor
	$(WORKER_CLI) worker:restart --worker-instance-id="$(WORKER_INSTANCE_ID)" --reason="make worker-restart"
.PHONY: worker-restart

logs: ## Follow logs; set SERVICE=app to filter
	$(COMPOSE) logs --follow $(SERVICE)
.PHONY: logs

ps: ## Show container and health status
	$(COMPOSE) ps
.PHONY: ps

check: guard-user ## Run formatting, strict PHPStan, and Testo
	$(COMPOSE) run --rm --no-deps app composer check
.PHONY: check

registry-check: guard-user ## Compile and validate the explicit MessageBus registry
	$(COMPOSE) run --rm --no-deps app composer registry:check
.PHONY: registry-check

architecture-check: guard-user ## Verify application and module dependency directions
	$(COMPOSE) run --rm --no-deps app composer deptrac
.PHONY: architecture-check

contract: guard-user ## Validate OpenAPI and Postman contract artifacts
	$(COMPOSE) run --rm --no-deps app composer test:contract
.PHONY: contract

fix: guard-user ## Apply PHP formatting
	$(COMPOSE) run --rm --no-deps app composer cs-fix
.PHONY: fix

doctor: ## Validate the resolved Compose configuration
	POSTGRES_CAPACITY_CHECK=0 POSTGRES_TUNING_PROFILE=dev \
		POSTGRES_PROFILE_FILE=config/postgres/dev.env COMPOSE_ENV_FILE=/dev/null \
		SERVER_MIN_FREE_GB= SERVER_MIN_MEMORY_GB= $(POSTGRES_TUNING_CHECK)
	POSTGRES_CAPACITY_CHECK=0 POSTGRES_TUNING_PROFILE=prod \
		POSTGRES_PROFILE_FILE=config/postgres/prod.env COMPOSE_ENV_FILE=/dev/null \
		SERVER_MIN_FREE_GB= SERVER_MIN_MEMORY_GB= $(POSTGRES_TUNING_CHECK)
	$(COMPOSE) config --quiet
	$(INTEGRATION_COMPOSE) config --quiet
	COMPOSE_ENV_FILE=config/prod.secrets.env.example \
		RELEASE_ENV_FILE=docker/compose/prod/release.env \
		RELEASE_SOURCE_IDENTITY_ONLY=1 \
		$(PRODUCTION_COMPOSE) config --quiet
	docker compose --env-file config/prod.secrets.env.example config --quiet
	docker compose --env-file config/prod.secrets.env.example \
		--file compose.yaml --file compose.override.yaml.example \
		--profile maintenance --profile opensearch config --quiet
.PHONY: doctor

prod-config: guard-user ## Validate production Compose without printing interpolated secrets
	$(PRODUCTION_COMPOSE) config --quiet
.PHONY: prod-config

prod-up: guard-user ## Start the production PostgreSQL and immutable application processes
	$(PRODUCTION_COMPOSE) up --detach
.PHONY: prod-up

prod-down: guard-user ## Stop production application processes without stopping managed data services
	$(PRODUCTION_COMPOSE) stop app worker-address worker-runtime
.PHONY: prod-down

prod-ps: guard-user ## Show production application process status
	$(PRODUCTION_COMPOSE) ps
.PHONY: prod-ps

postgres-doctor: guard-user ## Validate the selected PostgreSQL profile and host capacity
	$(POSTGRES_TUNING_CHECK)
.PHONY: postgres-doctor

integration-up: guard-user ## Start isolated PostgreSQL and OpenSearch test resources
	$(INTEGRATION_COMPOSE) up --detach --wait --no-build --remove-orphans
.PHONY: integration-up

integration-down: guard-user ## Stop and remove isolated integration resources
	$(INTEGRATION_COMPOSE) down --remove-orphans
.PHONY: integration-down

test-integration: guard-user ## Run real PostgreSQL and OpenSearch integration tests
	docker/scripts/run-integration-tests.sh
.PHONY: test-integration

server-source-bundle: guard-user ## Package the clean application source and locked package identity for transfer
	SERVER_SOURCE_OUTPUT="$(SERVER_SOURCE_OUTPUT)" docker/scripts/create-server-source-bundle.sh
.PHONY: server-source-bundle

server-preflight: guard-user ## Validate a data server without starting or changing services
	GAR_SOURCE="$(GAR_SOURCE)" \
		SERVER_STORAGE_PATH="$(SERVER_STORAGE_PATH)" \
		SERVER_MIN_FREE_GB="$(SERVER_MIN_FREE_GB)" \
		SERVER_MIN_MEMORY_GB="$(SERVER_MIN_MEMORY_GB)" \
		docker/scripts/server-preflight.sh
.PHONY: server-preflight

smoke: ## Probe the running HTTP service and its integrations
	APP_BASE_URL=$${APP_BASE_URL:-http://127.0.0.1:$${APP_PORT:-8080}} docker/scripts/smoke-check.sh
.PHONY: smoke

load-check: guard-user ## Run the bounded HTTP load gate inside the running app container
	$(COMPOSE) exec app bin/app server:load-check "$(LOAD_CHECK_URL)" \
		--requests="$(LOAD_CHECK_REQUESTS)" \
		--concurrency="$(LOAD_CHECK_CONCURRENCY)" \
		--max-failures="$(LOAD_CHECK_MAX_FAILURES)" \
		--max-p95-ms="$(LOAD_CHECK_MAX_P95_MS)" $(LOAD_CHECK_FLAGS)
.PHONY: load-check

load-search: guard-user ## Run the external mixed regional address-search load gate with k6
	ADDRESS_LOAD_BASE_URL="$(ADDRESS_LOAD_BASE_URL)" \
		ADDRESS_LOAD_CONTRACT="$(ADDRESS_LOAD_CONTRACT)" \
		ADDRESS_LOAD_VARIANT="$(ADDRESS_LOAD_VARIANT)" \
		ADDRESS_LOAD_VUS="$(ADDRESS_LOAD_VUS)" \
		ADDRESS_LOAD_DURATION="$(ADDRESS_LOAD_DURATION)" \
		ADDRESS_LOAD_TIMEOUT="$(ADDRESS_LOAD_TIMEOUT)" \
		ADDRESS_LOAD_MAX_P95_MS="$(ADDRESS_LOAD_MAX_P95_MS)" \
		ADDRESS_LOAD_MAX_P99_MS="$(ADDRESS_LOAD_MAX_P99_MS)" \
		docker/scripts/run-address-search-load.sh
.PHONY: load-search

smoke-release: registry-check ## Run strict executable Postman parity against prepared release data
	POSTMAN_COLLECTION="$(POSTMAN_COLLECTION)" \
		POSTMAN_ENVIRONMENT="$(POSTMAN_ENVIRONMENT)" \
		RELEASE_ARTIFACT_DIR="$(RELEASE_ARTIFACT_DIR)" \
		RELEASE_RUN_NAME="$(RELEASE_RUN_NAME)" \
		POSTMAN_BASE_URL=$${POSTMAN_BASE_URL:-http://host.docker.internal:$${APP_PORT:-8080}} \
		docker/scripts/run-release-smoke.sh
.PHONY: smoke-release

smoke-release-prod: guard-user ## Run registry and strict Postman gates against the exact production image
	$(PRODUCTION_COMPOSE) run --rm --no-deps app \
		bin/app message-bus:registry:check --no-interaction
	POSTMAN_COLLECTION="$(POSTMAN_COLLECTION)" \
		POSTMAN_ENVIRONMENT="$(POSTMAN_ENVIRONMENT)" \
		RELEASE_ARTIFACT_DIR="$(RELEASE_ARTIFACT_DIR)" \
		RELEASE_RUN_NAME="$(RELEASE_RUN_NAME)" \
		POSTMAN_BASE_URL=$${POSTMAN_BASE_URL:-http://host.docker.internal:$${APP_PORT:-8080}} \
		docker/scripts/run-release-smoke.sh
.PHONY: smoke-release-prod

help:
	@awk 'BEGIN {FS=":.*?## "} /^[a-zA-Z0-9_-]+:.*## / {printf "%-16s %s\n", $$1, $$2}' $(MAKEFILE_LIST)
.PHONY: help

.DEFAULT_GOAL := help
