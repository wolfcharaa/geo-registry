# Trust Anchor Для Offline Release

Этот runbook подготавливает доверие к offline release до подключения release
media. Он не создаёт signing key, не переносит private key на target и не
устанавливает доверие из проверяемой им флешки. Результат — deployment user
может доказать, что локальные release и media trust files содержат ровно два
раздельных набора public keys для двух principals.

## Граница Доверия

OpenSSH signature подтверждает издателя только после независимого получения
для каждой роли трёх значений:

1. principal: `geo-registry-release` либо `geo-registry-media`;
2. SHA-256 fingerprint каждого разрешённого public key;
3. root-owned `allowed_signers`, связывающего principal с этими ключами.

Источник этих значений должен отличаться от release media: configuration
management, заранее подготовленный base image, административная консоль либо
отдельный контролируемый носитель. Если public key, fingerprint и release
получены только с одной непроверенной флешки, publisher authentication ещё не
создана — checksum доказывает лишь внутреннюю целостность этого набора.

Repository не выбирает владельца организационного ключа и не хранит private
key. Ответственные за release и target должны заранее утвердить custody,
резервное восстановление, срок ротации и процедуру отзыва.

## Текущий Формат

Project contract намеренно уже общего формата OpenSSH `allowed_signers` и
использует разные файлы:

```text
# /etc/geo-registry/offline-release-allowed-signers
geo-registry-release ssh-ed25519 AAAAC3... current-release-key

# /etc/geo-registry/offline-media-allowed-signers
geo-registry-media ssh-ed25519 AAAAC3... current-media-key
```

Разрешены:

- один exact principal без wildcard или списка в каждом файле;
- только `ssh-ed25519`;
- один активный key либо два key во время ротации;
- optional comment после key;
- непересекающиеся release/media fingerprint sets.

Options, certificate authorities, другие algorithms и третий key отклоняются.
Release file авторизует только outer checksum verification с namespace
`geo-registry-offline-release`; media file — только `media-manifest.txt` с
namespace `geo-registry-offline-media`. Assembler отклоняет одинаковые paths
или principals для этих ролей, а trust doctor отклоняет пересечение keys.

## 1. На Producer Зафиксировать Public Identity

Два private keys создаются и хранятся вне Git checkout. Из их public частей
release administrator получает fingerprints:

```shell
ssh-keygen -l -E sha256 \
  -f /srv/release-keys/geo-registry-release-ed25519.pub
ssh-keygen -l -E sha256 \
  -f /srv/release-keys/geo-registry-media-ed25519.pub
```

В change record или approved inventory фиксируются principal, полный результат
`SHA256:...`, algorithm и владелец ключа. Сам `.pub` не является secret, но его
доставка должна сохранять целостность. Private key не копируется на target,
release media или backup приложения.

## 2. На Target Provision Trust До Release Media

Host administrator через независимый канал создаёт:

```text
/etc/geo-registry/
/etc/geo-registry/offline-release-allowed-signers
/etc/geo-registry/offline-media-allowed-signers
/usr/local/libexec/geo-registry-offline-trust-doctor
```

Оба `allowed_signers` и их directory принадлежат `root:root`, не доступны на
запись group/others и читаются deployment user. Рекомендуемый baseline:
directory `0755`, files `0644`. Doctor устанавливается из reviewed project
source тем же доверенным provisioning mechanism, принадлежит root и не должен
изменяться deployment user. Не копируйте doctor или `allowed_signers` с
release media, которое ещё только предстоит проверить.

Само provisioning является административной mutation и не выполняется
release scripts. После него переключитесь на deployment user без `sudo`.

## 3. Доказать Exact Trust Set

Получите оба approved fingerprint не с release media и выполните doctor для
каждой роли до первой проверки media manifest или outer checksum signature:

