# Offline Release И Rollback

Offline release всегда переносит immutable application runtime и выбирает один
из трёх явных scopes:

- `app-update` содержит только application image и предназначен для host, где
  PostgreSQL image уже доступен локально либо может быть получен из registry;
- `new-host-core` содержит application и exact PostgreSQL images из rendered
  production Compose и поддерживает core bootstrap без registry access;
- `new-host-opensearch` добавляет к core exact OpenSearch image из rendered
  optional profile, чтобы projection можно было построить без registry.

Все scopes по умолчанию code-only. Два независимых флага добавляют data
artifacts, не встраивая их в image:

- `RELEASE_INCLUDE_APPLICATION_DATA=1` — проверенный logical dump application
  PostgreSQL для короткого restore-path;
- `RELEASE_INCLUDE_GAR_SOURCE=1` — официальный full GAR XML ZIP с provenance
  для fresh import без доступа к сети; только для `new-host-core` и
  `new-host-opensearch`.

Для полностью изолированного нового host выберите один путь либо явно включите
оба как независимые recovery inputs. Если нужен OpenSearch, используйте
`new-host-opensearch`; переносится image, а не index.

`new-host-opensearch` переносит только image: OpenSearch index не является
canonical backup и после restore строится заново из `address_search` командой
`make data-opensearch`. Nominatim сохраняет отдельный image/data lifecycle и не
входит ни в один application release scope; текущая граница и незакрытая
автоматизация перечислены в [Nominatim lifecycle](nominatim-lifecycle.md).

## Граница Полной Автономности

`new-host-core` и `new-host-opensearch` делают автономной доставку application
core: registry, Git remote и официальный GAR endpoint на target не нужны, если
в transport включён выбранный data-path. Это не установочный образ операционной
системы. До переноса на target уже должны быть установлены Linux, Docker Engine,
Docker Compose `2.24.4+`, Git, Make и системные утилиты, перечисленные
`HOST-CHECK.sh`. Для new-host scope release manifest также связывается с exact
`ID` и `VERSION_ID` из утверждённого target `/etc/os-release`; произвольный
«совместимый Linux» не считается той же платформой. Archive не устанавливает
эту ОС, не создаёт deployment user, Docker context, filesystem/RAID, firewall,
secrets или signer trust anchor.

Полная offline-доставка core имеет один из трёх явных intents:

| Intent | Обязательный scope | Обязательные данные в том же transport |
| --- | --- | --- |
| `new-host-restore` | `new-host-core` либо `new-host-opensearch` | verified application PostgreSQL backup |
| `new-host-fresh` | `new-host-core` либо `new-host-opensearch` | официальный full GAR XML ZIP с provenance |
| `new-host-restore-and-fresh` | `new-host-core` либо `new-host-opensearch` | оба независимых data-path |

`app-update` использует intent `update` и не является полным bootstrap нового
сервера: PostgreSQL и другие support images должны уже быть доступны локально.
Nominatim не относится к application core и остаётся отдельной delivery-веткой.

`HOST-CHECK.sh` поставляется внутри transport и до установки read-only
проверяет checksum, intent/scope/data binding, Linux/platform, локальный Docker
context, Engine, Compose version и `config --hash`, системные команды и место в
Docker root. Manifest переносит текущую границу production profile: минимум
`8 CPU / 32 GiB RAM / 192 GiB free disk`, рекомендация
`16 CPU / 48 GiB / 384 GiB`. Disk gate берёт максимум из profile minimum и
размера image archive плюс `OFFLINE_DOCKER_RESERVE_GB`. Проверка не оценивает
будущий рост конкретного PostgreSQL dataset сверх profile minimum, поэтому
capacity plan для базы и backup остаётся отдельным обязательным входом.

## Артефакты

Code-only flat archive содержит двенадцать файлов в корне:

```text
release-geo-registry-vX.Y.Z.bundle
source-linux-amd64.tar
source-manifest.txt
release-artifact.env
INSTALL.sh
HOST-CHECK.sh
BOOTSTRAP.sh
release-lib.sh
shell-runtime-lib.sh
release-state-lib.sh
RELEASE.md
DEPLOY.md
```

`release-artifact.env` связывает prepared source OID/config revision с exact
image digest и ID и после установки должен лежать рядом с
`source-manifest.txt` в `docker/data/release/<tag>/` на target. `INSTALL.sh` и
три библиотеки — versioned bootstrap installer: они позволяют проверить и
атомарно установить transport на чистом host без заранее полученного checkout.
`HOST-CHECK.sh` использует те же versioned библиотеки и отделяет готовность
операционной среды от целостности release directory. Новый manifest явно
объявляет capability `host_doctor=HOST-CHECK.sh`; старый v3 transport без этого
поля сохраняет прежний точный member list и проверяется своим versioned
runbook, но не должен выдаваться за media с host-readiness gate.
`BOOTSTRAP.sh` атомарно создаёт detached checkout exact annotated tag и
публикует verified image payload/manifest/identity в его ignored artifact
directory. На одном filesystem большой image tar передаётся hardlink без
второй физической копии; между filesystems выполняется обычное копирование.

