# Владелец: файловая правда

## Владелец

`ViewerModel` владеет catalog, navigation intent, candidate lifecycle и последней принятой видимой презентацией. Один вычисляемый `visibleFileContext` переводит эту правду для menu, chrome, title, accessibility и file actions. `MediaFileActionController` исполняет побочный эффект файловой системы, но не решает, какой файл сейчас видит человек.

## Механизм

Пока новый surface ещё не принят mount receipt, человек видит `presentationHandoff.previousState`; после принятия видит `viewer.state`. Поэтому `visibleFileContext` вычисляется из previous state до receipt и из state после него. Это адаптер существующей правды, а не второе сохранённое состояние.

Контекст захватывает `ImageAsset.presentationSessionID`, `ViewerModel.browsingSessionID`, `sourceURL` и ordinal. Ordinal сначала ищется по session identity, затем по единственному standardized URL после folder refresh. Несколько совпадений делают destructive action недоступным. `selectedIndex` остаётся navigation intent и меняется только внутри `ViewerModel`.

Команда захватывает контекст при нажатии и после `await` продолжает работать с той же целью. После успешного rename/trash URL-memory и Open Recent получают `FileMutation` всегда, потому что файловая система уже изменилась. Текущий viewer меняется лишь тогда, когда target session всё ещё принадлежит той же browsing session либо однозначно найдена по исходному URL.

Rename A retarget-ит ту же session и active controller, сохраняя позицию чтения и pending B. После Trash A переход классифицирует B по уже существующим фактам: accepted B остаётся, known failed B становится `.failed`, отсутствие successor даёт `.empty`. Непринятый B сначала завершает barrier discard или снимает committed handoff, затем допускается не больше одного нового B₂.

## Действия

1. Ввести вычисляемый `visibleFileContext` и закрыть прямую внешнюю запись `selectedIndex` через `private(set)`.
2. Перевести на context menu validation, bottom bar, window title, root accessibility label и file-action adapter. Geometry и mount lifecycle продолжают читать state.
3. Провести единый outcome `moved(A,A2)` или `removed(A)` через memory, Recent, catalog, visible state и active controller без повторного side effect.
4. Добавить один parameterized `FileTruthCourt` с управляемыми continuations вместо ожиданий по времени.
5. Пройти court и полный canonical gate на одном clean SHA.

## Приёмка

`FileTruthCourt` содержит slow B, failed B, accepted B, Rename A, Trash A при B до commit, во время handoff, после accept и после failure, installed text B под cover A, folder refresh, переход в новую browsing session во время команды и filesystem failure. Каждый case одновременно читает имя, ordinal, title, accessibility, target URL и lifecycle result.

Court отдельно доказывает barrier discard, handoff removal, отсутствие late commit и переключение всей файловой правды только на принятом mount receipt. После move память и Recent знают A₂; после remove в них нет известного мёртвого A. При ошибке файловой системы модель, память и Recent не меняются.

## Полученные свидетельства

`FileTruthCourtTests` управляемыми continuations доказал slow, failed и accepted B, Rename A, Trash A до commit, во время handoff и после результата, folder refresh, новую browsing session и barrier retirement. `FileTruthInstalledTextCourtTests` поместил реальный B `EditorState` под точный cover A и доказал, что Rename всё ещё меняет A, сохраняет подготовленный B и затем принимает B без второго load. `MediaFileActionControllerTests` и `RecentDocumentsStoreTests` закрепили точную цель команды, filesystem-failure boundary и fan-out результата. Полный `make verify` дополнительно собирает эти courts вместе со strict concurrency, release tooling, подписанным приложением и English/Russian runtime journey.

## Защищаемые от регрессий свойства

- Команда действует на файл, который был виден в момент нажатия.
- В обычном content state имя, ordinal, window title, accessibility label и доступность menu говорят об одном URL. Hot-replacement error отдельно называет отклонённый B, пока title и поверхность продолжают принадлежать A.
- Медленный или повреждённый B не делает A неуправляемым и не получает команду раньше mount receipt.
- Rename сохраняет reading position, session identity, active controller и полезную подготовку B.
- Trash не публикует удалённый A и не допускает late resurrection.
- Успешный filesystem outcome не теряется, даже если пользователь уже открыл browsing session C; сама C при этом не загрязняется.
- Один вычисляемый адаптер сохраняет одного владельца правды; отдельный `fileActionAsset` или event bus не появляется.
