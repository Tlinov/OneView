# Владелец: зелёная база

## Владелец

Вердиктом исходного кода владеет canonical команда `make verify`. Она собирает результаты существующих форматных, нативных и release-проверок, но не забирает у них смысл. Принятыми window/scale/viewport владеет AppKit-геометрия и `ViewerPresentationGeometryController`; фактическими text camera и renderer receipts — `TextDocumentViewportController`; фоновым процессом нативных тестов — `NativeTestApplication`.

На точке создания документа commit `1b64c7e…` ещё красный в CI run [33164431036](https://github.com/AmirTlinov/OneView/actions/runs/33164431036). Незакоммиченная true-scale работа остаётся рабочей гипотезой до чистого SHA и полного gate.

## Механизм

Тест сравнивает не просьбу с просьбой, а принятую системой физическую правду с наблюдаемым результатом. Масштаб берётся из accepted scale receipt, камера — из фактически clamped camera receipt, окно и SVG canvas — из принятого AppKit viewport и backing scale. Допуск остаётся не больше одного физического пикселя. Fixed fixture, лишний zoom intent или requested `scrollTop` не подменяют принятый результат.

Terminal-отказ завершает транзакцию: после двух законных отклонений intent возвращается к последнему принятому scale той же revision, если пользователь уже не создал более новое намерение. Сохранённые scaler closures ссылаются на окно слабо; invalidation оставляет inert capability, поэтому закрытый surface может освободить `NSWindow` и `WKWebView`.

## Действия

1. Владелец текущей WIP превращает её в цельный clean commit либо удаляет; карта не смешивает её с документацией.
2. Узко прогоняются application text launch, SVG window/viewport, text camera staging, scale boundary, viewport coverage/geometry/transaction, true-scale и deallocation cases.
3. Если изменились renderer source или generated artifacts, выполняются детерминированная сборка и byte-parity проверка; source и результат входят вместе.
4. На том же чистом SHA выполняется полный `make verify`, затем GitHub CI. Красный первый запуск нельзя лечить повторным запуском без найденной причины.

## Приёмка

- Три текущих красных suite становятся зелёными в изолированном процессе и внутри одного полного `make verify`.
- GitHub CI зелёный на том же exact SHA; в документ вносится ссылка на run.
- Исторические failure cases проходят без `sleep`, расширения tolerance и ослабления проверяемого содержания.
- Four-run последовательность ключевого text window/zoom court зелёная, а закрытие surface освобождает окно и WebView.
- Renderer rebuild, когда он нужен, даёт byte parity и `sourceDirty=false`.

## Защищаемые от регрессий свойства

- Масштаб насыщается на читаемом минимуме, а обратный zoom отвечает сразу.
- Full screen оставляет native frame владельцу AppKit.
- Round-trip сохраняет anchor/camera в пределах одного физического пикселя.
- Root, surface и viewport полностью покрывают принятую область; SVG сохраняет quadrants, aspect и revision.
- Remembered camera возвращает фактически принятый clamped scroll, а не невыполнимую команду.
- Тесты не выводят окна на передний план и не ухудшают обычную работу за компьютером.
- Замена A на B остаётся атомарной, а следующий ввод работает после любого terminal-отказа.
