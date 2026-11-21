# Roadmap Усиления Release И Deployment

- Статус: `Active`
- Обновлено: `2026-11-21`
- Операторский контракт: [release-deploy.md](../deployment/release-deploy.md)
- Производство релиза: [source-release.md](../deployment/source-release.md)
- Offline transport: [offline-release.md](../deployment/offline-release.md)
- Recovery: [data-backup-restore.md](../deployment/data-backup-restore.md)

## Назначение

Roadmap переводит release и deployment tooling на единый проверяемый lifecycle:
immutable source и image identity, отдельная публикация, явная цель, защита от
параллельной мутации, bounded verification и сохранённое evidence. Изменения
выполняются совместимыми slices; существующие релизы `v0.2.x` остаются
проверяемыми своими versioned scripts и manifest formats.

Документ не разрешает сам по себе push Git refs или images, deployment,
migrations, restore, cleanup либо удаление старых artifacts. Каждая внешняя или
production mutation требует отдельного запуска на явно подтверждённой цели.

## Проверенная Точка Старта

Уже реализованы exact application tag/digest, local runtime verification,
production `--no-build --pull never`, атомарные offline archives, annotated-tag
Git bundle, fail-closed restore в отсутствующую БД, migration/GAR gates и
application-only release switch без удаления persistent volumes. Versioned
bootstrap installer проверяет внешний checksum, точный flat member list,
manifest, Git tag и внутренние checksums до атомарной публикации release
directory на чистом target. Source-based offline bootstrap переносит официальный
GAR full XML ZIP с version/date/URL, acquisition time, size и SHA-256 и публикует
его на target атомарно.

Открытые ограничения после H7:

- полный production-like backup/restore rehearsal ещё не сохранён как recovery
  evidence;
- offline transport не владеет Nominatim image/data lifecycle; точная текущая
  граница зафиксирована в
  [Nominatim lifecycle](../deployment/nominatim-lifecycle.md);
- detached OpenSSH signature verification и раздельные release/media trust
  domains реализованы, но production assurance остаётся внешним gate, пока не
  утверждены owner/private-key custody, реальные fingerprints,
  rotation/revocation и независимый target trust provisioning;
- offline transport проверяет заранее provisioned Linux/Docker host, но не
  переносит distro-specific Docker/Compose packages и не устанавливает ОС;
  такой bootstrap требует отдельной утверждённой platform/package policy.

## Порядок Реализации

| Этап | Результат | Статус |
| --- | --- | --- |
| H1 | Immutable manifest и удалённо проверяемая публикация | `Completed in main` |
| H2 | Source preparation до build и единый final tag OID | `Completed in main` |
| H3 | Target plan, capabilities, lock и deployment evidence | `Completed in main` |
| H4 | Явные offline scopes и полный local image identity | `Completed in main` |
| H5 | Bounded health/business smoke и observation result | `Completed in main` |
| H6 | Production-like recovery rehearsal и сохранённые RPO/RTO | `In progress; external gate pending` |
| H7 | Shell runtime и строгий state contract | `Completed in main` |
| H8 | Read-only offline host/media readiness | `Completed in main` |
| H9 | Chunked removable-media transport и atomic assembly | `Completed in main` |
| H10 | Exact host OS binding для new-host media | `Completed in main` |
| H11 | Линейный offline new-host operator path | `Completed in main` |
| H12 | Проверяемый offline signing trust anchor | `Completed in main` |
| H13 | Раздельные release/media trust domains | `Completed in main` |

## H1 — Manifest И Registry Publication

### H1.1 — Совместимый manifest v3

- [x] Сохранить поддержку чтения legacy manifest v1/v2.
- [x] Добавить в v3 `release_tag`, full release/config OID, archive size,
  explicit image set, registry digest, local image ID/config digest и
  `assurance=integrity-only`.
- [x] После `docker load` сверять фактический image ID с manifest, а не доверять
  одному tag.
- [x] Покрыть принятие v1/v2/v3 и отказ при несовпадающем image ID contract
  test-ом.

Success evidence: `make release-check` проходит; новый `source-manifest.txt`
имеет `manifest_format=3`. Последняя безопасная точка остановки — до
`docker load`; при несовпадении после load services и data не изменяются,
загруженный объект не считается verified.

### H1.2 — Удалённая проверка connected publication

- [x] После `docker push` разрешать success только когда registry tag и exact
  digest удалённо разрешаются в ожидаемый platform digest.
