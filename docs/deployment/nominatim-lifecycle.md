# Nominatim: Отдельный Production Lifecycle

Nominatim — optional reverse-geocode integration, а не часть production core.
Успешный запуск application PostgreSQL, GAR `50/77`, `address_search` и HTTP
search не требует Nominatim. В tracked production Compose установлено
`NOMINATIM_ENABLED=0`, а service `nominatim` отсутствует.

Эта граница намеренная:

- application PostgreSQL 17 и внутренняя PostgreSQL Nominatim имеют разные
  schema, image, volume и recovery lifecycle;
- development service `mediagis/nominatim:5.3` с Monaco по умолчанию — только
  локальная integration fixture, не production topology и не release evidence;
- application offline archive сейчас не переносит Nominatim image, PBF,
  database backup или volume;
- `make data-opensearch` не создаёт и не восстанавливает Nominatim.

Не включайте `NOMINATIM_ENABLED=1`, пока отдельный instance не прошёл gates ниже.

## Выбрать Стратегию До Изменений

Для каждого environment утверждается ровно один путь:

| Путь | Вход | Результат | Когда выбирать |
| --- | --- | --- | --- |
| Rebuild | exact Nominatim image + проверенный OSM PBF | новая database/volume после полного import | backup отсутствует либо dataset должен быть заменён |
| Restore | exact совместимый image + verified logical backup + PBF provenance | новая shadow database/instance | нужен быстрый перенос уже проверенного dataset |
| Disabled | `NOMINATIM_ENABLED=0` | core search без reverse geocoder | integration не нужна или её lifecycle ещё не утверждён |

Restore и rebuild не выполняются поверх активного instance. Старый instance
сохраняется до окончания observation/rollback window.

## Обязательная Identity

До build/import/restore зафиксируйте вне Git:

- exact image reference, digest, local image ID, platform и Nominatim version;
- имя OSM PBF, официальный source URL, географический охват, размер, SHA-256 и
  UTC-время получения;
- import style, threads, replication URL/update mode и внутренний PostgreSQL
  major;
- host data path, volume identity, capacity budget и owner;
- выбранную recovery strategy: `rebuild` либо `restore`;
- representative reverse queries для Москвы и Московской области.

Mutable tag, один PBF без provenance или raw Docker volume не являются
переносимым production artifact.

## Rebuild Boundary

Repository пока не содержит production Nominatim Compose/profile и не
автоматизирует import. Отдельный infrastructure stack обязан:

1. запускать digest-pinned image на утверждённой platform;
2. монтировать проверенный PBF read-only;
3. задавать пустые download/replication URLs для offline snapshot;
4. публиковать новую database/volume, не переиспользуя active volume;
5. сохранить import logs, image/PBF identity и `/status` evidence;
6. пройти representative reverse smoke до подключения приложения.

Параметры `NOMINATIM_PBF_*` из `config/.env.example` и development Compose
показывают локальный input contract, но не заменяют этот production stack.

## Backup И Restore Boundary

Общие backup scripts поддерживают component `nominatim`, но production Compose
не может сам найти отсутствующий service. Поэтому для production всегда явно
передавайте container отдельно управляемого Nominatim instance и PBF
provenance:

```shell
make backup-data-preflight \
  BACKUP_COMPONENT=nominatim \
  BACKUP_CONTAINER=<source-nominatim-container> \
  BACKUP_ROOT=/srv/backups/geo-registry \
  BACKUP_PROVENANCE_NAME=<approved-snapshot.osm.pbf> \
  BACKUP_PROVENANCE_SHA256=<64-lowercase-hex>

make backup-data \
  BACKUP_COMPONENT=nominatim \
  BACKUP_CONTAINER=<source-nominatim-container> \
  BACKUP_ROOT=/srv/backups/geo-registry \
  BACKUP_PROVENANCE_NAME=<approved-snapshot.osm.pbf> \
  BACKUP_PROVENANCE_SHA256=<64-lowercase-hex>
```

Проверка на target использует PostgreSQL tools exact совместимого image:

```shell
make verify-data-backup \
  BACKUP_DIR=/srv/backups/geo-registry/nominatim-<UTC> \
  VERIFY_CONTAINER=<target-nominatim-container>
```

Restore выполняется только в новую database внутри нового совместимого
instance. Точные `RESTORE_DATABASE_OWNER`, `RESTORE_ADMIN_USER` и container user
зависят от утверждённого Nominatim image и проверяются его runbook; угадывать их
по application PostgreSQL запрещено. Общий low-level контракт находится в
[backup/restore runbook](data-backup-restore.md).

## Offline Перенос

Текущий `release-offline` переносит application runtime и optional application
PostgreSQL/raw GAR data. Он не принимает Nominatim artifacts. Не добавляйте их в
application tar вручную: это нарушит exact member list и manifest binding.

До появления отдельного автоматизированного Nominatim bundle физический media
set считается составным и хранится в одном защищённом каталоге:

```text
application-release-*.tar
application-release-*.tar.sha256
nominatim/
├── artifact-manifest.txt
├── image-<platform>.tar
├── approved-snapshot.osm.pbf        # rebuild path
└── nominatim-<UTC>/                 # restore path
    ├── nominatim.dump
    └── manifest.txt
```

`artifact-manifest.txt` должен связывать exact image identity, PBF identity и
выбранный `rebuild`/`restore` path. Сейчас repository не создаёт и не проверяет
этот manifest автоматически, поэтому такой media set требует отдельного
infrastructure review и rehearsal. Application release checksum не доказывает
целостность вложенных рядом Nominatim artifacts.

## Подключить Приложение

После готовности отдельного instance задайте ignored production override только
для HTTP application service:

```yaml
services:
  app:
    environment:
      NOMINATIM_ENABLED: "1"
      NOMINATIM_URL: http://nominatim.internal:8080
      NOMINATIM_LANGUAGE: ru
```

URL не должен содержать credentials. Network/TLS/ACL принадлежат infrastructure
boundary. До activation сохраните:

1. успешный `/status` Nominatim;
2. совпадение image/PBF/backup provenance с утверждённым manifest;
3. отсутствие неожиданных replication updates;
4. representative reverse responses для обоих поддерживаемых регионов;
5. application `/health/ready` и public reverse-geocode smoke;
6. rollback branch на старый URL/instance либо `NOMINATIM_ENABLED=0`.

Production support считается незавершённым, пока не появятся digest-pinned
Compose/profile, автоматизированный offline manifest/image/PBF или backup
bundle и production-like restore/rebuild rehearsal. До этого core deployment
должен оставлять Nominatim выключенным.
