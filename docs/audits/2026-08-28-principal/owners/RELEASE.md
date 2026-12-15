# Владелец: выпуск

## Владелец

`Resources/ReleaseManifest.json` владеет идентичностью выпуска и predecessor. `.github/workflows/release.yml` владеет promotion control plane. Скрипты сборки, подписи, проверки и публикации владеют превращением exact source SHA в exact ZIP и публичные receipts. GitHub Environment `production-release` владеет доступом privileged jobs к восьми release inputs.

Source-механизм D1 реализован на `d636a6c…`, а exact application source `8035c41…` прошёл clean local dry run и полный release-evidence court. Платный лимит GitHub Actions снова допускает узкое доказательное окно, но проект ещё не готов к выпуску: в `production-release` находятся только два Sparkle inputs из восьми, шесть остальных ещё не переданы, а четыре старые repo-level copies ещё существуют. Поэтому пока нет принятого privileged rehearsal, подписанного и нотарифицированного bootstrap или настоящего bootstrap → stable update receipt.

## Механизм

Promotion запускается вручную только с `main` и принимает один `PROMOTION_SHA`, равный `origin/main`. Обычные push и tag проверяют код, но не открывают signing keys. Каждый `uses:` в `release.yml`, включая непривилегированный gate, закреплён полным commit SHA. Signing job заново строит приложение из promotion SHA и доказывает source receipt, Team ID, Hardened Runtime, подпись и notarization.

Обычный CI отделяет ручной source proof от ручного release evidence. Release lane один добавляет Thread Sanitizer и XLarge `release-verify`; параллельный source gate не покупается, потому что `release-verify` уже включает полный `make verify`. `.github/workflows/release.yml` остаётся единственным promotion control plane и единственным путём к `production-release`.

Все восемь inputs — P12/password, notary p8/key ID/issuer ID, Sparkle private/public key и release-repository token — атомарно переезжают в `production-release`; repo-level copies удаляются до первого privileged rehearsal. Fine-grained token видит только repository публикации. Offline recovery copy ключей остаётся вне GitHub.

Tracked renderer проходит отдельный provenance court только в canonical macOS CI и release candidate: `npm ci` пересобирает runtime из reviewed source, существующий verifier проверяет metadata/checksums, а `git diff HEAD` вместе с untracked-artifact check требует точного byte parity. Обычный локальный `make verify` сохраняет быстрый verify-only путь.

Иконка приложения строится из единственного tracked `Resources/AppIcon.svg` прямо внутри staging bundle. Verifier повторяет это преобразование на том же release host и сравнивает exact ICNS bytes; упаковка больше не переписывает source tree и не маскирует `sourceDirty` различиями системного SVG rasterizer.

Release evidence packaging связывает существующие family receipts, а смысл измерений остаётся у их Swift/trace validators. Manifest schema 2 требует для каждой семьи минимальные `version`, `family`, `passed`, `sourceCommit`, receipt hash, corpus hash и budget hash. Пакет содержит точные budget и trace corpus bytes, а fidelity input сохраняет маленькое самостоятельное дерево: corpus, пять названных им fixtures, generator source и license receipt. И при сборе, и перед signing packaging сверяет каждый input с source SHA и повторно запускает family validators только на packaged bytes.

Bootstrap становится монотонной последовательностью `v0.9.0-bootstrap.N`: неудачный N остаётся неизменным свидетельством, а исправление получает N+1, новый build, SHA и bytes. Stable manifest указывает один точный проверенный predecessor через role, version, build, tag и `archiveSHA256`.

Текущая ZIP update-chain зависит от Sparkle private key и `SUVerifyUpdateBeforeExtraction=true`. До bootstrap восстановленная offline-копия должна реально подписать тестовый ZIP. Потеря ключа разрывает эту цепь; альтернативный переход на signed DMG требует отдельного заранее доказанного migration path.

## Полученные свидетельства

На clean detached worktree exact `8035c41eded91fb941e452b9e81657529b7311e3` команда `make release-dry-run` прошла за 228,32 секунды. Она построила bootstrap predecessor `v0.9.0-bootstrap.1`, повторно проверила распакованный архив и сохранила `sourceDirty=false`; SHA-256 ZIP равен `e9da597ba875f2763e11d240a3aa7161e9fd8dfb225d522d8ad52201c964ed72`, SHA-256 полного лога — `bd0c468af0156901dfd47fdcd5bcd371bb2ead7284fe525f260a37b6b0d881ff`.

На том же exact SHA команда `make release-verify` прошла за 614,56 секунды. Она заново собрала tracked renderer с exact byte parity, выполнила полный canonical gate, проверила raster, diagram, text, native, parity, fidelity и physical presentation trace, затем повторно приняла packaged receipts их собственными validators. Все семь verdicts имеют `passed=true` и `sourceCommit=8035c41…`; SHA-256 manifest schema 2 равен `d63076928887b0f3b257a0b8495936cdf69c4fc03c46ae684559a4d76a08d580`, SHA-256 полного лога — `8c985c42048bc96577e9cebe7086c461d7eda662b57de0f5d03ea7caf068baa9`. Trace увидел 20 commits, 0 hitches, 0 potential hangs и 0,0% p95 CPU у paused SVG и video.