- [x] Атомарно записывать ignored `phase-manifest.txt` только после успешной
  remote verification.
- [x] Сохранять release/source OID, config revision, platform, image identity,
  assurance, actor и UTC verification time.
- [x] Проверять success и remote digest mismatch через fake-registry contract.

Phase evidence не публикует Git refs и не является deployment evidence. Если
push завершился, а remote verification или запись state не прошла, повторный
`release-publish` должен проверить тот же immutable digest; Git tag/release
наружу до успешного gate не публикуется.

### H1.3 — Verified resume и retention

- [x] Расширить phase manifest состояниями `prepared`, `built`,
  `registry-published`, `offline-exported` и строгими reuse predicates.
- [x] Ввести output lock для одного release/platform во всех build, freeze,
  publish и offline artifact entrypoints.
- [x] Добавить preview-only список release candidates с TTL и защитой current,
  tagged и actively locked artifacts;
  удаление оставить отдельной явно подтверждаемой операцией.

Не требуется отдельный registry cleanup daemon. Достаточны machine-readable
state, protected references и безопасный preview.

`make release-candidates` использует TTL семь дней по умолчанию, показывает
state/protection/expiration/lock и никогда не удаляет файлы. Lock реализован
через kernel `flock`: аварийное завершение освобождает владение автоматически,
а оставшийся lock-файл хранит только последнее диагностическое metadata.

`phase_manifest_format=2` обновляется атомарно и накапливает независимые
bindings `prepared`, `built`, `frozen`, `registry-published`,
`offline-payload`, `offline-exported`. Verified build, registry publication и
offline artifacts переиспользуются только после проверки source/config OID,
platform, image reference/digest/ID и фактических checksum/size. Потерянный или
изменённый verified artifact вызывает fail-closed; tooling не пересобирает его
молча под той же release identity.

Contract tests подтверждают atomic merge, сохранение ранних фаз, binding
mismatch, lock contention, remote publication reuse и retention preview.
Реальные production image build и offline transport tar в этом slice не
создавались; их runtime rehearsal остаётся частью следующего разрешённого
release window.

## H2 — Source Preparation До Build

- [x] Добавить read-only `release-plan` с version, platform, intended image
  reference, source OID и config revision.
- [x] Отделить локальную подготовку final release commit/tag от artifact build;
  preparation не строит и не публикует artifacts.
- [x] Строить image только из существующего prepared OID/tag; build не создаёт,
  не двигает и не публикует refs.
- [x] Убрать необходимость post-build release commit, не ослабляя проверку
  exact runtime image.
- [x] Обновить source/offline runbooks и failure tests для нового tag-контракта.

`prepare-release-source` атомарно готовит tracked source identity format 2 без
ещё не существующего digest и оставляет commit/tag оператору для review.
`build-production` принимает этот формат только когда annotated tag указывает
на текущий clean HEAD. `freeze-release` записывает exact digest, image ID,
source OID и config revision в ignored `release-artifact.env`, не меняя source
или refs. Connected и offline production проверяют этот binding; offline
transport переносит artifact identity отдельным файлом.

Contract test проходит success path от source preparation до build, freeze,
fake-registry publication и offline export, а также отклоняет dirty source и
tag OID mismatch до Docker build. Реальный tag, image, push и transport archive
в этом slice не создавались. Legacy `v0.2.x` сохраняет прежнюю допустимую
границу в своих versioned scripts; существующие tags никогда не перемещаются.

## H3 — Target Plan, Lock И Evidence

- [x] Добавить `deploy-doctor` и read-only `deploy-plan`: target label, Docker
  context/endpoint, project, host platform, current/desired identity, rendered
  config checksum, service scope, data mode, backup gate и last safe abort.
- [x] Не допускать production mutation с неявным или неподтверждённым target.
- [x] Ввести один per-target lock для init, restore, update, migrations и
  release switch; lock охватывает bounded smoke и запись результата.
- [x] Привязать update к проверенному backup manifest текущего deployment и
  явно классифицировать schema compatibility.
- [x] Сохранять current/previous/desired identity, actor, timing, checks,
  migration/backup/smoke status и final/partial state.
- [x] Перенести полную orchestration из Make recipes в testable scripts; Make
  остаётся тонким facade.

Автоматический rollback или restore после неоднозначной ошибки запрещён.
Partial state сохраняет diagnostics и recovery branch; data restore выполняется
только отдельной подтверждённой процедурой.