Transport archive и отдельный checksum-файл включают scope в имя, например
`release-geo-registry-vX.Y.Z-app-update-offline.tar` либо
`release-geo-registry-vX.Y.Z-new-host-core-offline.tar` либо
`release-geo-registry-vX.Y.Z-new-host-opensearch-offline.tar` и соответствующий
`.sha256`. Для publisher-authenticated transport рядом создаётся detached
`.sha256.sig`: OpenSSH signature с namespace `geo-registry-offline-release`
защищает точное содержимое checksum sidecar. Checksum и signature не
вкладываются внутрь проверяемого tar.

Без signature это `integrity-only`: checksum сам по себе не подтверждает
издателя, если атакующий может заменить и archive, и checksum. Signature
подтверждает издателя только когда target получил `allowed_signers` и ожидаемый
principal заранее, отдельно от transport media.
Provisioning, exact fingerprint verification и rotation этого trust anchor
описаны в [offline signing trust](offline-signing-trust.md). Выполните doctor
до первого `ssh-keygen -Y verify` для содержимого release media.

Backup-data вариант содержит дополнительный файл:

```text
application-postgres-backup.tar
```

Source-data вариант содержит ещё два независимых файла:

```text
gar-source-manifest.txt
gar-full.zip
```

Если включены оба data-флага, flat archive содержит все три файла. Состав не
выводится из имени: authoritative значения — `data_bundle` и
`gar_source_bundle` во внешнем manifest.

В `app-update` файл `source-linux-amd64.tar` содержит self-contained application
image с HTTP и worker runtime; в `new-host-core` тот же payload дополнительно
содержит exact PostgreSQL image, а `new-host-opensearch` — ещё и exact
OpenSearch image. `source-manifest.txt` связывает release commit, исходный commit
image, source references двух locked MessageBus packages, platform, frozen
tag, config revision, registry digest, local image ID/config digest, размер и
SHA-256 Docker archive, offline scope и достигнутый assurance level. Для каждого
image фиксируются role, reference, digest, ID и platform. Для new-host media
поля `host_os_contract=exact-os-release`, `host_os_id` и
`host_os_version_id` фиксируют утверждённую host platform; для `app-update`
остаётся `host_os_contract=preprovisioned`, потому что ОС уже является частью
существующего managed target. После `docker load`
tooling требует совпадения всего image set с manifest. Git bundle
содержит application release branch и annotated tag. Библиотеки уже находятся
в `vendor` внутри image; для сборки нового image нужен application repository
и доступ к Composer dist archives, но не соседние library checkout.

Новые payloads используют `manifest_format=3`. Legacy v1/v2 остаются читаемыми
из versioned releases, но v2 не даёт отдельного image-ID proof и не должен
выдаваться за новый manifest contract.

`application-postgres-backup.tar` содержит ровно custom-format
`application-postgres.dump` и его `manifest.txt`. Внешний `source-manifest.txt`
дополнительно фиксирует SHA-256 data archive, dump SHA-256, время backup и
release commit. Архив содержит production data без пароля: передавайте и
храните его как защищённый backup, а не как публичный release asset.

`gar-source-manifest.txt` фиксирует официальный `version_id`, release date,
исходный HTTPS `full_xml_url`, время получения, имя, размер и SHA-256
неизменённого `gar-full.zip`. Producer требует заранее зафиксированный checksum,
проверяет ZIP и наличие GAR XML members, запрещает unsafe paths и archive внутри
Git checkout. Это публичный source dataset, но checksum всё равно даёт только
`integrity-only`, пока URL/значение не получены через доверенный канал.

## Подготовка Релиза

Release version использует формат `vMAJOR.MINOR.PATCH`. Это должна быть новая,
ещё не существующая версия. Начинать нужно с clean `main` и актуального
`app/composer.lock`. Сначала подготовьте source identity:

```shell
make prepare-release-source \
  DOCKER_IMAGE_PREFIX=registry.example/namespace/geo-registry \
  RELEASE_VERSION=v1.0.0 \
  DOCKER_PLATFORM=linux/amd64

git diff -- docker/compose/prod/compose.yaml docker/compose/prod/release.env
git add docker/compose/prod/compose.yaml docker/compose/prod/release.env
git commit -m "CHORE(release): Подготовлен релиз v1.0.0"
git tag -a v1.0.0 -m "Release v1.0.0"
```

Только после того как annotated tag указывает на текущий HEAD, соберите image:

