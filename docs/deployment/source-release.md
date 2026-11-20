# Source Release

Версия приложения состоит из application tag и зафиксированных Composer
releases:

- `wolfcharaa/geo-registry` — source release приложения;
- `romanfedorskij/message-bus-async` — Packagist package;
- `romanfedorskij/message-bus-async-worker` — Packagist package.

Историческая первая линия всех трёх проектов начиналась с `v0.1.0`. Последний
подготовленный application tag `v0.3.0` фиксирует
`message-bus-async v0.1.1` и `message-bus-async-worker v0.1.1` вместе с их
source references и dist archives. Library tags и Packagist metadata всегда
публикуются раньше зависящего от них application tag.

## Gate Опубликованных Зависимостей

Выпуск библиотек не принадлежит application runbook. Их public API, RU/EN
документация, tags, changelog и Packagist publication проверяются в
соответствующих library repositories. Geo Registry потребляет только уже
опубликованные версии и не использует sibling/path checkout как release input.

Перед application tag проверьте, что `app/composer.lock` содержит ожидаемые
Packagist versions, Git source OID и `dist.type=zip`, затем установите exact
lock в project runtime:

```shell
make build
make install
docker/compose/dev.sh run --rm --no-deps app composer validate --strict
make check
```

Отсутствующий dist archive, другой source OID или незапланированное изменение
lock останавливает application release. Не исправляйте это публикацией library
tag из Geo Registry workflow: сначала закройте library release в его
repository, затем осознанно обновите lock отдельным reviewable change.

## Единый Tag-Контракт Приложения

У приложения нет отдельного source tag и второго production tag с одинаковой
версией. Один новый annotated tag фиксирует final source commit до build.
Tracked `docker/compose/prod/release.env` формата 2 содержит version, platform,
image prefix/tag, но намеренно не содержит ещё не существующий digest. Exact
digest и image ID после build записываются в ignored
`docker/data/release/<tag>/release-artifact.env`; это устраняет невозможную
самоссылку «commit содержит digest image, чей label содержит OID этого commit».

Существующий tag нельзя перемещать или переиспользовать. Artifact construction
принимает только clean checkout, в котором annotated tag указывает на текущий
full OID; build, freeze и publication не создают и не меняют Git refs.

При первом подключении опубликованные packages добавляются из каталога `app/`:

```shell
cd app
composer require \
  'romanfedorskij/message-bus-async:^0.1' \
  'romanfedorskij/message-bus-async-worker:^0.1'
cd ..
```

Для последующих releases обновляйте только выбранную package family и
review-ьте изменения `composer.lock`.

## Подготовка Нового Application Tag

Начинайте на clean `main`; ниже `v1.0.0` — пример новой, ещё не существующей
версии:

```shell
export RELEASE_VERSION=v1.0.0
export RELEASE_PLATFORM=linux/amd64

git switch main
test -z "$(git status --porcelain)"
test "$(git branch --show-current)" = main
if git show-ref --verify --quiet "refs/tags/${RELEASE_VERSION}"; then
  echo "Tag already exists: ${RELEASE_VERSION}" >&2
  exit 1
fi
```

Сначала выполните read-only plan с теми же inputs:

```shell
make release-plan \
  DOCKER_IMAGE_PREFIX=registry.example/namespace/geo-registry \
  RELEASE_VERSION="${RELEASE_VERSION}" \
  DOCKER_PLATFORM="${RELEASE_PLATFORM}"
```

До source preparation plan показывает `next_action=prepare-release-source`.
Он печатает source OID, clean/branch/tag state, current non-secret config
revision, intended image reference, locked MessageBus OID и доступные Buildx
capabilities. Plan не создаёт tag, image или artifact. Dirty source и другая
branch дают `status=blocked` до любых mutations.

Проверить source и locked dependencies:

```shell
make doctor
make release-check
make check
make contract
make test-integration
git diff --check
git status --short
```

`app/composer.lock` должен содержать Packagist `zip` distributions, а не
`path`, и фиксировать утверждённые source references. Также проверяются
[data lifecycle](../guides/data-lifecycle.md),
[release parity](../migration/release-parity.md), worker lifecycle и открытые
operator approvals.

Подготовить tracked source identity:

```shell
make prepare-release-source \
  DOCKER_IMAGE_PREFIX=registry.example/namespace/geo-registry \
  RELEASE_VERSION="${RELEASE_VERSION}" \
  DOCKER_PLATFORM="${RELEASE_PLATFORM}"
```

Команда атомарно меняет только production Compose image/version,
`APP_USER_AGENT` в формате `geo-registry/MAJOR.MINOR` и
`docker/compose/prod/release.env`, проверяет rendered Compose, но не создаёт
commit, tag, image или artifact. Проверьте diff и создайте единственный release
commit и локальный annotated tag:

```shell
git diff -- docker/compose/prod/compose.yaml docker/compose/prod/release.env
git diff --check
git add docker/compose/prod/compose.yaml docker/compose/prod/release.env
git commit -m "CHORE(release): Подготовлен релиз ${RELEASE_VERSION}"
git tag -a "${RELEASE_VERSION}" -m "Release ${RELEASE_VERSION}"
test "$(git cat-file -t "refs/tags/${RELEASE_VERSION}")" = tag
test "$(git rev-parse HEAD)" = \
  "$(git rev-parse "refs/tags/${RELEASE_VERSION}^{commit}")"
```