Первый slice H3 добавляет `make deploy-doctor` и `make deploy-plan`. Обе команды
требуют явные `DEPLOY_TARGET` и `DEPLOY_EXPECTED_DOCKER_CONTEXT`, не выбирают
context сами и не выполняют `pull`, `load`, запуск containers, migrations или
запись evidence. Endpoint печатается без userinfo. Plan считает checksum по
отсортированным service hashes итоговой Compose-модели, поэтому secret values
не попадают в вывод или временный state. Для `DEPLOY_DATA_MODE=update` и
`restore` требуется локально проверяемый `DEPLOY_BACKUP_DIR`; update также
связывает `application_revision` backup с source OID текущего container.

Недоступный Docker Engine, отсутствующие secrets, несовпавший context,
неполная artifact identity, invalid backup или невозможность получить
rendered config дают `status=blocked`. Это discovery gate, а не разрешение на
mutation. Следующие slices подключают тот же target contract, lock и evidence
непосредственно к mutating entrypoints.

Второй slice H3 вводит единый target gate в production Compose wrapper и в
entrypoints, способные изменить secret file, local image store, backup либо
data до первого Compose mutation. Оператор явно задаёт `DEPLOY_TARGET`,
`DEPLOY_EXPECTED_DOCKER_CONTEXT` и совпадающий `DEPLOY_CONFIRM_TARGET`.
Read-only `config`, `ps`, `logs`, doctor, plan и update/backup preflight не
требуют confirmation; mutating commands fail-closed до обращения к Docker.
Wrapper теперь распознаёт Compose command после global options, поэтому
`--profile opensearch up` получает те же `--no-build --pull never` и target
gate, что обычный `up`. `build`, `publish` и `push` через production wrapper
запрещены и остаются отдельными release operations.

Третий slice H3 добавляет ignored kernel `flock` на target и наследование его
descriptor дочерними production-wrapper вызовами. Init, image acquisition,
restore, fresh database initialization, backup, update и release switch
сериализуются по `DEPLOY_TARGET`; конкурентный owner получает fail-fast и
metadata активной операции. `deploy-start` перенесён из многострочного Make
recipe в `deploy-start.sh`, а update smoke — внутрь `update-deployment.sh`,
поэтому один lock теперь охватывает data gates, activation и smoke.

Финальный slice H3 переносит lock перед фактический update-preflight, связывает
update с bytes/SHA-256 backup, его `application_revision` и текущим source OID,
а также требует классификацию schema compatibility. Каждая activation/update
пишет отдельное operation evidence, атомарно продвигает `current.env` и
`previous.env`, сохраняет статусы artifact/backup/migrations/data/smoke. Ошибка
до service/data mutation завершается `safe-abort`; ошибка после начала mutation
публикует `partial.env` и блокирует последующие изменения. Снять блок можно
только отдельным подтверждённым `deploy-handover`, который архивирует выбранную
recovery branch, но сам не выполняет rollback, restore или service mutation.

## H4 — Offline Scopes

- [x] Назвать текущий минимальный scope `app-update`: application image и
  optional application PostgreSQL backup, но без support images.
- [x] Добавить `new-host-core` с exact application и PostgreSQL images,
  полученными из rendered production model.
- [x] Добавить `new-host-opensearch` с третьим exact image из rendered
  optional profile; индекс остаётся перестраиваемой проекцией.
- [x] Заменить обязательный registry pull в offline init/restore на fail-closed
  проверку exact уже загруженного PostgreSQL image.
- [x] Оставить OpenSearch отдельным optional scope, Nominatim — отдельным data
  lifecycle.
- [x] Проверять count/reference/digest/ID/platform каждого image после load.
- [x] Переносить versioned bootstrap installer и fail-closed устанавливать
  transport через private staging directory без заранее полученного checkout.
- [x] Поддержать detached OpenSSH signature checksum sidecar и fail-closed
  verification через provisioned отдельно `allowed_signers`/principal.
- [x] Зафиксировать, что checksum обеспечивает integrity только относительно
  доверенно полученного значения и не является publisher authentication.

Первый slice H4 добавляет обязательный producer contract
`RELEASE_OFFLINE_SCOPE=app-update`. Scope записывается в `source-manifest.txt`,
phase evidence и имя transport archive; повторное использование проверяет его
вместе с release/config/platform identity. Legacy manifest v3 без поля
читается как `app-update`, но новый producer всегда пишет поле явно.