```shell
make build-production \
  DOCKER_IMAGE_PREFIX=registry.example/namespace/geo-registry \
  RELEASE_VERSION=v1.0.0 \
  DOCKER_PLATFORM=linux/amd64
```

Команда печатает `APP_IMAGE_DIGEST`. Freeze фиксирует digest в ignored artifact
identity, не меняя tracked source или tag:

```shell
make freeze-release \
  DOCKER_IMAGE_PREFIX=registry.example/namespace/geo-registry \
  RELEASE_VERSION=v1.0.0 \
  APP_IMAGE_DIGEST=sha256:<digest> \
  DOCKER_PLATFORM=linux/amd64
```

Freeze проверяет exact local image, platform, runtime extensions, autoload,
совпадение image source revision с peeled tag OID и атомарно создаёт
`docker/data/release/v1.0.0/release-artifact.env`. После него tracked tree и refs
должны остаться неизменными:

```shell
git status --short
test -f docker/data/release/v1.0.0/release-artifact.env
```

Image строится непосредственно из final tagged commit; post-build release
commit отсутствует. Существующий tag перемещать или переиспользовать запрещено.
Полный tag gate находится в
`docs/deployment/source-release.md` в repository checkout.

После commit/tag выберите scope. Для routine update:

```shell
make release-offline \
  RELEASE_OFFLINE_SCOPE=app-update \
  DOCKER_PLATFORM=linux/amd64
```

Для new-host media сначала задайте exact утверждённую ОС target:

```shell
export APPROVED_HOST_OS_ID='<ID from approved target /etc/os-release>'
export APPROVED_HOST_OS_VERSION_ID='<VERSION_ID from approved target /etc/os-release>'
export RELEASE_HOST_OS_ID="${APPROVED_HOST_OS_ID}"
export RELEASE_HOST_OS_VERSION_ID="${APPROVED_HOST_OS_VERSION_ID}"
```

Оба значения берутся из target inventory и должны точно совпадать с его
`/etc/os-release`; значения producer host не подставляются автоматически. Для
нового изолированного core host:

```shell
make release-offline \
  RELEASE_OFFLINE_SCOPE=new-host-core \
  DOCKER_PLATFORM=linux/amd64
```

Для изолированного host с OpenSearch projection:

```shell
make release-offline \
  RELEASE_OFFLINE_SCOPE=new-host-opensearch \
  DOCKER_PLATFORM=linux/amd64
```

Команда повторно проверяет image, создаёт atomic Docker archive и manifest,
проверяет Git bundle в пустом bare repository и собирает flat transport tar в
корне проекта. Все промежуточные payloads находятся в ignored
`docker/data/release/<tag>/`. Готовые `.tar` и `.tar.sha256` не
перезаписываются: существующий artifact нужно сначала перенести в versioned
protected storage.

Payload и transport assembly сериализованы ignored `flock` на пару
release/platform. Одновременный producer завершается до записи artifacts.
Scope является частью reuse binding: один artifact directory нельзя молча
переключить между `app-update`, `new-host-core` и `new-host-opensearch`.
Выберите scope до создания payload; для другого варианта используйте отдельный
подготовленный release artifact lifecycle.
Список retained candidates проверяется без удаления:

```shell
make release-candidates
```

Успешные `offline-payload` и `offline-exported` записываются в накопительный
`phase-manifest.txt`. Повторный запуск проверяет release/config identity,
platform, offline scope, image digest/ID, data bundle identity, GAR source
bundle/SHA-256, archive path, size и SHA-256. Совпавший artifact
переиспользуется без `docker save` или повторной упаковки; отсутствие либо
изменение verified файла является ошибкой, а не разрешением молча пересобрать
тот же release.

Чтобы сразу снять transaction-consistent dump из запущенного application
PostgreSQL и включить его в тот же transport archive, сначала остановите новые
jobs/import/rebuild согласно backup runbook, затем выполните:

```shell
make release-offline \
  RELEASE_OFFLINE_SCOPE=new-host-core \
  DOCKER_PLATFORM=linux/amd64 \
  RELEASE_INCLUDE_APPLICATION_DATA=1 \
  RELEASE_DATA_CONTAINER=<application-postgres-container> \
  RELEASE_DATA_RESERVE_GB=10
```

Если verified backup уже создан, исключите повторный `pg_dump`:

```shell
make release-offline \
  RELEASE_OFFLINE_SCOPE=new-host-core \
  DOCKER_PLATFORM=linux/amd64 \
  RELEASE_INCLUDE_APPLICATION_DATA=1 \
  RELEASE_DATA_BACKUP_DIR=/srv/backups/geo-registry/application-postgres-<UTC> \
  RELEASE_DATA_CONTAINER=<compatible-postgres-container>
```

Оба пути проверяют SHA-256, `pg_restore --list`, PostgreSQL major и точное
совпадение `application_revision` с release commit. Без явного флага data
archive не создаётся и не включается.

