# Владелец: безопасность

## Владелец

`SVGPreparedSourceLoader`, `EmbeddedDocumentResourceRoot`, `SVGResourceSchemeHandler` и `SVGPresentationController` вместе владеют границей недоверенного SVG: какие bytes приняты, какие локальные ресурсы доступны и что WebKit может сделать. Release workflow и `production-release` владеют моментом доступа к signing material. Продуктовый владелец принимает две явные границы первого публичного выпуска: Developer ID distribution остаётся без App Sandbox, а authored SVG JavaScript сохраняется при зелёном heavy-script recovery court.

## Механизм

Source admission фиксирует bytes и hash, открывает локальный файл через `openat`/`O_NOFOLLOW`, принимает только regular non-executable resource и выдаёт его через собственный scheme/origin. WebKit использует non-persistent store; network и top-level navigation ограничены. Recovery повторно использует те же принятые bytes, поэтому отказ не превращается в незаметную загрузку другого источника.

Unsandboxed Developer ID сохраняет существующие sibling navigation, Finder/open и drag-and-drop journeys. Это ограниченная модель угроз, а не обещание отсутствия уязвимостей. JavaScript сохраняет интерактивные authored SVG, пока isolation и bounded recovery доказаны. App Sandbox или отключение JavaScript становятся изменением продукта и требуют compatibility court до включения.

Для solo release обычный push/tag не открывает keys, а владелец вручную подтверждает exact green SHA. Компрометация GitHub owner session находится вне этой границы. Когда появляется второй writer/bot, несколько сред, значимая installed base или требование защищаться от owner-session compromise, approval и credentials переходят в независимый trust domain.

## Действия

1. Записать accepted unsandboxed/parser risk в release manifest/runbook вместе с triggers пересмотра.
2. Добавить heavy/infinite-script responsiveness и recovery case к существующему family/packaged journey: тот же source hash, bounded отказ, рабочая следующая презентация.
3. Сохранить network/top-navigation/resource-isolation assertions и проверить их внутри подписанного приложения.
4. Проверить публичный `WKWebView.underPageBackgroundColor` путь на минимальной поддерживаемой macOS и новой SDK. Удалить KVC `drawsBackground` только при визуальном паритете light, dark и material.
5. Перед Sandbox, отключением authored JS или переносом trust domain пройти отдельный compatibility/migration court, который сохраняет текущий пользовательский путь.

## Приёмка

- Packaged app открывает representative SVG с локальными sibling resources и интерактивным script без новых prompts.
- Попытки network и top-level escape остаются заблокированными; resource root не допускает symlink race, executable или выход за принятый root.
- Heavy/infinite script получает bounded recovery; после него открывается следующий файл, а recovery использует исходные принятые bytes/hash.
- Обычный push/tag не получает release values. Manual promotion связан с exact green `origin/main` SHA.
- Public WebKit background API принимается только при визуальном паритете; иначе KVC остаётся временным OS/SDK compatibility risk с явным trigger.

## Защищаемые от регрессий свойства

- Sibling navigation, Finder/open, drag-and-drop и authored SVG interaction продолжают работать.
- Недоверенный документ не получает произвольный network, top-level navigation или доступ за пределы admitted resource root.
- Recovery остаётся ограниченным по времени и не меняет source identity.
- Hardening не добавляет человеку лишний обязательный prompt или click без новой доказанной границы.
- Signing keys доступны только privileged release jobs выбранного trust contract.
- Изменение threat model приводит к новой проверяемой границе, а не к переименованию старой в «безопасную».
