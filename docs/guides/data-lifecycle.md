# Получение, Импорт И Нормализация Данных

Результат этого руководства — application PostgreSQL с canonical GAR и
partitioned `address_search` для регионов `50` и `77`. Data.Mos, OSM aliases,
Nominatim и OpenSearch подключаются только после базовой проверки GAR.

Если уже есть проверенный application PostgreSQL backup, не повторяйте import:
для development используйте [bootstrap из backup](development-data-bootstrap.md),
для production — [runbook нового сервера с backup](../deployment/deploy-with-backup.md).

## Карта Данных

```text
официальный GAR full XML
  -> raw ZIP и неизменённая распаковка вне Git
  -> выбор shared XML + регионов 50/77
  -> canonical GAR tables в application PostgreSQL
  -> partitioned address_search
  -> Data.Mos / OSM aliases (опционально)
  -> OpenSearch projection (опционально)
```

| Слой | Владелец и формат | Хранение | Recovery |
| --- | --- | --- | --- |
| GAR source | ФНС/ФИАС, full XML ZIP | внешний `/data/gar`, вне Git | повторная загрузка либо сохранённый source archive |
| Canonical GAR + `address_search` | application PostgreSQL | managed volume/database | verified logical backup + manifest |
| Data.Mos | официальный dataset `60562`, JSONL.GZ + manifest | внешний `/data/datamos`, вне Git | повторная загрузка или сохранённый snapshot |
| OSM aliases | подготовленный JSONL/JSONL.GZ | внешний `/data/geodata`, вне Git | повторный import исходного artifact |
| OpenSearch | rebuild из `address_search` | отдельный optional volume | reindex, не restore canonical data |
| Nominatim | OSM PBF и отдельная PostgreSQL database | отдельный lifecycle | отдельный backup/rebuild plan |

Application PostgreSQL — source of truth. Git release и code-only offline
release не содержат datasets. Offline `new-host-*` по независимым явным флагам
может включить application PostgreSQL backup и/или официальный raw GAR full XML
ZIP с provenance manifest. Nominatim data и OpenSearch index в него не входят.

## Выберите Execution Path

Для production нового сервера без backup используйте стабильный facade:

```shell
make data-init
make data-gar-releases
make data-gar-download GAR_URL='<full_xml_url>'
make data-gar-import
make data-address-rebuild
make data-datamos-download   # optional
make data-datamos-import     # optional
make data-address-rebuild    # обязательно после enrichment
make data-opensearch         # optional projection
make data-backup-preflight
make data-backup
make deploy-start
```

Этот блок выполняется только после exact release checkout, `deploy-init`,
`deploy-doctor`, `deploy-image` и target confirmation из
[линейного production runbook](../deployment/deploy-from-sources.md). Для
development используйте явные container commands ниже.

## 1. Подготовить Runtime И Storage

Сначала выполните [первый запуск](getting-started.md), включая migrations:

```shell
make up
make migrate
make postgres-doctor
```

Полный ZIP, extraction, PostgreSQL, WAL и будущий backup некоторое время
существуют одновременно. До загрузки выберите внешний data root и проверьте
место. Не распаковывайте GAR внутри Git workspace.

```shell
mkdir -p /srv/geo-registry-data/gar
df -h /srv/geo-registry-data
```

## 2. Выбрать Full GAR Release

Приложение читает официальный metadata endpoint ФНС и показывает URL полной
XML-выгрузки:

```shell
docker/compose/dev.sh run --rm --no-deps app \
  bin/app gar:releases --json
```

