# Владелец: зелёная база

## Владелец

Вердиктом исходного кода владеет canonical команда `make verify`. Она собирает результаты существующих форматных, нативных и release-проверок, но не забирает у них смысл. `scripts/verify-ci-workflow.py` владеет маршрутом событий к этому вердикту и к более дорогому release evidence. `make source-preflight` владеет только переносимой целостностью source-контрактов и маршрута; продуктовым вердиктом он не является. Принятыми window/scale/viewport владеет AppKit-геометрия и `ViewerPresentationGeometryController`; фактическими text camera и renderer receipts — `TextDocumentViewportController`; фоновым процессом нативных тестов — `NativeTestApplication`.

Зелёная база закреплена commit `d9303ce4c14951dfc49cb5e7958f3190e382f92e`. На нём true `1×` text rendering, reflow и общий window-scale plan стали принятым контрактом, локальный `make verify` прошёл целиком, а GitHub Actions run [33170225926](https://github.com/AmirTlinov/OneView/actions/runs/33170225926) завершился зелёным без повторного запуска.

## Механизм

Тест сравнивает не просьбу с просьбой, а принятую системой физическую правду с наблюдаемым результатом. Масштаб берётся из accepted scale receipt, камера — из фактически clamped camera receipt, окно и SVG canvas — из принятого AppKit viewport и backing scale. Допуск остаётся не больше одного физического пикселя. Fixed fixture, лишний zoom intent или requested `scrollTop` не подменяют принятый результат.

Terminal-отказ завершает транзакцию: после двух законных отклонений intent возвращается к последнему принятому scale той же revision, если пользователь уже не создал более новое намерение. Сохранённые scaler closures ссылаются на окно слабо; invalidation оставляет inert capability, поэтому закрытый surface может освободить `NSWindow` и `WKWebView`.

Обычный push рабочей ветки получает быстрый Linux preflight. Pull request, push в `main` и ручной source lane получают полный exact-SHA `make verify` на macOS. Ручной release lane один запускает Thread Sanitizer и `make release-verify` на фиксированном performance host; отдельный source gate в этом запуске не повторяется, потому что `release-verify` уже включает canonical verify.

## Действия

1. Владелец текущей WIP превращает её в цельный clean commit либо удаляет; карта не смешивает её с документацией.
2. В commit или court фиксируется один zoom-контракт: владелец нижней границы читаемости, правило window growth/reflow и сохраняемая reading position.
3. Узко прогоняются application text launch, SVG window/viewport, text camera staging, scale boundary, viewport coverage/geometry/transaction, true-scale и deallocation cases.
4. Если изменились renderer source или generated artifacts, выполняются детерминированная сборка и byte-parity проверка; source и результат входят вместе.
5. На том же чистом SHA локально выполняется полный `make verify`; затем pull request, `main` или ручной source lane получает тот же canonical GitHub verdict. Красный первый запуск нельзя лечить повторным запуском без найденной причины.

## Приёмка

- Три текущих красных suite становятся зелёными в изолированном процессе и внутри одного полного `make verify`.
- GitHub canonical source gate зелёный на том же exact SHA; branch preflight принимается только как дешёвая проверка маршрута, а не как продуктовый verdict.
- Исторические failure cases проходят без `sleep`, расширения tolerance и ослабления проверяемого содержания.
- Four-run последовательность ключевого text window/zoom court зелёная, а закрытие surface освобождает окно и WebView.
- Renderer rebuild, когда он нужен, даёт byte parity и `sourceDirty=false`.

## Полученные свидетельства

Три исходно красных владельца — application text launch, SVG window/viewport и text camera staging — зелёные внутри канонического gate. Four-run text window/zoom court, physical-geometry assertions, strict concurrency, release tooling, signed development bundle и English/Russian runtime journey прошли на одном clean SHA. Эта точка теперь служит входом для FileTruth, а не рабочей гипотезой.

## Защищаемые от регрессий свойства

- Текст остаётся читаемым на нижней границе выбранного контракта, а обратный zoom отвечает сразу.
- Full screen оставляет native frame владельцу AppKit.
- Выбранная reading position — anchor либо top-left после reflow — названа прямо и возвращается по accepted receipt; физически сравнимая геометрия точна до одного пикселя.
- Root, surface и viewport полностью покрывают принятую область; SVG сохраняет quadrants, aspect и revision.
- Remembered camera возвращает фактически принятый clamped scroll, а не невыполнимую команду.
- Тесты не выводят окна на передний план и не ухудшают обычную работу за компьютером.
- Замена A на B остаётся атомарной, а следующий ввод работает после любого terminal-отказа.
- Экономия branch push не ослабляет canonical проверку pull request и `main`; XLarge runner запускается только явным release lane.