```shell
export OFFLINE_RELEASE_FINGERPRINTS='SHA256:<replace-with-approved-release-fingerprint>'
export OFFLINE_MEDIA_FINGERPRINTS='SHA256:<replace-with-approved-media-fingerprint>'

export OFFLINE_ALLOWED_SIGNERS_PATH=/etc/geo-registry/offline-release-allowed-signers
export OFFLINE_SIGNER_IDENTITY=geo-registry-release
export OFFLINE_EXPECTED_SIGNER_FINGERPRINTS="${OFFLINE_RELEASE_FINGERPRINTS}"
export OFFLINE_FORBIDDEN_SIGNER_FINGERPRINTS="${OFFLINE_MEDIA_FINGERPRINTS}"
/usr/local/libexec/geo-registry-offline-trust-doctor

export OFFLINE_ALLOWED_SIGNERS_PATH=/etc/geo-registry/offline-media-allowed-signers
export OFFLINE_SIGNER_IDENTITY=geo-registry-media
export OFFLINE_EXPECTED_SIGNER_FINGERPRINTS="${OFFLINE_MEDIA_FINGERPRINTS}"
export OFFLINE_FORBIDDEN_SIGNER_FINGERPRINTS="${OFFLINE_RELEASE_FINGERPRINTS}"
/usr/local/libexec/geo-registry-offline-trust-doctor
```

В уже доверенном repository checkout доступен эквивалент:

```shell
make offline-trust-doctor
```

Для обычного production target ожидаемый owner UID — `0`. Переопределение
`OFFLINE_TRUST_EXPECTED_OWNER_UID` предназначено только для явно утверждённой
host policy. Success output содержит `status=ready`, exact principal,
отсортированный fingerprint set, owner UID и `external_mutations=none`.

Doctor fail-closed проверяет:

- canonical absolute path без symlink components;
- regular readable file и direct parent directory с ожидаемым owner UID;
- отсутствие group/world write и записи от deployment user;
- один или два exact `ssh-ed25519` key для выбранного principal;
- exact equality с независимо утверждённым fingerprint set;
- отсутствие keys из другого trust domain.

`status=ready` не проверяет custody private key и не доказывает, что approved
fingerprint был получен по правильному каналу. Эти evidence принадлежат change
record/configuration management.

## 4. Проверить Release И Media

Только после двух результатов `status=ready` используйте role-specific пары:

- `OFFLINE_MEDIA_ALLOWED_SIGNERS_PATH` и `OFFLINE_MEDIA_SIGNER_IDENTITY` для
  `media-manifest.txt.sig` с namespace `geo-registry-offline-media`;
- `OFFLINE_RELEASE_ALLOWED_SIGNERS_PATH` и
  `OFFLINE_RELEASE_SIGNER_IDENTITY` для outer `.sha256.sig` с namespace
  `geo-registry-offline-release`.

Дальнейший порядок signature, tooling checksum, chunk assembly и outer archive
описан в [offline release](offline-release.md#подготовка-физического-носителя).
Trust doctor не читает release media и не заменяет эти проверки.

## Ротация И Отзыв

Плановая ротация выполняется как overlap независимо внутри одной роли:

1. новый key и fingerprint утверждаются независимым change record;
2. target получает две строки одного role principal, а doctor — точный набор
   `SHA256:old,SHA256:new` в любом порядке и fingerprint set другой роли как
   `OFFLINE_FORBIDDEN_SIGNER_FINGERPRINTS`;
3. producer переключает новые signatures на новый private key;
4. после проверки нового release и окончания утверждённого recovery window
   старый key удаляется одновременно из файла и expected set;
5. doctor снова должен вернуть один exact key и `status=ready`.

При компрометации key overlap не используется: fingerprint удаляется из trust
set, target повторно проходит doctor, а artifacts, подписанные только
отозванным key, больше не устанавливаются. Решение о повторной подписи retained
releases и recovery artifacts принимает владелец release policy; tooling не
делает это автоматически.

## Stop Conditions

Не подключайте release media к executable workflow, если:

- approved fingerprint доступен только на этой media;
- файл или directory writable deployment user, group либо others;
- owner, principal, algorithm или fingerprint set не совпадает;
- в trust set появился неизвестный дополнительный key;
- release и media используют один path, principal или хотя бы один общий key;
- неизвестен владелец private key или процедура его отзыва.

Исправление — повторное provisioning через независимый административный канал,
а не ослабление doctor или запуск `ssh-keygen -Y verify` с ключом из release.