Команда ничего не скачивает. Выберите `full_xml_url`, а не delta archive.
Каталог releases также доступен на [портале ФИАС ФНС](https://fias.nalog.ru/Updates).

`delta_xml_url` сейчас только metadata. Поддерживаемого incremental lifecycle
нет: application не хранит predecessor identity, не обнаруживает пропуск в
цепочке и не доказывает parity с новым full snapshot. Не применяйте один
последний delta поверх произвольной full database.

До import сохраните provenance:

- `version_id`, дату и `full_xml_url`;
- имя и размер архива;
- SHA-256;
- дату получения;
- выбранные регионы.

## 3. Скачать И Проверить Source

Production target скачивает и публикует extraction атомарно:

```shell
make data-gar-download \
  GAR_URL='<full_xml_url>' \
  GAR_SHA256='<expected-sha256>'
```

`GAR_SHA256` можно опустить, если trusted expected value ещё не получен;
команда всё равно проверяет ZIP и печатает фактический SHA-256, который нужно
сохранить. Checksum рядом с archive доказывает целостность только относительно
доверенно полученного значения, а не identity издателя.

На изолированном target сетевую загрузку заменяет source bundle из проверенного
offline release. После host-side `extract-release-gar-source`, `deploy-image` и
`data-init` выполните:

```shell
make data-gar-extract \
  GAR_ARCHIVE=/data/gar/version-<version_id>/gar-full.zip \
  GAR_SHA256='<archive_sha256 из gar-source-manifest.txt>'
```

Команда не принимает URL, проверяет перенесённый checksum, ZIP, безопасные member
paths и наличие GAR XML, а затем атомарно публикует `/data/gar/full`. Полный
producer/target порядок находится в
[offline release](../deployment/offline-release.md).

Для development допустима ручная граница:

```shell
cd /srv/geo-registry-data/gar
curl --fail --location --output gar-full.zip '<full_xml_url>'
sha256sum gar-full.zip
unzip -t gar-full.zip
unzip -q gar-full.zip -d full
```

Не меняйте опубликованную распаковку после создания import operation.

## 4. Проверить Scope До Записи

Оставьте полную распаковку неизменной. `--regions=50,77` выбирает
поддерживаемые shared XML в корне release и XML только из каталогов `50/` и
`77/`. Предварительно копировать всероссийскую выгрузку в отдельное дерево не
нужно.

Read-only planner проверяет manifest и показывает совместимые pipeline files:

```shell
docker/compose/dev.sh run --rm --no-deps \
  --volume /srv/geo-registry-data/gar/full:/data/gar:ro \
  app bin/app gar:import:plan /data/gar --regions=50,77
```

Отсутствующий регион или одиночный XML вместе с `--regions` отклоняется до
записи. Полный смысл planner output и tuning options находится в
[GAR import reference](../reference/gar-import.md#planner-и-pipeline).

## 5. Импортировать Canonical GAR

Безопасный default поддерживает непустую БД и использует staging/merge:

```shell
docker/compose/dev.sh run --rm --no-deps \
  --volume /srv/geo-registry-data/gar/full:/data/gar:ro \
  app bin/app gar:import /data/gar \
  --regions=50,77 \
  --batch-size=50000 \
  --workers=4
```

Для production ту же задачу выполняет:

```shell
make data-gar-import
```

Повтор совместимой команды продолжает durable checkpoint. `--restart`
используйте только для осознанного отказа от standard unfinished operation, а
не как обычный retry. Для пустой dedicated database доступны initial-load,
direct-copy, bounded pipeline и deferred constraints; их preconditions,
option dependencies и recovery вынесены в
[reference](../reference/gar-import.md#выбор-режима).

Во время долгой операции из второй сессии:

```shell
make data-status
```

Development-команды:

```shell
docker/compose/dev.sh run --rm --no-deps app bin/app gar:activity
docker/compose/dev.sh run --rm --no-deps app \
  bin/app gar:status --regions=50,77
```

Потеря SSH или process failure не означает потерю committed batches. Сначала
проверьте status и повторите совместимую команду. Не правьте checkpoints и не
подключайте runtime к initial-load database до `phase=ready`.

## 6. Построить PostgreSQL Search Projection

Canonical tables повторяют структуру GAR; HTTP search читает
`address_search`. Production gate:

```shell
make data-address-rebuild
```

Он выполняет rebuild, deep integrity и exact regional parity. В development:

```shell
docker/compose/dev.sh run --rm --no-deps app \
  bin/app gar:address-search:rebuild --batch-size=50000
docker/compose/dev.sh run --rm --no-deps app \
  bin/app gar:integrity --regions=50,77 --deep --only-failed
docker/compose/dev.sh run --rm --no-deps app \
  bin/app gar:status --regions=50,77 --exact
```

Rebuild создаёт shadow table, строит indexes, проверяет parity и только после
этого атомарно переключает active table. `--build-only` оставляет проверенную
shadow table в `ready`; следующий обычный запуск выполняет cutover.

## 7. Опционально Добавить Data.Mos

Официальный источник — набор `60562`
[«Адресный реестр объектов недвижимости города Москвы»](https://data.mos.ru/opendata/60562).
Downloader сохраняет JSONL.GZ и companion manifest с release/version, UTC
датой, числом строк, размером и SHA-256.

В production `GEO_REGISTRY_DATAMOS_API_KEY` хранится только в
`config/prod.secrets.env`:

```shell
make data-datamos-download
make data-datamos-import
make data-address-rebuild
```

В development ключ передаётся process-local и не записывается в repository:

```shell
export DATAMOS_API_KEY='<personal-api-key>'
make datamos-download DATAMOS_DOWNLOAD_FLAGS=--dry-run
make datamos-download
unset DATAMOS_API_KEY
```

API key получают по [официальной документации Data.Mos](https://apidata.mos.ru/Docs).
Import требует companion manifest. Сначала проверьте ограниченный набор без
записи, затем выполните полную maintenance operation:

```shell
docker/compose/dev.sh run --rm --no-deps app \
  bin/app datamos:address-registry:import \
  /data/datamos/addressreestr.jsonl.gz \
  --require-manifest --limit=1000 --dry-run
docker/compose/dev.sh run --rm --no-deps app \
  bin/app datamos:address-registry:import \
  /data/datamos/addressreestr.jsonl.gz \
  --require-manifest --batch-size=5000 --truncate --enrich
docker/compose/dev.sh run --rm --no-deps app \
  bin/app gar:address-search:rebuild --batch-size=50000
```

`--truncate --enrich` меняет staging и `address_search`, поэтому выполняется до
OpenSearch и завершается повторным rebuild/parity gate.

## 8. Опционально Добавить OSM Aliases

Importer не читает произвольный PBF. Ему нужен заранее подготовленный
JSONL/JSONL.GZ с `addr:*` и `addr2:*`:

```shell
docker/compose/dev.sh run --rm --no-deps app \
  bin/app osm:address-aliases:import \
  /data/geodata/moscow-address-aliases.jsonl \
  --batch-size=1000 --truncate
```

Это legacy enrichment path, не часть официального GAR download. Format и
контрольные проверки описаны в
[migration evidence](../migration/address-source-enrichment.md).

## 9. Опционально Подготовить Nominatim

Для Москвы и Московской области подходит OSM PBF Центрального федерального
округа с [Geofabrik](https://download.geofabrik.de/russia/central-fed-district.html).
Зафиксируйте имя snapshot и checksum и укажите локальный файл:

```dotenv
NOMINATIM_PBF_URL=
NOMINATIM_DATA_PATH=/absolute/host/path/to/pbf-directory
NOMINATIM_PBF_PATH=/data/nominatim/central-fed-district.osm.pbf
NOMINATIM_REPLICATION_URL=
NOMINATIM_UPDATE_MODE=none
```

Nominatim database не заполняет GAR tables и не входит в production core
offline scope. Production Compose не содержит Nominatim service: параметры выше
относятся к development либо отдельно управляемому instance. Exact image/PBF,
backup/rebuild, offline media и activation gates описаны в
[Nominatim lifecycle](../deployment/nominatim-lifecycle.md). Пока они не
реализованы инфраструктурой, оставляйте `NOMINATIM_ENABLED=0`.

## 10. Опционально Построить OpenSearch

После финального `address_search` и enrichments:

```shell
make data-opensearch
```

Для development эквивалентны:

```shell
docker/compose/dev.sh run --rm --no-deps app \
  bin/app opensearch:reindex --batch-size=10000 --concurrency=8
docker/compose/dev.sh run --rm --no-deps app bin/app opensearch:status
```

`OPENSEARCH_SEARCH_ENABLED=1` включайте только после green parity/status и
relevance check. OpenSearch volume не является canonical backup.

## 11. Проверить И Сохранить Результат

Минимальный success contract:

- GAR import operation завершена, для initial load `phase=ready`;
- `gar:integrity --deep --only-failed` не печатает failed checks;
- `gar:status --exact` подтверждает регионы `50/77`;
- `address_search` активна;
- optional OpenSearch status green и source/target parity совпадает;
- HTTP smoke проходит на exact release.

Для development:

```shell
make smoke
```

Для production activation и bounded business smoke:

```shell
make deploy-start
make deploy-smoke
```

Полный release parity gate запускается отдельно:

```shell
make smoke-release \
  POSTMAN_ENVIRONMENT=config/release.postman_environment.json
```

После дорогого bootstrap создайте verified application PostgreSQL backup:

```shell
make data-backup-preflight
make data-backup
```

Перед любым `new-host-*` offline archive зафиксируйте exact утверждённую ОС
target. Значения должны быть взяты из его `/etc/os-release`, а не из producer:

```shell
export APPROVED_HOST_OS_ID='<ID from approved target /etc/os-release>'
export APPROVED_HOST_OS_VERSION_ID='<VERSION_ID from approved target /etc/os-release>'
export RELEASE_HOST_OS_ID="${APPROVED_HOST_OS_ID}"
export RELEASE_HOST_OS_VERSION_ID="${APPROVED_HOST_OS_VERSION_ID}"
```

Для физического переноса уже наполненного core project соберите backup-data
`new-host-core` offline archive:

```shell
make release-offline \
  RELEASE_OFFLINE_SCOPE=new-host-core \
  RELEASE_INCLUDE_APPLICATION_DATA=1 \
  RELEASE_DATA_BACKUP_DIR=/srv/backups/geo-registry/application-postgres-<identity> \
  DOCKER_PLATFORM=linux/amd64
```

Если готового PostgreSQL backup нет и target должен выполнить fresh import без
сети, включите вместо него raw source:

```shell
make release-offline \
  RELEASE_OFFLINE_SCOPE=new-host-core \
  RELEASE_INCLUDE_GAR_SOURCE=1 \
  RELEASE_GAR_SOURCE_ARCHIVE=/srv/release-inputs/gar/gar-full.zip \
  RELEASE_GAR_SOURCE_SHA256='<64 lowercase hex>' \
  RELEASE_GAR_VERSION_ID='<version_id>' \
  RELEASE_GAR_RELEASE_DATE='<YYYY-MM-DD>' \
  RELEASE_GAR_SOURCE_URL='<full_xml_url>' \
  RELEASE_GAR_ACQUIRED_AT='<YYYY-MM-DDTHH:MM:SSZ>' \
  DOCKER_PLATFORM=linux/amd64
```

Оба флага разрешено объединить, но это два разных recovery inputs: backup
восстанавливает готовую canonical database, а raw GAR запускает fresh
`data-init`/import. Не восстанавливайте backup и не импортируйте GAR поверх него
в одном bootstrap-сценарии.

Если изолированному target нужен OpenSearch, замените scope на
`new-host-opensearch`. Переносится только exact image; индекс после restore
перестраивается из `address_search`.

Команда выполняется на подготовленном release producer, а не на произвольном
development checkout. Полный source/tag/image contract, media member list и
target installation находятся в
[offline release](../deployment/offline-release.md). Backup/restore boundary —
в [operator runbook](../deployment/data-backup-restore.md).