Между release commit и созданием tag read-only plan остаётся заблокированным и
показывает `next_action=create-annotated-tag`; build в этом состоянии не
запускается. Существующий неподходящий tag не перемещайте — выберите новую
release version.

Повторный `make release-plan ...` должен показать `tag_state=prepared`,
`status=ready` и `next_action=build-prepared-source`.

Собрать image строго из подготовленного tag OID:

```shell
make build-production \
  DOCKER_IMAGE_PREFIX=registry.example/namespace/geo-registry \
  RELEASE_VERSION="${RELEASE_VERSION}" \
  DOCKER_PLATFORM="${RELEASE_PLATFORM}"
```

Команда печатает `APP_IMAGE_DIGEST`. Freeze проверяет этот exact image и
атомарно записывает ignored artifact identity:

```shell
make freeze-release \
  DOCKER_IMAGE_PREFIX=registry.example/namespace/geo-registry \
  RELEASE_VERSION="${RELEASE_VERSION}" \
  APP_IMAGE_DIGEST=sha256:<64-hex-digest> \
  DOCKER_PLATFORM="${RELEASE_PLATFORM}"
```

После freeze tracked tree и Git refs обязаны остаться неизменными:

```shell
git status --short
test -f "docker/data/release/${RELEASE_VERSION}/release-artifact.env"
```

`RELEASE_SOURCE_OID` в artifact identity, image OCI revision и peeled tag OID
обязаны совпадать. `RELEASE_CONFIG_REVISION` связывает artifact с tracked
Compose и source identity. Расхождение останавливает reuse/publication; tooling
не обновляет tag и не создаёт post-build release commit.

Push branch, tag и image являются отдельными явно подтверждаемыми действиями.
Для connected delivery после registry login:

```shell
make release-publish DOCKER_PLATFORM="${RELEASE_PLATFORM}"
git push origin main
git push origin "${RELEASE_VERSION}"
```

`release-publish` сначала проверяет local exact image, выполняет `docker push`,
а затем независимо читает registry через Buildx и требует точного совпадения
remote platform digest. Только после этого атомарно создаётся ignored
`docker/data/release/<tag>/phase-manifest.txt` со статусом
`registry-published`, release/source OID, config revision, image identity,
actor и UTC verification time. Команда не публикует Git refs: `main` и tag
отправляются только после успешного registry gate.

Если push завершился, но remote digest не подтвердился, phase manifest не
создаётся и Git refs не публикуются. Повторите ту же команду после диагностики;
она обязана подтвердить тот же frozen digest, а не собирать новый image или
перемещать tag.

Phase manifest имеет накопительный `phase_manifest_format=2`. Build записывает
`prepared` и `built`, freeze добавляет exact artifact identity и config
checksum, connected publication — remote registry evidence. Если `built` либо
`registry-published` уже verified,
повторная команда сначала сверяет весь binding и фактический artifact. При
полном совпадении image переиспользуется; при расхождении команда завершается и
не выполняет неявный rebuild или повторный push.

`phase-manifest.txt` использует закрытую schema и обновляется через
same-directory temporary file с atomic rename. Duplicate, неизвестный или
некорректно записанный key, а также symbolic-link target останавливают reuse
fail-closed. Не исправляйте и не удаляйте manifest вручную: сохраните его как
диагностику и следуйте
[процедуре troubleshooting](troubleshooting.md#state-manifest-отклонён-до-операции).

Build, freeze, publication и offline packaging используют один ignored
output lock на пару release/platform. Параллельная операция завершается до
изменения artifacts и показывает metadata владельца. Kernel lock снимается при
завершении процесса, включая аварийное; lock-файл остаётся только как
диагностическое evidence и не блокирует следующий запуск сам по себе.

Read-only retention preview:

```shell
make release-candidates
make release-candidates RELEASE_CANDIDATE_TTL_DAYS=14
```

Команда показывает состояние, protection, TTL и активный lock. Current release,
существующие Git tags и actively locked directories всегда защищены. Preview
не удаляет artifacts; cleanup остаётся отдельной явно подтверждаемой операцией.

Для offline delivery с optional backup-data/source-data вместо обязательного
registry push собирается
transport archive по [offline release](offline-release.md).

## Source Release И Production Release

GitHub tag содержит исходники и документацию, но не содержит Docker image,
PostgreSQL/Nominatim dumps, OpenSearch index, GAR XML или secrets.

Deployable production release требует prepared application tag, соответствующий
ему `release-artifact.env` с exact digest, data backup/restore gate и, если
сервер изолирован, checksummed offline transport archive. Tracked
`docker/compose/prod/release.env` доказывает source intent, но сам по себе не
является artifact evidence. Connected gate проверяет registry digest, а
offline gate связывает tag и artifact identity с SHA-256 archive.
Detached OpenSSH signature checksum sidecar дополнительно связывает transport с
утверждённым publisher key, если target заранее provisioned отдельным
`allowed_signers`; без этого assurance остаётся `integrity-only`.
Сборка transport описана в
[offline release](offline-release.md), а новый target — в
[сквозном руководстве развёртывания](release-deploy.md). Нельзя записывать
случайный digest только ради tag и нельзя перепривязывать уже опубликованный
tag к более позднему release-коммиту.