Для source-based bootstrap сохраните выбранную строку из
`make data-gar-releases`, скачайте полный ZIP в защищённое внешнее хранилище и
зафиксируйте SHA-256. Имя файла должно быть `gar-full.zip`, а путь — абсолютным и
вне Git checkout:

```shell
make release-offline \
  RELEASE_OFFLINE_SCOPE=new-host-core \
  DOCKER_PLATFORM=linux/amd64 \
  RELEASE_INCLUDE_GAR_SOURCE=1 \
  RELEASE_GAR_SOURCE_ARCHIVE=/srv/release-inputs/gar/gar-full.zip \
  RELEASE_GAR_SOURCE_SHA256='<64 lowercase hex>' \
  RELEASE_GAR_VERSION_ID='<version_id>' \
  RELEASE_GAR_RELEASE_DATE='<YYYY-MM-DD>' \
  RELEASE_GAR_SOURCE_URL='<full_xml_url>' \
  RELEASE_GAR_ACQUIRED_AT='<YYYY-MM-DDTHH:MM:SSZ>' \
  RELEASE_OFFLINE_RESERVE_GB=1
```

`RELEASE_GAR_SOURCE_SHA256` обязателен: producer не подменяет expected value
самостоятельно вычисленным. `RELEASE_GAR_RELEASE_DATE` и `version_id` берутся из
официального metadata response, `ACQUIRED_AT` описывает фактическое получение
этого ZIP. При необходимости к тому же вызову добавляется
`RELEASE_INCLUDE_APPLICATION_DATA=1` с backup-параметрами выше.

До записи producer суммирует точные размеры всех transport members и требует на
filesystem итогового tar ещё `RELEASE_OFFLINE_RESERVE_GB` свободного места
(по умолчанию `1`). Raw ZIP не копируется в staging, но исходник и готовый tar
существуют одновременно. Проверяйте также ёмкость и filesystem носителя до
копирования `.tar` и `.sha256`.

Проверка состава:

```shell
tar -tf release-geo-registry-v1.0.0-app-update-offline.tar
sha256sum --check release-geo-registry-v1.0.0-app-update-offline.tar.sha256
```

Если для environment утверждён release signing principal, подпишите уже
проверенный checksum. Private key хранится вне Git checkout и release media:

```shell
export OFFLINE_ARCHIVE_PATH="$PWD/release-geo-registry-v1.0.0-app-update-offline.tar"
make sign-offline-release \
  OFFLINE_CHECKSUM_PATH="${OFFLINE_ARCHIVE_PATH}.sha256" \
  OFFLINE_RELEASE_SIGNING_KEY=/srv/release-keys/geo-registry-release-ed25519 \
  OFFLINE_RELEASE_SIGNER_IDENTITY=geo-registry-release
```

Команда повторно хеширует archive, атомарно создаёт
`${OFFLINE_ARCHIVE_PATH}.sha256.sig`, проверяет созданную signature и не
перезаписывает существующую. Репозиторий не создаёт и не хранит private key:
владелец ключа, rotation/revocation и provision trust-файла утверждаются
инфраструктурной политикой.

## Подготовка Физического Носителя

Один transport tar с images, GAR и backup может превышать лимит размера файла
на FAT32. Не разбивайте его вручную без manifest. `release-media` проверяет
outer checksum, делит archive на части не больше `2 000 000 000` bytes,
фиксирует size/SHA-256 каждой части и атомарно публикует self-contained media
directory с `ASSEMBLE.sh`. Outer signature в namespace
`geo-registry-offline-release` продолжает защищать исходный checksum. Отдельная
подпись `media-manifest.txt` в namespace `geo-registry-offline-media` связывает
chunks, sidecars, `ASSEMBLE.sh`, его libraries и копию этого runbook. Оба
контракта используют разные заранее утверждённые principals, keys и target
trust files. Это не позволяет media signing key авторизовать outer release.

Смонтируйте носитель и создайте на нём новый directory. Существующий результат
не перезаписывается:

```shell
export OFFLINE_ARCHIVE_PATH="$PWD/release-geo-registry-v1.0.0-new-host-core-offline.tar"
make release-media \
  OFFLINE_CHECKSUM_PATH="${OFFLINE_ARCHIVE_PATH}.sha256" \
  OFFLINE_SIGNATURE_PATH="${OFFLINE_ARCHIVE_PATH}.sha256.sig" \
  OFFLINE_MEDIA_ROOT=/media/geo-registry-usb \
  OFFLINE_MEDIA_CHUNK_SIZE_BYTES=2000000000 \
  OFFLINE_MEDIA_RESERVE_GB=1 \
  OFFLINE_MEDIA_REQUIRE_SIGNATURE=1 \
  OFFLINE_MEDIA_SIGNING_KEY=/srv/release-keys/geo-registry-media-ed25519 \
  OFFLINE_MEDIA_SIGNER_IDENTITY=geo-registry-media \
  OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH=/srv/release-keys/geo-registry-release-allowed-signers \
  OFFLINE_RELEASE_SIGNER_IDENTITY=geo-registry-release
```

