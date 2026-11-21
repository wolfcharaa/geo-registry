# Новый Сервер Полностью Из Offline Media

Этот runbook связывает производство media, физический перенос и первую
активацию нового production core в один порядок. Подробные команды проверки и
форматы остаются в [offline release](offline-release.md); здесь зафиксированы
точки перехода между transport, host bootstrap и data lifecycle.

Runbook не устанавливает ОС или Docker, не включает Nominatim и не разрешает
restore поверх существующей database. Target заранее имеет утверждённые Linux
`ID`/`VERSION_ID`, Docker Engine, Compose `2.24.4+`, deployment user, local
Docker context, storage, secrets и независимо provisioned release/media
`allowed_signers`. До подключения release media оба trust anchors должны пройти
[offline trust doctor](offline-signing-trust.md#3-доказать-exact-trust-set) с
fingerprints, полученными по отдельному административному каналу.

## 1. Выбрать Ровно Один Результат

| Результат | Scope | Data в media | Data-команда на target |
| --- | --- | --- | --- |
| Быстрый перенос готового core | `new-host-core` | application PostgreSQL backup | `make data-restore` |
| Fresh bootstrap без backup | `new-host-core` | официальный full GAR XML ZIP | `make data-init`, затем GAR import/rebuild |
| Любой из путей с fuzzy projection | `new-host-opensearch` | тот же выбранный data artifact | после PostgreSQL выполнить `make data-opensearch` |

Backup и raw GAR можно перевезти вместе как два recovery inputs, но на target
в одной bootstrap-сессии выбирается только restore либо fresh import.
OpenSearch index не перевозится: он перестраивается из `address_search`.

## 2. На Producer Собрать И Подписать Release

Подготовьте exact tag/image по
[source release](source-release.md), затем задайте `RELEASE_HOST_OS_ID` и
`RELEASE_HOST_OS_VERSION_ID` из утверждённого target `/etc/os-release`.
Соберите нужный new-host scope и data variant по разделу
[подготовки release](offline-release.md#подготовка-релиза).

До записи на носитель должны существовать:

```text
release-geo-registry-<tag>-<new-host-scope>-offline.tar
release-geo-registry-<tag>-<new-host-scope>-offline.tar.sha256
release-geo-registry-<tag>-<new-host-scope>-offline.tar.sha256.sig
```

Private signing key остаётся на producer. Если один `.tar` не помещается на
filesystem носителя, создайте signed chunked directory по
[процедуре физического носителя](offline-release.md#подготовка-физического-носителя).
Штатный unmount/eject является частью передачи; успешный copy или `mv` не
доказывает flush removable media.

## 3. На Target Проверить Media До Исполнения

Сначала под deployment user получите `status=ready` от independently
provisioned trust doctor. Не используйте public key или fingerprint с release
media для создания этого доверия.

Для chunked directory сначала независимо проверьте signature
`media-manifest.txt`, hash `media-tooling.sha256` и весь tooling, как описано в
[offline runbook](offline-release.md#подготовка-физического-носителя). Только
после этого запускайте `ASSEMBLE.sh` dry-run и assembly.

Для готового outer archive выполните signature/checksum bootstrap и
`HOST-CHECK.sh` из раздела
[установки с носителя](offline-release.md#установка-с-носителя). Используйте:

- `OFFLINE_EXPECTED_SCOPE=new-host-core` либо `new-host-opensearch`;
- `OFFLINE_DELIVERY_INTENT=new-host-restore` либо `new-host-fresh`;
- exact local `DEPLOY_EXPECTED_DOCKER_CONTEXT`.

Продолжайте только при `status=ready`. OS mismatch, другой scope/intent,
недостающий data artifact, неподходящая platform/Compose version или capacity
blocker являются stop condition до любой установки или `docker load`.

## 4. Установить Release И Создать Checkout

Сначала выполните installer dry-run, затем атомарную установку versioned
release directory и dry-run `BOOTSTRAP.sh`. После успешного bootstrap должен
существовать новый checkout exact annotated tag, например:

```text
/srv/apps/geo-registry/
/srv/apps/geo-registry/docker/data/release/<tag>/source-manifest.txt
/srv/apps/geo-registry/docker/data/release/<tag>/release-artifact.env
```

Для следующих команд зафиксируйте установленную version один раз:

```shell
export RELEASE_VERSION='v1.0.0'
```

Команды находятся в той же
[процедуре установки](offline-release.md#установка-с-носителя). Не копируйте
отдельные scripts или manifest из ветки `main` в уже установленный versioned
release.

## 5. Подготовить Target И Загрузить Images

В новом checkout задайте один target contract на всю сессию:

```shell
cd /srv/apps/geo-registry
export DEPLOY_TARGET='approved-target-label'
export DEPLOY_EXPECTED_DOCKER_CONTEXT='approved-local-context'
export DEPLOY_CONFIRM_TARGET="${DEPLOY_TARGET}"

make deploy-init
make deploy-doctor
make deploy-image DOCKER_PLATFORM=linux/amd64
make deploy-port-preflight
```

`deploy-image` использует только проверенный local archive и после `docker
load` сверяет image ID/platform для application, PostgreSQL и, если выбран,
OpenSearch. New-host scope не разрешает registry fallback.

## 6A. Restore Готового PostgreSQL

Опубликуйте backup из установленного release directory сначала dry-run, затем
обычным вызовом `extract-release-data`. Если backup хранится вне checkout:

```shell
make extract-release-data \
  RELEASE_EXTRACT_DIR="/srv/releases/geo-registry/${RELEASE_VERSION}" \
  BACKUP_ROOT=/srv/backups/geo-registry \
  RELEASE_DATA_DRY_RUN=1
make extract-release-data \
  RELEASE_EXTRACT_DIR="/srv/releases/geo-registry/${RELEASE_VERSION}" \
  BACKUP_ROOT=/srv/backups/geo-registry

make data-restore \
  DEPLOY_RESTORE_FLAGS="--backup-dir=/srv/backups/geo-registry/application-postgres-${RELEASE_VERSION}"
make data-restore-status
```

`data-restore-status` должен разрешить application validation. Не повторяйте
restore при `restore-active` или существующей database. Полный смысл состояний
описан в [runbook с готовым backup](deploy-with-backup.md#4-восстановить-postgresql).

## 6B. Fresh Import Из GAR Source

Опубликуйте `gar-full.zip` и provenance manifest через
`extract-release-gar-source`, затем выполните только local data path:

```shell
export GAR_VERSION_ID='approved-version-id'
export GAR_SOURCE_SHA256='64-lowercase-hex-from-gar-source-manifest'

mkdir -p "$PWD/docker/data/gar"
make extract-release-gar-source \
  RELEASE_EXTRACT_DIR="/srv/releases/geo-registry/${RELEASE_VERSION}" \
  GAR_SOURCE_ROOT="$PWD/docker/data/gar" \
  RELEASE_GAR_SOURCE_DRY_RUN=1
make extract-release-gar-source \
  RELEASE_EXTRACT_DIR="/srv/releases/geo-registry/${RELEASE_VERSION}" \
  GAR_SOURCE_ROOT="$PWD/docker/data/gar"

make data-init
make data-gar-extract \
  GAR_ARCHIVE="/data/gar/version-${GAR_VERSION_ID}/gar-full.zip" \
  GAR_SHA256="${GAR_SOURCE_SHA256}"
make data-gar-import
make data-address-rebuild
make data-backup-preflight
make data-backup
```

Точный порядок публикации source directory и external `/data` bind находится в
[offline-ветке source runbook](deploy-from-sources.md#offline-вариант-без-скачивания-на-target).
`data-gar-extract` не имеет URL fallback: отсутствие local ZIP завершает
операцию ошибкой.

## 7. Построить Optional OpenSearch И Активировать

Только для `new-host-opensearch`, когда PostgreSQL и `address_search` уже
готовы:

```shell
make data-opensearch
```

Первая активация нового сервера всегда выполняется полным gate:

```shell
make deploy-start DOCKER_PLATFORM=linux/amd64
make prod-ps
make deploy-smoke
```

Не заменяйте её прямым `make change-release`: тот target переключает только
application processes и не владеет полным first-install data gate. Success —
exact release/image подтверждены, restore/import не активен, GAR `50/77` и
projection parity проходят, HTTP health и representative address search green.

## Если Выполнение Остановилось

- До installer/bootstrap mutation безопасно исправьте media/host blocker и
  повторите соответствующий dry-run.
- Во время restore используйте `make data-restore-status`; не создавайте новую
  database и не повторяйте restore вслепую.
- Во время GAR pipeline используйте `make data-status`; compatible operation
  возобновляется штатными командами.
- После application mutation сохраните deployment evidence и выберите recovery
  branch по [release runbook](release-deploy.md#recovery-и-диагностика).
- `docker compose down -v`, автоматический restore и удаление предыдущего
  release не являются recovery-командами.
