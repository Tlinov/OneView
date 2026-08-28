# Владелец: безопасность

## Владелец

`SVGPreparedSourceLoader`, `EmbeddedDocumentResourceRoot`, `SVGResourceSchemeHandler` и `SVGPresentationController` вместе владеют границей недоверенного SVG: какие bytes приняты, какие локальные ресурсы доступны и что WebKit может сделать. Release workflow и `production-release` владеют моментом доступа к signing material. Продуктовый владелец принимает две явные границы первого публичного выпуска: Developer ID distribution остаётся без App Sandbox, а authored SVG JavaScript сохраняется при зелёном heavy-script recovery court.

## Механизм

Source admission фиксирует bytes и hash, открывает локальный файл через `openat`/`O_NOFOLLOW`, принимает только regular non-executable resource и выдаёт его через собственный scheme/origin. WebKit использует non-persistent store; network и top-level navigation ограничены. Recovery повторно использует те же принятые bytes, поэтому отказ не превращается в незаметную загрузку другого источника.

Unsandboxed Developer ID сохраняет существующие sibling navigation, Finder/open и drag-and-drop journeys. Это ограниченная модель угроз, а не обещание отсутствия уязвимостей. JavaScript сохраняет интерактивные authored SVG, пока isolation и bounded recovery доказаны. App Sandbox или отключение JavaScript становятся изменением продукта и требуют compatibility court до включения.

`Resources/ReleaseManifest.json` хранит выбранную границу как `svgSecurityContract`. `validate_svg_security_contract` принимает только её точные значения и пять явных причин пересмотра; отрицательные self-tests доказывают, что другая граница не пройдёт сборку молча. Installed-app receipt schema 4 сначала загружает CORS-readable ответ с живого loopback-сервера в контрольном WebKit, затем наблюдает sibling CSS, authored script и click через настоящий `ViewerModel` и требует, чтобы тот же адрес был заблокирован в SVG при сохранённом `oneview-svg:` top-level origin. Этот путь повторяется на английском и русском запусках.

Source-механизм release trust boundary реализован на `d636a6c…`: promotion запускается только вручную, принимает exact `origin/main` SHA, закрепляет actions полными commit SHA и открывает release values только jobs из `production-release`. Обычный push или tag privileged jobs не запускает. Физическая граница пока не принята: в Environment находятся только два Sparkle inputs из восьми, шесть остальных ещё не переданы, четыре старые repo-level copies ещё существуют, а GitHub Actions budget останавливает exact-SHA cloud court до начала steps. Граница станет зелёной после атомарного переноса всех восьми inputs, удаления старых copies и успешного privileged rehearsal на exact green `main`. Когда появляется второй writer/bot, несколько сред, значимая installed base или требование защищаться от owner-session compromise, approval и credentials переходят в независимый trust domain.

## Действия

1. Валидировать `svgSecurityContract` при каждой сборке приложения и отвергать незаписанное изменение границы.
2. Запускать `SVGSourceRecoveryIntegrationTests` и `SVGUnresponsiveScriptIntegrationTests` разными процессами: первый доказывает повторную загрузку принятых bytes/hash после изменения пути, второй — bounded retirement и рабочий следующий SVG после бесконечного script.
3. Проверять network, top-level navigation, sibling resource и authored interaction внутри упакованного приложения через schema 4 receipt.
4. Сохранять `drawsBackground` KVC, пока физический light/dark snapshot court видит прозрачный пиксель только с ним. Смена минимальной macOS или WebKit SDK запускает повторный court.
5. Перед Sandbox, отключением authored JS или переносом trust domain пройти отдельный compatibility/migration court, который сохраняет текущий пользовательский путь.

## Приёмка

- Packaged app открывает representative SVG с локальными sibling resources и интерактивным script без новых prompts.
- Попытки network и top-level escape остаются заблокированными; resource root не допускает symlink race, executable или выход за принятый root.
- Heavy/infinite script получает bounded recovery; после него открывается следующий файл, а recovery использует исходные принятые bytes/hash.
- Обычный push/tag не получает release values. Manual promotion связан с exact green `origin/main` SHA.
- Public WebKit background API принимается только при визуальном паритете; иначе KVC остаётся временным OS/SDK compatibility risk с явным trigger.

И macOS 26 CI, и текущая macOS 27 beta падают внутри системного `objc_release`, если test harness освобождает `WKWebView`, чей WebContent ещё исполняет намеренно бесконечный script. Изолированный court поэтому скрывает и удерживает только своё hostile test window до выхода отдельного suite-процесса. Продукт продолжает обычный bounded `invalidate`; удержание принадлежит только физическому court и сохраняет его способность проверить следующий SVG.

## Защищаемые от регрессий свойства

- Sibling navigation, Finder/open, drag-and-drop и authored SVG interaction продолжают работать.
- Недоверенный документ не получает произвольный network, top-level navigation или доступ за пределы admitted resource root.
- Recovery остаётся ограниченным по времени и не меняет source identity.
- Hardening не добавляет человеку лишний обязательный prompt или click без новой доказанной границы.
- Signing keys доступны только privileged release jobs выбранного trust contract.
- Изменение threat model приводит к новой проверяемой границе, а не к переименованию старой в «безопасную».
