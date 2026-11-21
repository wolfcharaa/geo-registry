# Geo Registry

Geo Registry — сервис поиска российских адресов по данным ГАР/ФИАС на PHP 8.4
и AMPHP. PostgreSQL хранит canonical-модель ГАР и готовую поисковую проекцию,
OpenSearch опционально ускоряет fuzzy-поиск, а Nominatim добавляет reverse
geocoding.

Проверенный application scope ограничен регионами `50` (Московская область) и
`77` (Москва). Git release не содержит datasets, database dumps, OpenSearch
indexes, Nominatim volumes или secrets. Оператор отдельно выбирает способ
получения кода и данных.

Документация ветки `main` описывает следующий release из текущего source.
Операции с существующим tag всегда выполняйте по документации из checkout этого
tag; последний подготовленный tag для первого стабильного запуска — `v0.3.0`.

## Выберите Свой Маршрут

| Задача | Начать здесь | Наблюдаемый результат |
| --- | --- | --- |
| Запустить development без адресов | [Первый запуск](docs/guides/getting-started.md) | schema применена, health checks отвечают |
| Наполнить PostgreSQL из официальных источников | [Жизненный цикл данных](docs/guides/data-lifecycle.md) | GAR `50/77` и `address_search` прошли integrity/parity |
| Поднять development из готового backup | [Development bootstrap](docs/guides/development-data-bootstrap.md) | backup восстановлен, OpenSearch перестроен |
| Развернуть новый production host без сети | [Offline new-host](docs/deployment/offline-new-host.md) | exact images и выбранные данные проверены, `deploy-start` и smoke прошли |
| Выпустить, перенести или развернуть production release | [Карта deployment-сценариев](docs/deployment/README.md) | выбран один connected/offline путь с явными data и recovery gates |
| Подключить production reverse geocode | [Nominatim lifecycle](docs/deployment/nominatim-lifecycle.md) | отдельный image/PBF или backup path прошёл status, smoke и rollback gates |
| Подключить HTTP-клиент | [OpenAPI](docs/api/openapi.yaml) | запросы search/suggest/find/reverse соответствуют контракту |
| Перейти с legacy | [Migration guide](docs/migration/from-legacy.md) | старые данные и команды сопоставлены с новым runtime |

Полная карта guides, reference, deployment и migration evidence находится в
[индексе документации](docs/README.md).

## Development: Первый Результат

PHP и Composer на host не нужны. Требуются Git, Make, Docker Engine и Docker
Compose:

```shell
git clone --branch v0.3.0 \
  https://github.com/wolfcharaa/geo-registry.git
cd geo-registry

make config
make doctor
make build
make install
make up
make migrate
make smoke
```

После migrations база содержит только schema. Пустой результат поиска на этом
этапе корректен: адреса появляются после import/rebuild либо restore готового
backup. Exact requirements, отключение optional integrations и success checks
описаны в [руководстве первого запуска](docs/guides/getting-started.md).

## Production И Offline

Не начинайте production-развёртывание с отдельной команды из README. Сначала
выберите входные artifacts и связность target в
[deployment index](docs/deployment/README.md):

- готовый PostgreSQL backup;
- наполнение нового сервера из официальных источников;
- connected update существующего managed deployment;
- offline `app-update`;
- offline `new-host-core`, при необходимости с application PostgreSQL backup
  либо проверенным raw GAR source bundle;
- offline `new-host-opensearch`, если изолированному host нужен exact
  OpenSearch image для последующего rebuild projection.

Для полностью изолированного core host поддерживается перенос exact application
и PostgreSQL images, Git bundle, manifests и одного из явных data-path: готового
PostgreSQL backup либо официального full GAR ZIP для fresh import. Оба data
artifact могут быть включены независимо. `new-host-opensearch` добавляет image,
но не переносит индекс: он перестраивается из `address_search`. Nominatim
сохраняет отдельный image/data lifecycle. Границы перечислены до команд в
[offline runbook](docs/deployment/offline-release.md).

Offline media не является образом ОС и не устанавливает Docker. Linux host,
deployment user, Docker Engine/Compose и storage provisioned заранее;
поставляемый в archive `HOST-CHECK.sh` до установки сверяет эти prerequisites,
exact `ID`/`VERSION_ID` утверждённой ОС для new-host scope, локальный Docker
context, platform, scope и наличие выбранного backup/GAR data-path без
изменения target. После установки `BOOTSTRAP.sh` атомарно создаёт
detached checkout exact tag и его verified artifact directory.
Для носителей с ограничением размера файла `make release-media` создаёт chunks
до `2 000 000 000` bytes, а versioned `ASSEMBLE.sh` потоково проверяет и
атомарно восстанавливает исходный подписанный outer archive на target. До
запуска assembler оператор отдельно проверяет подписанный media manifest и
checksum всего доставленного tooling доверенными средствами target.

## Как Появляются Данные

```text
официальный GAR full XML
  -> выбор регионов 50/77 без копирования всероссийской распаковки
  -> canonical GAR tables в application PostgreSQL
  -> partitioned address_search
  -> Data.Mos / OSM aliases (опционально)
  -> OpenSearch projection (опционально)
```

Application PostgreSQL — source of truth. OpenSearch перестраивается из
`address_search`; Nominatim использует отдельную PostgreSQL database и не
заполняет GAR tables. Для обычного production bootstrap используйте стабильные
Make targets из [data guide](docs/guides/data-lifecycle.md). Полный контракт
режимов, resume и tuning `gar:import` вынесен в
[GAR import reference](docs/reference/gar-import.md).

## HTTP API

Основные endpoints:

- `GET /health/live` — жив ли AMPHP process;
- `GET /health/startup` — завершена ли сборка runtime;
- `GET /health/ready` — готовы ли required/optional dependencies;
- `GET /api/addresses/search` — полнотекстовый поиск;
- `POST /api/addresses/suggest` — поэтапные подсказки;
- `POST /api/addresses/find-by-id` — поиск по GAR/FIAS/Data.Mos ID;
- `GET /api/addresses/reverse-geocode` — поиск по координатам.

Точный request/response contract находится в
[OpenAPI](docs/api/openapi.yaml), готовые запросы — в
[Postman collection](docs/api/postman/geo-registry.postman_collection.json).

## Опциональные Сервисы

Если Nominatim или OpenSearch не нужны в development, отключите их в ignored
`config/.env`:

```dotenv
NOMINATIM_ENABLED=0
OPENSEARCH_ENABLED=0
OPENSEARCH_SEARCH_ENABLED=0
OPENSEARCH_COORDINATE_UPDATES_ENABLED=0
```

Отключённые integrations не попадают в DIC graph и не задерживают readiness.
Application PostgreSQL остаётся обязательным.

## Консоль И Workers

`app/bin/app` — единый executable для HTTP, migrations, imports, projections
и worker control:

```shell
app/bin/app list
app/bin/app server:run
app/bin/app gar:import --help
app/bin/app worker:status --all
```

Development workers запускаются отдельно:

```shell
make worker-up
make worker-status
make worker-logs
```

## Разработка

```shell
make check
make contract
make test-integration
make architecture-check
make release-check
```

Исторические сравнения, benchmark counters и migration evidence находятся в
`docs/migration/`; они не являются инструкцией первого запуска.

## Лицензия

[MIT](LICENSE)