Producer до split проверяет outer signature через release trust file и только
после этого записывает `release_signer_identity` в подписанный media manifest.
Этот public-only producer trust file содержит ту же утверждённую пару
`geo-registry-release`/public key, что и target release trust anchor, но не
является private signing key.

Результат — directory
`release-geo-registry-v1.0.0-new-host-core-offline-media` с chunks,
`media-manifest.txt`, его detached signature, `media-tooling.sha256`,
checksum/signature sidecars, `MEDIA.md` и versioned assembler. Private keys и
`allowed_signers` на носитель не копируются. Media signing key обязателен и
остаётся вне Git checkout; release private key на этой фазе уже не нужен,
проверяется его detached signature через public trust file. После команды
обязательно выполните штатный unmount/eject ОС; успешный `mv` сам по себе не
доказывает, что removable media безопасно извлечён. Media tooling запускается
через `sh` и не зависит от Unix executable bit, которого у FAT32 нет.

На target нельзя сразу запускать `ASSEMBLE.sh` с недоверенного носителя. Сначала
штатными tools target проверьте подпись media manifest, затем связанный с ней
checksum-файл всего исполняемого tooling. Оба `allowed_signers` уже должны
находиться на target, пройти
[trust doctor](offline-signing-trust.md#3-доказать-exact-trust-set) и не должны
доставляться этим же носителем:

```shell
export OFFLINE_MEDIA_DIR=/media/geo-registry-usb/release-geo-registry-v1.0.0-new-host-core-offline-media
export OFFLINE_ASSEMBLY_ROOT=/srv/incoming/geo-registry
export OFFLINE_MEDIA_ALLOWED_SIGNERS_PATH=/etc/geo-registry/offline-media-allowed-signers
export OFFLINE_MEDIA_SIGNER_IDENTITY=geo-registry-media
export OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH=/etc/geo-registry/offline-release-allowed-signers
export OFFLINE_RELEASE_SIGNER_IDENTITY=geo-registry-release
mkdir -p "${OFFLINE_ASSEMBLY_ROOT}"

ssh-keygen -Y verify \
  -f "${OFFLINE_MEDIA_ALLOWED_SIGNERS_PATH}" \
  -I "${OFFLINE_MEDIA_SIGNER_IDENTITY}" \
  -n geo-registry-offline-media \
  -s "${OFFLINE_MEDIA_DIR}/media-manifest.txt.sig" \
  < "${OFFLINE_MEDIA_DIR}/media-manifest.txt"

expected_tooling_sha256=$(awk -F= \
  '$1 == "tooling_checksums_sha256" {print $2}' \
  "${OFFLINE_MEDIA_DIR}/media-manifest.txt")
test "$(sha256sum "${OFFLINE_MEDIA_DIR}/media-tooling.sha256" | awk '{print $1}')" = \
  "${expected_tooling_sha256}"
(cd "${OFFLINE_MEDIA_DIR}" && sha256sum --check media-tooling.sha256)
```

Только после этих трёх успешных проверок разрешено исполнять assembler.
`MEDIA.md` входит в тот же checksum-набор и содержит доступную до assembly
копию runbook. Dry-run повторно проверяет media signature, весь tooling, chunks,
точный список entries, outer publisher signature и SHA-256 реконструируемого
archive, но не создаёт многогигабайтный файл:

```shell
OFFLINE_ASSEMBLY_RESERVE_GB=1 \
OFFLINE_ASSEMBLY_DRY_RUN=1 \
OFFLINE_REQUIRE_SIGNATURE=1 \
  sh "${OFFLINE_MEDIA_DIR}/ASSEMBLE.sh"
```

После `status` без ошибки повторите без `OFFLINE_ASSEMBLY_DRY_RUN`. Assembler
повторяет проверки, собирает archive в private staging directory, сверяет
итоговый SHA-256 и одним rename публикует directory с `.tar`, `.sha256` и
`.sha256.sig`:

```shell
OFFLINE_ASSEMBLY_RESERVE_GB=1 \
OFFLINE_REQUIRE_SIGNATURE=1 \
  sh "${OFFLINE_MEDIA_DIR}/ASSEMBLE.sh"
```

В repository checkout те же операции доступны через `make release-media` и
`make assemble-offline-media`. Chunked path не меняет release identity и не
ослабляет последующий `INSTALL.sh`: после сборки используется обычный outer
archive со штатными sidecars.

## Установка С Носителя

Используйте либо напрямую перенесённые `.tar`, `.tar.sha256` и `.tar.sha256.sig`,
либо три файла из атомарно опубликованного assembly directory выше.
Release `allowed_signers` должен уже находиться на target и не должен
устанавливаться с этого же носителя. Его строка связывает только
`geo-registry-release` с release public key; media trust хранится отдельно.

До извлечения и запуска versioned installer проверьте signature, затем внешний
checksum:

```shell
cd /media/geo-registry
export OFFLINE_ARCHIVE_PATH="$PWD/release-geo-registry-v1.0.0-app-update-offline.tar"
export OFFLINE_CHECKSUM_PATH="${OFFLINE_ARCHIVE_PATH}.sha256"
export OFFLINE_SIGNATURE_PATH="${OFFLINE_CHECKSUM_PATH}.sig"
export OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH=/etc/geo-registry/offline-release-allowed-signers
export OFFLINE_RELEASE_SIGNER_IDENTITY=geo-registry-release

ssh-keygen -Y verify \
  -f "${OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH}" \
  -I "${OFFLINE_RELEASE_SIGNER_IDENTITY}" \
  -n geo-registry-offline-release \
  -s "${OFFLINE_SIGNATURE_PATH}" < "${OFFLINE_CHECKSUM_PATH}"
sha256sum --check "${OFFLINE_CHECKSUM_PATH}"

export OFFLINE_BOOTSTRAP_DIR
OFFLINE_BOOTSTRAP_DIR=$(mktemp -d)
for installer_file in INSTALL.sh HOST-CHECK.sh release-lib.sh shell-runtime-lib.sh \
  release-state-lib.sh; do
  tar -xOf "${OFFLINE_ARCHIVE_PATH}" "${installer_file}" \
    > "${OFFLINE_BOOTSTRAP_DIR}/${installer_file}"
done
chmod 0700 "${OFFLINE_BOOTSTRAP_DIR}/INSTALL.sh" \
  "${OFFLINE_BOOTSTRAP_DIR}/HOST-CHECK.sh"
```

До публикации release directory подтвердите, что это правильный носитель и
что локальный target готов к автономному запуску. Пример для полного restore
core с OpenSearch:

```shell
OFFLINE_ARCHIVE_PATH="${OFFLINE_ARCHIVE_PATH}" \
OFFLINE_CHECKSUM_PATH="${OFFLINE_CHECKSUM_PATH}" \
OFFLINE_EXPECTED_SCOPE=new-host-opensearch \
OFFLINE_DELIVERY_INTENT=new-host-restore \
OFFLINE_DOCKER_RESERVE_GB=10 \
DEPLOY_EXPECTED_DOCKER_CONTEXT=production \
  "${OFFLINE_BOOTSTRAP_DIR}/HOST-CHECK.sh"
```

Для fresh import замените intent на `new-host-fresh`; если media намеренно
содержит и backup, и raw GAR source, используйте
`new-host-restore-and-fresh`. `status=ready` означает, что host и состав media
согласованы; поля `nominatim_bundle=excluded` и
`opensearch_index=rebuild-from-postgresql` сохраняют границы результата.
`status=blocked` не изменяет Docker или filesystem. В существующем checkout
тот же gate доступен как `make offline-host-doctor` с теми же переменными.
Поля `host_min_*` и `host_recommended_*` берутся из release manifest, а не из
документации ветки, поэтому требования остаются связаны с переносимым tag.
Поля `host_os_id` и `host_os_version_id` сравниваются с фактическим
`/etc/os-release`; mismatch останавливает bootstrap до установки и Docker
mutation. Эта проверка фиксирует target, но ещё не поставляет OS/Docker packages.

Создайте один writable install root. Сначала выполните полный dry-run: он
проверяет flat member list, manifest identity, внутренние размеры/checksums,
Git bundle/tag и свободное место, но не публикует release directory.

```shell
mkdir -p /srv/releases/geo-registry
OFFLINE_ARCHIVE_PATH="${OFFLINE_ARCHIVE_PATH}" \
OFFLINE_CHECKSUM_PATH="${OFFLINE_CHECKSUM_PATH}" \
OFFLINE_SIGNATURE_PATH="${OFFLINE_SIGNATURE_PATH}" \
OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH="${OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH}" \
OFFLINE_RELEASE_SIGNER_IDENTITY="${OFFLINE_RELEASE_SIGNER_IDENTITY}" \
OFFLINE_REQUIRE_SIGNATURE=1 \
RELEASE_INSTALL_ROOT=/srv/releases/geo-registry \
RELEASE_INSTALL_RESERVE_GB=1 \
OFFLINE_INSTALL_DRY_RUN=1 \
  "${OFFLINE_BOOTSTRAP_DIR}/INSTALL.sh"
```

После успешной проверки повторите без `OFFLINE_INSTALL_DRY_RUN`. Installer
извлекает archive в private staging directory и одним rename публикует
`/srv/releases/geo-registry/v1.0.0`; существующий versioned directory он не
перезаписывает.

```shell
OFFLINE_ARCHIVE_PATH="${OFFLINE_ARCHIVE_PATH}" \
OFFLINE_CHECKSUM_PATH="${OFFLINE_CHECKSUM_PATH}" \
OFFLINE_SIGNATURE_PATH="${OFFLINE_SIGNATURE_PATH}" \
OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH="${OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH}" \
OFFLINE_RELEASE_SIGNER_IDENTITY="${OFFLINE_RELEASE_SIGNER_IDENTITY}" \
OFFLINE_REQUIRE_SIGNATURE=1 \
RELEASE_INSTALL_ROOT=/srv/releases/geo-registry \
RELEASE_INSTALL_RESERVE_GB=1 \
  "${OFFLINE_BOOTSTRAP_DIR}/INSTALL.sh"
```

В уже полученном checkout эквивалентные entrypoints —
`make verify-offline-release` и `make install-offline-release` с теми же
переменными. При успешной signature verification installer печатает
`Transport assurance: publisher-authenticated`. Unsigned media поддерживается
только при осознанном отсутствии `OFFLINE_REQUIRE_SIGNATURE=1` и остаётся
`integrity-only`.

Создайте parent для нового checkout и сначала проверьте bootstrap без записи:

```shell
mkdir -p /srv/apps
RELEASE_EXTRACT_DIR=/srv/releases/geo-registry/v1.0.0 \
RELEASE_CHECKOUT_PATH=/srv/apps/geo-registry \
OFFLINE_CHECKOUT_RESERVE_GB=1 \
OFFLINE_CHECKOUT_DRY_RUN=1 \
  /srv/releases/geo-registry/v1.0.0/BOOTSTRAP.sh
```

После успешного dry-run повторите без `OFFLINE_CHECKOUT_DRY_RUN`:

```shell
RELEASE_EXTRACT_DIR=/srv/releases/geo-registry/v1.0.0 \
RELEASE_CHECKOUT_PATH=/srv/apps/geo-registry \
OFFLINE_CHECKOUT_RESERVE_GB=1 \
  /srv/releases/geo-registry/v1.0.0/BOOTSTRAP.sh
```

Bootstrap заново проверяет bundle/archive checksums, manifest, artifact
identity, annotated tag и peeled commit, строит checkout в private staging и
публикует его одним rename. Существующий target не перезаписывается. При
разных filesystems dry-run требует размер image archive плюс
`OFFLINE_CHECKOUT_RESERVE_GB` (по умолчанию `1`) на checkout filesystem. При
hardlink оба имени указывают на один inode; удаление или retention installed
release directory всё равно выполняйте только отдельной утверждённой cleanup
операцией после проверки rollback/data obligations.

`release-artifact.env` обязателен для текущего identity format 2. Он связывает
checked-out tag и tracked Compose revision с exact image digest/ID. Legacy
archive без этого файла устанавливается только своим versioned runbook; не
создавайте artifact identity вручную из значений manifest.

Если `source-manifest.txt` содержит `data_bundle=application-postgres`, сначала
проверьте data archive без публикации backup-каталога:

```shell
make extract-release-data \
  RELEASE_EXTRACT_DIR=/srv/releases/geo-registry/v1.0.0 \
  BACKUP_ROOT=/srv/backups/geo-registry \
  RELEASE_DATA_DRY_RUN=1
```

Затем атомарно извлеките проверенный backup:

```shell
make extract-release-data \
  RELEASE_EXTRACT_DIR=/srv/releases/geo-registry/v1.0.0 \
  BACKUP_ROOT=/srv/backups/geo-registry
```

Результат — `/srv/backups/geo-registry/application-postgres-v1.0.0`, совместимый
с обычными `verify-data-backup` и `restore-data-shadow`. Restore не выполняется
автоматически и не может затронуть действующую БД.

Если `source-manifest.txt` содержит `gar_source_bundle=gar-full-xml`, сначала
создайте host-каталог, соответствующий `/data/gar`, и выполните read-only
проверку:

```shell
mkdir -p "$PWD/docker/data/gar"
make extract-release-gar-source \
  RELEASE_EXTRACT_DIR=/srv/releases/geo-registry/v1.0.0 \
  GAR_SOURCE_ROOT="$PWD/docker/data/gar" \
  GAR_SOURCE_RESERVE_GB=1 \
  RELEASE_GAR_SOURCE_DRY_RUN=1
```

Затем опубликуйте versioned source directory:

```shell
make extract-release-gar-source \
  RELEASE_EXTRACT_DIR=/srv/releases/geo-registry/v1.0.0 \
  GAR_SOURCE_ROOT="$PWD/docker/data/gar" \
  GAR_SOURCE_RESERVE_GB=1
```

При external `/data` bind передайте соответствующий host path в
`GAR_SOURCE_ROOT`; container path всё равно начинается с `/data/gar`.
Container extraction выполняется только после `deploy-init`, `deploy-image` и
fresh `data-init` ниже. Host publication заранее требует размер ZIP плюс
`GAR_SOURCE_RESERVE_GB` на target filesystem; default reserve равен `1` GiB.

Перед изменением runtime создать ignored secret-файл, проверить schema
compatibility и выполнить read-only release gate:

```shell
export DEPLOY_TARGET=moscow-primary
export DEPLOY_EXPECTED_DOCKER_CONTEXT=production
export DEPLOY_CONFIRM_TARGET=moscow-primary

make deploy-init
make deploy-doctor
make deploy-image
```

Offline transport не ослабляет target gate: label повторяется явно, active
Docker context должен совпасть с ожидаемым, а endpoint печатается без userinfo
до `docker load` или Compose mutation.

Если tag уже связан с frozen registry digest, archive не требуется. В offline
сценарии `deploy-image` читает один из трёх scopes из manifest, затем
fail-closed проверяет manifest и SHA-256 до
`docker load`, а затем проверяет загруженный version tag, platform, OCI version
label, runtime и, для manifest v3, local image ID/config digest.
`docker load` не обязан восстанавливать registry `RepoDigest`, поэтому
application image сверяется по transported local ID. Для digest-pinned
PostgreSQL reference tooling дополнительно требует, чтобы rendered Compose
reference разрешался в тот же local ID; иначе new-host bootstrap останавливается
до запуска PostgreSQL. Для `new-host-opensearch` та же проверка выполняется для
image из rendered `opensearch` profile.

После успешного `deploy-image` команды `data-init` и `data-restore` при scope
`new-host-core` или `new-host-opensearch` повторно проверяют PostgreSQL
reference/ID/platform и не делают registry pull. При `app-update` сохраняется
explicit connected pull. В `new-host-opensearch` после готового
`address_search` выполните `make data-opensearch`: production wrapper использует
`--pull never`, поэтому непроверенный registry fallback невозможен.
На новом host не запускайте `make change-release` напрямую. Этот низкоуровневый
target пересоздаёт только application processes и используется complete
deployment orchestration после data gates. Первой активацией владеет
`make deploy-start`: он проверяет port, physical PostgreSQL state, exact image,
migration history, GAR integrity/parity, затем вызывает application switch и
bounded HTTP smoke.

Для нового контура с PostgreSQL backup используйте линейный production restore,
а не low-level shadow-rehearsal commands:

```shell
make data-restore \
  DEPLOY_RESTORE_FLAGS='--backup-dir=/srv/backups/geo-registry/application-postgres-v1.0.0'
make data-restore-status
```

Restore создаёт только отсутствующую managed database, проверяет manifest,
dump SHA-256/TOC и PostgreSQL major. Существующая database является stop
condition; повторный restore поверх неё запрещён. Если media scope включает
OpenSearch и он нужен в runtime, после готового PostgreSQL выполните
`make data-opensearch`. Первую активацию завершает `make deploy-start`.

Для source-data path вместо restore выполните:

```shell
make data-init
make data-gar-extract \
  GAR_ARCHIVE=/data/gar/version-<version_id>/gar-full.zip \
  GAR_SHA256='<archive_sha256 из gar-source-manifest.txt>'
make data-gar-import
make data-address-rebuild
```

`data-gar-extract` не имеет URL и поэтому не может перейти к сетевой загрузке:
отсутствующий local archive является ошибкой. Extraction публикуется как
`/data/gar/full` только после checksum, ZIP и member-path checks. После
integrity/exact gates при необходимости запустите `make data-opensearch`,
создайте первый verified PostgreSQL backup и только затем выполните
`make deploy-start`. Fresh import и restore не смешиваются.

Точные copy-paste команды, включая требования к target PostgreSQL, DSN,
одноразовые application containers, OpenSearch rebuild и финальный smoke,
находятся в `DEPLOY.md` рядом с этим файлом. В repository это
`docs/deployment/release-deploy.md`.

## Rollback

Rollback использует тот же механизм, а не отдельную упрощённую команду:

1. проверить совместимость текущей schema/data с предыдущим кодом;
2. восстановить backup, если migration runbook требует data rollback;
3. проверить и установить предыдущий offline archive тем же versioned
   `INSTALL.sh` в отдельный release directory;
4. получить предыдущий annotated tag из его bundle и checkout tag;
5. положить предыдущие payload/manifest в его versioned ignored directory;
6. выполнить `make deploy-image`, затем `make change-release`;
7. повторить health, worker и release parity smoke.

Code rollback никогда не удаляет PostgreSQL, Nominatim или OpenSearch volumes.
Если schema несовместима назад, переключение старого image без утверждённого
data restore запрещено.