Финальный slice H4 добавляет `new-host-core`: producer получает application и
PostgreSQL references из rendered production Compose без optional profiles,
требует digest-pinned support image и сохраняет для обоих role, reference,
digest, local image ID и platform. Target либо повторно использует оба уже
совпавших local objects, либо проверяет archive и после `docker load` снова
сверяет обе identity. `data-init` и `data-restore` пропускают registry pull
только для валидного new-host scope; отсутствие или mismatch PostgreSQL image
завершается fail-closed. `new-host-opensearch` дополнительно связывает третий
exact image из optional profile, но не переносит индекс: projection
перестраивается из PostgreSQL. Nominatim остаётся отдельным data lifecycle.
Transport manifest сохраняет `assurance=integrity-only`: соседний checksum не
объявляется аутентификацией издателя. Отдельная OpenSSH signature может повысить
transport verification до `publisher-authenticated`, но только относительно
заранее provisioned trust anchor; policy владения ключами остаётся внешним gate.

## H5 — Bounded Verification

- [x] Добавить connect и total timeout ко всем deployment smoke requests.
- [x] Проверять health и один representative address-search flow через
  публичный HTTP contract.
- [x] Записывать deadline, endpoint без credentials и результат в deployment
  evidence.
- [x] Проверить timeout/failure branch без production mutation.

Полный Postman suite остаётся release/integration gate и не переносится в
короткий deployment smoke.

H5 заменяет unbounded health-only вызов четырьмя HTTP requests под общим
`45s` budget. Каждый request получает connect timeout `3s` и total timeout не
больше `10s` либо оставшегося общего budget. После live/startup/ready tooling
вызывает публичный `GET /api/addresses/search` для стабильного GAR объекта
региона 50 и проверяет success/meta/non-empty suggestions/expected object ID.
Endpoint сохраняется без credentials вместе с budget и отдельными health/search
status в том же operation evidence; failure после activation остаётся partial.
Contract test подтверждает success, HTTP timeout и invalid business response,
а также отсутствие Docker mutation в failure branch.

## H6 — Recovery Gate

### H6.1 — Read-only Rehearsal Contract

- [x] Добавить план, который связывает distinct source/rehearsal targets,
  exact release, проверенный application PostgreSQL backup и off-host copy
  reference без mutation.
- [x] Зафиксировать обязательную стратегию Nominatim, observation window,
  определения RPO/RTO и каталог будущего evidence.
- [x] Fail-closed отклонять active application target, существующую target DB,
  совпавшие source/target labels и попытку молча пропустить Nominatim.
- [x] Contract test-ом доказать read-only поведение и отсутствие secret values
  в выводе.
- [x] Добавить отдельный recorder, который после внешнего запуска требует все
  recovery gates/timestamps, вычисляет RPO/RTO и атомарно сохраняет evidence.

`make recovery-rehearsal-plan` переиспользует `deploy-plan` в режиме
`restore/core`, повторно проверяет backup bytes/SHA-256 и читает target database
state. Если PostgreSQL ещё не запущен, отсутствие БД остаётся явным deferred
gate и повторно проверяется самим restore entrypoint. План не создаёт evidence,
не поднимает containers и не разрешает rehearsal: он формирует проверяемый
контракт для отдельного авторизованного запуска. Off-host reference является
не secret label утверждённой копии, но не подменяет её фактическую проверку.

`make recovery-rehearsal-record` не выполняет Docker или data mutations. Он
принимает сохранённый ready-plan только с явным target confirmation, требует
verified backup/off-host copy, passed restore/migration/GAR/OpenSearch/smoke и
совпадающий Nominatim result, повторно хеширует backup, требует reference на
execution logs/artifacts, проверяет порядок UTC timestamps, вычисляет RPO/RTO и
публикует mode `0600` evidence в plan-bound target directory. Это
закрывает формат результата, но не доказывает, что внешняя репетиция уже была.

### H6.2 — External Production-like Rehearsal

- [ ] На утверждённой production-like цели выполнить полный application
  PostgreSQL backup и restore в новый target.
- [ ] Применить migrations из exact release image, выполнить GAR integrity и
  exact status gates.
- [ ] Перестроить OpenSearch из восстановленного PostgreSQL и проверить parity.
- [ ] Зафиксировать размер, длительность, RPO/RTO, operator, off-host copy,
  checksums и post-restore checks.
