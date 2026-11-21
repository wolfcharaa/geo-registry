# Документация Geo Registry

Документация организована по результату читателя. Начинайте с одного маршрута
и переходите к reference только когда нужно выбрать режим или разобрать
ограничение. Команды, defaults и гарантии сверяются с Makefile, executable
`app/bin/app`, Compose model, tests и release scripts; старый текст не имеет
приоритета над исполняемым контрактом.

Эта редакция относится к текущей ветке `main` и следующему release. Для уже
выпущенного tag используйте versioned docs, Compose и scripts из его checkout:
нельзя переносить отдельный новый runbook в старый release contract.

## Маршруты

| Результат | Основной документ | Следующий шаг |
| --- | --- | --- |
| Development runtime отвечает на health checks | [Первый запуск](guides/getting-started.md) | import либо restore данных |
| PostgreSQL наполнен GAR `50/77`, `address_search` готов | [Жизненный цикл данных](guides/data-lifecycle.md) | backup, OpenSearch или HTTP smoke |
| Development поднят из готового PostgreSQL backup | [Development bootstrap](guides/development-data-bootstrap.md) | OpenSearch status и API checks |
| Выбран production/offline сценарий | [Deployment index](deployment/README.md) | один линейный runbook |
| Новый production host полностью развёрнут с offline media | [Offline new-host](deployment/offline-new-host.md) | exact images и выбранные данные проверены, `deploy-start` и smoke прошли |
| HTTP consumer знает точный контракт | [OpenAPI](api/openapi.yaml) | [Postman collection](api/postman/geo-registry.postman_collection.json) |
| Legacy contour переведён на текущую модель | [Migration from legacy](migration/from-legacy.md) | deployment runbook |

## Что Принадлежит Какому Документу

- `guides/` ведут к одному пользовательскому результату в порядке выполнения;
- `reference/` фиксирует options, defaults, invariants, failure и resume
  semantics;
- `deployment/` принадлежит оператору: release, target, data, backup, restore,
  switching и recovery;
- `api/` содержит HTTP contracts и исполняемые запросы;
- `development/` объясняет внутренние composition/lifetime contracts;
- `migration/` хранит решения, benchmarks и историческое evidence, но не
  заменяет текущий runbook.

## Данные И Artifacts

```text
официальный source
  -> raw archive вне Git
  -> выбранный scope 50/77
  -> canonical application PostgreSQL
  -> address_search
  -> optional OpenSearch projection
```

Application PostgreSQL — canonical source of truth. OpenSearch пересобирается;
Nominatim владеет отдельной PostgreSQL database. Поддерживаемый backup всегда
передаётся вместе с manifest. Standalone dump, raw Docker volume и OpenSearch
volume не считаются release data artifact.

Обычный Git или code-only offline release не содержит datasets. Offline
`new-host-*` может независимо включить application PostgreSQL backup и/или
проверенный официальный raw GAR full XML ZIP с provenance manifest. Nominatim
database и OpenSearch index не переносятся. Точная матрица находится в
[deployment index](deployment/README.md#что-входит-в-artifact).

## Текущие Границы Поддержки

- Проверенный application scope — регионы `50` и `77`. Синтаксическая
  поддержка другого кода в `--regions` не означает release-level verification.
- Production и development используют полный GAR XML release. Delta-chain пока
  не хранит predecessor identity и не является поддерживаемым update path.
- Offline `new-host-core` закрывает application + PostgreSQL, а
  `new-host-opensearch` добавляет exact OpenSearch image. Сам индекс всё равно
  перестраивается из `address_search`. Nominatim image/data требует отдельного
  заранее подготовленного [lifecycle](deployment/nominatim-lifecycle.md).
- Recovery tooling проверяет backup и shadow restore contract, но полный
  production-like rehearsal с сохранёнными RPO/RTO остаётся внешним gate из
  [deployment hardening roadmap](migration/deployment-hardening-roadmap.md).

## Быстрый Поиск

- точные режимы и recovery GAR importer —
  [GAR import reference](reference/gar-import.md);
- production topology и image contract —
  [Production Compose](deployment/production-compose.md);
- backup и shadow restore —
  [Backup/restore](deployment/data-backup-restore.md);
- offline release и перенос на носителе —
  [Offline release](deployment/offline-release.md);
- независимый publisher trust до подключения release media —
  [Offline signing trust](deployment/offline-signing-trust.md);
- полный новый сервер из offline media —
  [Offline new-host](deployment/offline-new-host.md);
- optional production reverse geocoder —
  [Nominatim lifecycle](deployment/nominatim-lifecycle.md);
- симптомы и безопасный следующий шаг —
  [Deployment troubleshooting](deployment/troubleshooting.md);
- architecture boundaries — [Architecture](architecture.md).

Если документ требует ручной догадки между двумя сценариями, описывает
непроверенную гарантию или расходится с `--help`/Make target, это defect. Не
обходите его локальной командой: зафиксируйте входной artifact, exact release,
первую неоднозначную точку и наблюдаемый результат.