После явного подтверждения владельца macOS Keychain активный Sparkle key OneView подписал тот же dry-run ZIP. `sign_update` 2.9.6 принял подпись точного архива и отверг копию с одним изменённым битом; SHA-256 выведенной base64 signature string равен `5e446b4041d009514efc89f141f196e732f2961fcbb2d70c6f4a3b07535a56ec`, SHA-256 public-key output — `66c030a6a794a9d97764a31f946beb908dae414ac030daeca82ca41d8eb47c75`. Этот court доказывает работоспособность активного Keychain key, но ещё не восстановление offline recovery copy.

Отдельный clean worktree exact `d8e76a347b8ecfefa15d1d196a5ea32640b91f7b` собрал distribution app и подписал приложение вместе со всеми компонентами Sparkle существующим `Developer ID Application: FINLEY KIWM Q (M94V58FCVP)`. Строгая проверка получила Team ID `M94V58FCVP`, Hardened Runtime, secure timestamp, CDHash `3c2b1cb62bcd3fb1cf21430e8d321579420d2bc0`, `sourceDirty=false` и тот же public-key hash. `stapler validate` вернул exit 65, потому что ticket ещё отсутствует. Локальный Gatekeeper отключён и поэтому принимает app с явным `source=Unnotarized Developer ID`; это окружение не может подменять notarization receipt.

Полученные свидетельства принимают локальную причинную цепь «исходник → сборка → измерения → упакованные receipts → Sparkle-подпись точных байтов → Developer ID signature». Они ещё не принимают цепь «Environment → notarization → публикация → установленное обновление»: платный лимит больше не является первым blocker, но шесть Environment inputs отсутствуют, а offline recovery copy, notary credentials и узкий token репозитория выпусков ещё не получили физические receipts. Эти входы остаются действиями D2, а не данными, которые можно безопасно угадать или обойти.

## Действия

### D1 — control plane

1. Перевести workflow на manual dispatch `main`, exact `PROMOTION_SHA`, resumable draft identity и один concurrency lock `production-release`.
2. Pin-ить все actions полными SHA и разрешить `bootstrap.N` с точным stable predecessor.
3. Перенести восемь inputs в branch-restricted Environment и удалить repo-level copies.
4. Пройти renderer rebuild, malformed-receipt/family-verdict courts и canonical gate exact SHA.

### D2 — bootstrap

1. Проверить восстановление Sparkle private key подписью и верификацией тестового ZIP.
2. Собрать, подписать и нотарифицировать очередной bootstrap N из green D1 SHA; держать GitHub release draft до чистой install/launch проверки.
3. После GREEN сделать bootstrap immutable, анонимно сверить публичный ZIP/hash/receipt и повторить launch.

### D3 — stable

1. Создать новый stable SHA только после bootstrap receipt; manifest pin-ит exact predecessor N.
2. Пройти полный gate, draft fresh install/launch, затем открыть явно публичную canary Pages-дверь и выполнить реальный Sparkle update из установленного bootstrap.
3. При RED восстановить предыдущий Pages commit и выдать новый version/build/tag/SHA. При GREEN сделать release immutable и сверить все публичные поверхности.

## Приёмка

- Обычный push/tag не обращается к Environment и не получает secrets.
- Dispatch принимает только `PROMOTION_SHA == origin/main`; scripts приходят из того же SHA.
- Clean rebuild exact SHA не меняет tracked renderer bytes и не создаёт untracked artifact; существующий verifier приложения сверяет `BuildReceipt.sourceCommit` с ожидаемым SHA и требует `sourceDirty=false`.
- Каждый packaged family verdict имеет `passed=true`, принадлежит source SHA и повторно принят своим validator до signing.
- Один ZIP SHA-256 совпадает на GitHub release, versioned Pages, update и latest.
- Bootstrap проходит clean install/launch без predecessor. Stable отдельно проходит clean install/launch и настоящий Sparkle update из manifest-declared bootstrap.
- Установленное приложение доказывает version, build, source receipt, Team ID, signature и code identity; ZIP отдельно доказывает hash.
- Fault bootstrap выпускается как N+1 без подмены N. Fault public canary откатывает Pages и не переиспользует exposed identity.

## Защищаемые от регрессий свойства

- Выпускаются ровно проверенные source и bytes, без скрытой пересборки из другой revision.
- Публичные tag, version, build, hash и artifacts после публикации не заменяются.
- Fresh install и update остаются двумя независимыми пользовательскими путями.
- Finder/open/drag-and-drop и число prompts/clicks не ухудшаются как побочный эффект выпуска.
- Приватный signing material не появляется в PR jobs, logs или artifacts.
- Recovery сохраняет историю неудачной попытки и путь к исправленному выпуску.