- [ ] Отдельно подтвердить Nominatim backup/restore либо утверждённый rebuild
  path.

Tooling tests не закрывают этот gate. До сохранённого rehearsal evidence
backup остаётся проверенным artifact, но не доказанным production recovery.

## H7 — Shell Runtime И Строгий State Contract

- [x] Проверять все tracked и unignored POSIX shell-сценарии через единый
  syntax/ShellCheck gate и отклонять неподдерживаемые shebang.
- [x] Ввести общий atomic key/value runtime для release phase state и
  deployment evidence.
- [x] Fail-closed отклонять duplicate, unknown и malformed keys, multiline
  values, symbolic-link targets и не-directory state paths.
- [x] Сохранить публичные entrypoints и форматы, выделив release state и
  deployment evidence в отдельные capability-библиотеки.
- [x] Покрыть strict schema, atomic merge, cleanup temporary files и resolver
  contract failure tests.

`shell-runtime-lib.sh` записывает state во временный файл в том же каталоге и
публикует его atomic rename. `release-state-lib.sh` и
`deployment-evidence-lib.sh` владеют своими закрытыми schemas, а прежние
`release-lib.sh` и `deployment-lib.sh` остаются совместимыми aggregators для
существующих scripts. Resolver принимает только безопасное имя соседней
library и не разрешает path traversal либо отсутствующий capability-файл.

Этот slice не меняет operator commands, release identity, recovery branches
или сохранённые formats. Новое наблюдаемое поведение возникает только для
повреждённого либо подменённого state: операция останавливается до публикации
новой версии файла, исходный state остаётся нетронутым, temporary files
удаляются. Contract подтверждён `make release-check`; live build, push,
deployment и recovery rehearsal в H7 не выполнялись.

## H8 — Offline Host И Media Readiness

- [x] Поставлять versioned `HOST-CHECK.sh` в каждом offline transport.
- [x] Атомарно создавать checkout exact annotated tag через versioned
  `BOOTSTRAP.sh`, не дублируя image tar на одном filesystem.
- [x] Требовать явные scope и delivery intent до установки носителя.
- [x] Связать complete new-host intent с application backup, raw GAR source
  либо обоими независимыми data-path.
- [x] Проверять Linux/platform, локальный Docker context, Engine, Compose
  `2.24.4+`, `config --hash`, host commands и место в Docker root read-only.
- [x] Переносить в manifest minimum/recommended CPU, RAM и disk из production
  PostgreSQL profile и проверять minimum через фактический Docker daemon.
- [x] Печатать границы: OpenSearch index перестраивается, Nominatim исключён,
  OS/Docker packages не входят в transport.
- [x] Contract test-ом отклонять scope/context/version/intent mismatch без
  Docker mutation.

H8 отделяет cryptographic/manifest verification transport от готовности
чистого target. `status=ready` доказывает согласованность host prerequisites и
состава конкретного media с выбранным intent, но не является capacity plan для
роста PostgreSQL и не устанавливает host runtime. Следующий возможный slice
требует сначала выбрать поддерживаемую ОС, package repository snapshot и
политику обновления Docker; без этого универсальный «offline installer ОС» был
бы непроверяемым обещанием.

## H9 — Chunked Removable-media Transport

- [x] Делить verified outer archive на ограниченные chunks без изменения
  release identity или signed checksum.
- [x] Фиксировать exact name/size/SHA-256 каждого chunk и exact regular-file
  list media directory.
- [x] Потоково проверять реконструируемый outer SHA-256 в read-only dry-run без
  временного многогигабайтного archive.
- [x] Fail-closed отклонять signed-to-unsigned downgrade, повреждённый chunk,
  лишний regular file и существующий assembly destination.
- [x] Отдельно подписывать media manifest и связывать с ним assembler,
  libraries и доступную до assembly копию runbook, чтобы tooling проверялся до
  первого исполнения с носителя.
- [x] Собирать `.tar` и sidecars в private staging и публиковать одним rename.
- [x] Покрыть signed happy path и failure branches contract test-ом.

H9 закрывает перенос через filesystems с ограничением одного файла, включая
типичный FAT32-сценарий, при default chunk `2 000 000 000` bytes. Outer checksum
и media manifest подписываются раздельно в namespaces
`geo-registry-offline-release` и `geo-registry-offline-media`; доверие обоим
дают только заранее provisioned `allowed_signers`. Target вручную проверяет
media signature и checksum tooling до запуска `ASSEMBLE.sh`, после чего
assembler повторяет проверки. Реальная запись/извлечение физического носителя
и полный multi-gigabyte archive в этом slice не выполнялись.

