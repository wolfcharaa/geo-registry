# Deployment: Выбор Сценария

Эта страница выбирает маршрут. Она не заменяет runbook и не разрешает build,
push, deploy, migration, restore или cleanup. Все production-команды выполняет
non-root deployment user на заранее выбранном Docker context и exact release.

## Сначала Выберите Вход

| Состояние и цель | Связность target | Основной runbook | Готовность доказана, когда |
| --- | --- | --- | --- |
| Новый сервер, есть проверенный application PostgreSQL backup | registry либо offline media | [Новый сервер с backup](deploy-with-backup.md) | restore, GAR gates и HTTP smoke прошли |
| Новый сервер, backup нет | доступ к официальным источникам и registry | [Наполнение из источников](deploy-from-sources.md) | import, `address_search`, backup результата и smoke прошли |
| Существующий managed deployment обновляется | registry либо `app-update` media | [Update в общем release runbook](release-deploy.md#обновить-существующий-managed-deployment) | exact image, migration/data gate и smoke записаны в evidence |
| Полностью изолированный новый core host | `new-host-core` media | [Линейный offline new-host runbook](offline-new-host.md) | `HOST-CHECK.sh` подтвердил host/media intent, application/PostgreSQL images и выбранный data artifact проверены локально, smoke прошёл |
| Изолированный host с OpenSearch projection | `new-host-opensearch` media | [Линейный offline new-host runbook](offline-new-host.md), затем `make data-opensearch` | `HOST-CHECK.sh` подтвердил три image и data-path, индекс перестроен из PostgreSQL |
| Нужно заранее provision publisher trust | независимый административный канал, без release media | [Offline signing trust](offline-signing-trust.md) | раздельные release/media principals, fingerprint sets и защищённые `allowed_signers` получили `status=ready` |
| Нужен production reverse geocode | отдельный Nominatim stack | [Nominatim lifecycle](nominatim-lifecycle.md) | exact image/PBF или backup identity, `/status`, reverse smoke и rollback branch доказаны |
| Нужно произвести release artifact | connected producer | [Source release](source-release.md) | tag OID, image digest/ID, platform и config revision связаны |
| Нужно записать release на флешку/диск | producer с Docker, готовыми images и release signing key | [Offline release](offline-release.md) | outer archive и media manifest подписаны, tooling проверен до исполнения, chunks потоково проверены и archive атомарно собран |
| Нужно только проверить recovery contract | read-only | [Backup/restore](data-backup-restore.md) и `make recovery-rehearsal-plan` | target, backup, off-host copy и recovery strategy не имеют blockers |

Не смешивайте fresh, restore и update. `data-init` работает только с отсутствующей
application database; `data-restore` создаёт отсутствующую БД из проверенного
backup; `deploy-update` требует существующий managed deployment.

## Что Входит В Artifact

| Artifact | Содержит | Не содержит | Когда выбирать |
| --- | --- | --- | --- |
| Git tag/source checkout | source, Compose, scripts, docs, locked package metadata | images, data, secrets | connected build/deploy или review |
| Offline `app-update` | Git bundle, application image, manifests, installer/host doctor/checkout bootstrap, `RELEASE.md`, `DEPLOY.md` | PostgreSQL image, data, OpenSearch, Nominatim | update host, где support images уже доступны |
| Offline `new-host-core` | всё из `app-update` + exact PostgreSQL image | application data по умолчанию, OpenSearch, Nominatim | новый host без registry |
| Offline `new-host-opensearch` | всё из `new-host-core` + exact OpenSearch image | application data по умолчанию, OpenSearch index, Nominatim | новый изолированный host с перестраиваемой fuzzy-проекцией |
| Backup-data `new-host-core` | core images + verified application PostgreSQL backup | raw GAR XML, OpenSearch index, Nominatim database | физический перенос уже наполненного core service |
| Source-data `new-host-core` | core images + официальный GAR full XML ZIP + provenance manifest | готовая application database, OpenSearch index, Nominatim database | fresh bootstrap из источника без сети |
| Standalone PostgreSQL backup directory | custom dump + `manifest.txt` | code/images, OpenSearch, Nominatim | connected/offline restore с отдельно полученным release |

`RELEASE_INCLUDE_APPLICATION_DATA=1` включает только application PostgreSQL,
а `RELEASE_INCLUDE_GAR_SOURCE=1` — только raw GAR source с provenance. Флаги
независимы, но source bundle разрешён только для `new-host-core` и
`new-host-opensearch`. Ни один вариант не переносит optional integrations.
OpenSearch после restore/import перестраивается из `address_search`, если его
image уже доступен target.

Offline archive не устанавливает Linux, Docker/Compose и host packages. Эти
prerequisites provisioned заранее; versioned `HOST-CHECK.sh` проверяет их,
exact `ID`/`VERSION_ID` утверждённой ОС для new-host media, локальный Docker
context, platform, media scope и выбранный data intent до установки или
`docker load`. После установки versioned `BOOTSTRAP.sh` атомарно
создаёт exact-tag checkout и связывает с ним проверенный image payload без
обязательной второй физической копии на одном filesystem.

## Общий Lifecycle

Connected и offline delivery различаются только получением artifacts:

```text
exact tag/OID
  -> exact image digest/ID и platform
  -> target doctor/plan
  -> artifact acquire + verify
  -> backup/data compatibility gate
  -> одна разрешённая mutation
  -> bounded readiness + business smoke
  -> evidence и выбранная recovery branch
```

Перед первой mutating-командой deployment-сессии задаются три значения:

```shell
export DEPLOY_TARGET=<approved-target-label>
export DEPLOY_EXPECTED_DOCKER_CONTEXT=<already-selected-context>
export DEPLOY_CONFIRM_TARGET="${DEPLOY_TARGET}"
```

`deploy-doctor` и `deploy-plan` не переключают context. Build/pull/load отделены
от service mutation; production Compose использует `--no-build --pull never`.
Rollback разрешён только если data contract совместим. Restore и удаление
volumes — отдельные операции, а не часть code rollback.

## Роли Документов

- [Source release](source-release.md) принадлежит producer: source identity,
  build, freeze и отдельная publication.
- [Offline release](offline-release.md) принадлежит producer и media operator;
  в archive он поставляется как краткий `RELEASE.md`.
- [Offline signing trust](offline-signing-trust.md) принадлежит host/release
  administrators и выполняется независимым каналом до подключения release
  media к executable workflow.
- [Offline new-host](offline-new-host.md) связывает transport, bootstrap,
  restore/fresh data path и первую активацию в один порядок без дублирования
  reference-контрактов.
- [Release deploy](release-deploy.md) — общий versioned operator contract;
  в archive он поставляется как подробный `DEPLOY.md`, поэтому остаётся
  самодостаточным.
- [Новый сервер с backup](deploy-with-backup.md) и
  [новый сервер из sources](deploy-from-sources.md) — короткие линейные пути
  внутри repository.
- [Production Compose](production-compose.md) — topology/config/image reference.
- [Backup/restore](data-backup-restore.md) — formats, preflight, shadow restore
  и recovery boundary.
- [Troubleshooting](troubleshooting.md) — symptom, diagnosis, safe next action.

## Известные Незакрытые Ветки

- Nominatim не входит в production core Compose и не имеет общего offline
  bundle с application release. Его image, OSM PBF и database recovery описаны
  как отдельный, пока не автоматизированный
  [operator lifecycle](nominatim-lifecycle.md).
- Автоматический restore после partial deployment запрещён: фактические writes
  могут быть новее backup. Сначала классифицируйте state и выполните
  `deploy-handover` по [основному runbook](release-deploy.md#recovery-и-диагностика).
- Production-like recovery rehearsal и измеренные RPO/RTO ещё не закрыты;
  plan и evidence recorder готовы, но актуальный внешний gate зафиксирован в
  [roadmap](../migration/deployment-hardening-roadmap.md#h62-external-production-like-rehearsal).
