# GAR Import: Контракт Режимов И Recovery

Этот reference дополняет task-oriented
[жизненный цикл данных](../guides/data-lifecycle.md). Он нужен, когда оператор
выбирает между обычным merge, initial load и tuned pipeline, меняет resource
knobs либо продолжает прерванную operation.

Точная справка текущего checkout остаётся первым источником option names и
диапазонов:

```shell
docker/compose/dev.sh run --rm --no-deps app bin/app gar:import --help
docker/compose/dev.sh run --rm --no-deps app bin/app gar:import:plan --help
```

## Вход И Scope

`gar:import` принимает один поддерживаемый XML-файл либо каталог полного GAR
release. `--regions=<codes>` допустим только для каталога: importer читает
общие root dictionaries и XML из выбранных числовых региональных каталогов.
Отсутствующий запрошенный регион отклоняется до записи.

Синтаксис принимает уникальные коды `1..99`, но release-level проверка
приложения сейчас закрыта только для `50` и `77`. Использование другого кода
требует отдельной integrity, search parity и HTTP contract проверки.

Источник связывается с durable operation через проверенный manifest. Если XML
изменился после начала, resume останавливается вместо продолжения по другому
snapshot.

## Выбор Режима

| Режим | Предусловие | Запись | Когда использовать |
| --- | --- | --- | --- |
| Standard merge | schema применена; БД может быть непустой | staging + merge/UPSERT, PK/FK/indexes активны | default для development, повторного импорта и неизвестного host |
| `--initial-load` | все canonical GAR tables пусты; БД выделена под bootstrap | вторичные indexes восстанавливаются после raw import | fresh disposable database, когда нужен контролируемый bulk lifecycle |
| `--initial-load --direct-copy` | те же условия, оператор принимает отсутствие UPSERT | native COPY сразу в canonical tables | измеренный fresh-load path с обязательным post-import integrity |
| Direct-copy pipeline | direct initial load + plan совместимых XML | bounded parser/COPY workers, durable row ranges | только после `gar:import:plan` и host-specific capacity review |

Самый короткий поддерживаемый production path не требует tuning options:

```shell
make data-gar-import
make data-status
make data-address-rebuild
```

Make target импортирует регионы `50,77` с batch `50000` и четырьмя workers.
Для development эквивалентная явная команда:

```shell
docker/compose/dev.sh run --rm --no-deps \
  --volume /srv/geo-registry-data/gar/full:/data/gar:ro \
  app bin/app gar:import /data/gar \
  --regions=50,77 \
  --batch-size=50000 \
  --workers=4
```

## Initial Load

Консервативный initial load:

```shell
docker/compose/dev.sh run --rm --no-deps \
  --volume /srv/geo-registry-data/gar/full:/data/gar:ro \
  app bin/app gar:import /data/gar \
  --regions=50,77 \
  --batch-size=50000 \
  --workers=4 \
  --index-workers=2 \
  --initial-load
```

Direct COPY добавляется только для пустой dedicated database:

```shell
docker/compose/dev.sh run --rm --no-deps \
  --volume /srv/geo-registry-data/gar/full:/data/gar:ro \
  app bin/app gar:import /data/gar \
  --regions=50,77 \
  --batch-size=50000 \
  --workers=4 \
  --index-workers=2 \
  --initial-load \
  --direct-copy
```

`--direct-copy` не создаёт staging table и не выполняет `ON CONFLICT`.
Duplicate, violated constraint или несовместимый row останавливает atomic batch
без продвижения его checkpoint. Для непустой БД остаётся только standard merge.

`--restart` несовместим с `--initial-load`: индексный/constraint recovery state
нельзя бросить внутри той же БД. Если эксперимент осознанно отменён,
пересоздайте только dedicated disposable database. Не удаляйте operation rows
или index snapshots вручную.

## Planner И Pipeline

До pipeline получите read-only plan:

```shell
docker/compose/dev.sh run --rm --no-deps \
  --volume /srv/geo-registry-data/gar/full:/data/gar:ro \
  app bin/app gar:import:plan /data/gar --regions=50,77
```

Первая строка показывает manifest hash, число XML, суммарный размер и число
pipeline candidates. Это bytes источника, а не число canonical rows.
`pipeline_candidate` содержит manifest-relative path, size, dependency priority
и `auto=yes|no`. Planner не создаёт operation и не меняет checkpoints.

Минимальная связь options:

| Option | Требует | Контракт |
| --- | --- | --- |
| `--pipeline-file=<path|auto>` | `--initial-load --direct-copy` и `--pipeline-writers` | path только manifest-relative; `auto` выбирает совместимые data-phase XML |
| `--pipeline-writers=1..4` | `--pipeline-file` | входит в общий `--workers=1..16` budget |
| `--pipeline-parsers=1..4` | pipeline | parser + writer counts не превышают `--workers` |
| `--pipeline-fused-ranges` | `--pipeline-parsers`; разрешает parsers до `8` | worker удерживает fragment до COPY, избегая второго payload transport |
| `--pipeline-file-concurrency=1..2` | fused ranges | параллелит файлы одной dependency phase |
| `--pipeline-table-aware-files` | fused ranges и file concurrency `2` | завершает canonical table groups последовательно |
| `--pipeline-buffer-mib=16..64` | fused ranges | общий encoded in-flight COPY window |
| `--pipeline-fragment-mib=8..16` | fused ranges | предел raw/encoded fragment |
| `--overlap-table-indexes` | direct initial load | разрешает early index restoration завершённых tables |
| `--overlap-index-workers=1..4` | overlap indexes | не превышает final `--index-workers` |
| `--overlap-index-start-percent=0..99` | overlap indexes | задерживает early admission по доле завершённых source bytes |
| `--persistent-index-workers` | initial load | переиспользует bounded processes/connections между index snapshots |

Это tuning surface, а не обязательный quick start. Измеренный профиль одного
dedicated NVMe host и отклонённые варианты находятся в
[resource saturation benchmark](../migration/gar-import-resource-saturation-benchmark.md).
Не переносите его worker/memory/overlap значения на shared или неизвестный host
без собственного соседнего A/B и контроля RSS, WAL, I/O и E2E.

## Deferred Constraints

| Option | Требует | После raw import |
| --- | --- | --- |
| `--defer-foreign-keys` | direct initial load | exact FK definitions восстанавливаются как `NOT VALID`, затем валидируются bounded pool |
| `--foreign-key-workers=1..4` | deferred FK | управляет только validation pool; default `2` |
| `--defer-primary-keys` | deferred FK | PK/backing indexes bulk-build до FK restore; definitions и hashes проверяются |
| `--overlap-index-foreign-keys` | deferred FK + overlap indexes | разрешает перекрыть часть post-raw index/FK work |

До exact definition parity, завершённых checkpoints и validated constraints
operation не становится `ready`. `PK`, `unique`, `CHECK` и `NOT NULL` остаются
границами корректности, кроме явно выбранного и проверяемого deferred-PK
lifecycle.

## Resume И Наблюдение

```shell
make data-status
```

Для development тот же снимок дают:

```shell
docker/compose/dev.sh run --rm --no-deps app bin/app gar:status --regions=50,77
docker/compose/dev.sh run --rm --no-deps app bin/app gar:activity
```

Durable identity включает source manifest и режим записи. Execution knobs,
например batch size и число worker processes, можно менять при совместимом
resume; нельзя переключать незавершённую operation между merge и direct-copy
или подменять source.

Каждый committed batch продвигает checkpoint в той же transaction. Pipeline
дополнительно хранит completed row ranges и публикует file checkpoint только
для непрерывного префикса. После process/SSH/worker failure повторите ту же
совместимую команду: незакоммиченный COPY откатывается, completed ranges не
переписываются. Не используйте `--restart` как первую реакцию на timeout.

Для initial load безопасный terminal state — `phase=ready`, отсутствующий
index/FK backlog и validated constraints. До него application runtime не
подключают к этой БД.

## Success Gate

После любого режима import обязательны отдельные projection и integrity gates:

```shell
make data-address-rebuild
```

Эквивалентные проверки:

```shell
docker/compose/dev.sh run --rm --no-deps app \
  bin/app gar:address-search:rebuild --batch-size=50000
docker/compose/dev.sh run --rm --no-deps app \
  bin/app gar:integrity --regions=50,77 --deep --only-failed
docker/compose/dev.sh run --rm --no-deps app \
  bin/app gar:status --regions=50,77 --exact
```

Import success не означает search readiness. Наблюдаемый результат закрыт,
когда canonical operation готова, integrity не печатает failed checks, а
`address_search` прошёл exact regional parity. OpenSearch строится только после
этого и остаётся перестраиваемой проекцией.

## Evidence И Performance

Current guide не владеет конкретными benchmark counters. Они привязаны к
manifest, host и branch в `docs/migration/`:

- [index lifecycle](../migration/gar-import-index-lifecycle-benchmark.md);
- [direct COPY](../migration/gar-import-direct-copy-benchmark.md);
- [bounded pipeline](../migration/gar-import-pipeline-benchmark.md);
- [deferred foreign keys](../migration/gar-import-foreign-key-lifecycle-benchmark.md);
- [resource saturation](../migration/gar-import-resource-saturation-benchmark.md);
- [optimization plan](../migration/gar-import-optimization-plan.md).

Новый tuning claim сначала получает exact source manifest, host/storage
profile, before/after command, correctness parity и повторяемый measurement;
только после этого он может изменить project default.