## H10 — Exact Host OS Binding

- [x] Требовать для new-host media explicit `ID` и `VERSION_ID` утверждённого
  target `/etc/os-release`, не выводя их из producer host.
- [x] Связать OS contract с release manifest и verified-resume phase state.
- [x] До установки сравнивать release OS identity с фактическим target и
  fail-closed отклонять mismatch.
- [x] Сохранить `app-update` как preprovisioned-host contract без ложного
  обещания переноса ОС.
- [x] Покрыть ready path и wrong-OS failure branch contract test-ом.

H10 устраняет неоднозначное «любой Linux»: каждый new-host artifact строится
под exact заранее утверждённую distribution/version pair. Это ещё не package
support matrix и не offline installer Docker. Следующий platform slice требует
внешнего решения о поддерживаемых OS pair, точных Docker/Compose package
versions, repository snapshot/signing keys и update/rollback policy; без этих
входов tooling намеренно только блокирует неверный target.

## H11 — Линейный Offline New-host Path

- [x] Связать producer, removable media, target verification, atomic install и
  exact-tag checkout одним task-oriented runbook.
- [x] Разделить restore и fresh import как взаимоисключающие data paths.
- [x] Убрать из first-install маршрута low-level shadow restore и прямой
  `change-release`.
- [x] Зафиксировать `data-restore` для готового backup и `deploy-start` как
  единственного владельца первой полной активации и smoke.
- [x] Добавить отдельный OpenSearch gate только после готового PostgreSQL и
  `address_search`.

H11 устраняет прежний конфликт: transport runbook предлагал recovery-oriented
shadow commands и application-only switch, тогда как production new-host
orchestration уже владеет managed restore и полным activation gate. Новый
[offline new-host runbook](../deployment/offline-new-host.md) задаёт порядок,
а подробные formats/failure semantics остаются в профильных reference docs.

## H12 — Проверяемый Offline Signing Trust Anchor

- [x] Зафиксировать независимый от release media provisioning channel как
  обязательный bootstrap publisher trust.
- [x] Проверять canonical path, owner и отсутствие небезопасной записи у
  `allowed_signers` и его direct parent directory.
- [x] Ограничить текущий contract одним principal и одним/двумя exact
  `ssh-ed25519` keys без options или wildcard.
- [x] Сравнивать полный фактический key set с независимо утверждёнными SHA-256
  fingerprints, включая двухключевое rotation window.
- [x] Покрыть read-only happy path, rotation и fail-closed branches contract
  test-ом.

H12 устраняет circular trust из формулировки «файл уже должен быть на target»:
теперь есть проверяемый pre-media gate и явный owner boundary. Repository всё
ещё не выбирает организационного владельца private key, реальный fingerprint,
custody/backup/rotation schedule или канал provisioning — эти значения должны
появиться во внешней security/change policy до production delivery.

## H13 — Раздельные Release/Media Trust Domains

- [x] Использовать разные signing keys и principals для outer release checksum
  и removable-media manifest.
- [x] Передавать release signer identity внутри подписанного media manifest v2.
- [x] На producer проверять outer signature через release trust file до split
  и подписания media manifest.
- [x] Требовать от assembler разные target trust files и principals для двух
  OpenSSH namespaces.
- [x] Сохранить legacy aliases только для outer signing/installer; старые
  media продолжают использовать собственный versioned `ASSEMBLE.sh`.
- [x] На trust doctor gate отклонять fingerprint overlap между ролями.
- [x] Покрыть раздельный happy path, общий trust file, общий principal и
  подмену release key media key contract tests.

H13 ограничивает blast radius: компрометация media signing key не даёт права
подписать outer release checksum, а release key не используется для первого
исполняемого tooling с носителя. Реальные keys, owners и rotation evidence
по-прежнему provisioned внешней security/change policy.

## Общий Completion Gate

Каждый slice завершается:

```shell
git diff --check
make release-check
make doctor
```

Изменённый shell дополнительно проходит `sh -n` и `shellcheck`. Build, push,
live deployment и recovery rehearsal указываются как выполненные только если
реально запускались на соответствующей цели.
