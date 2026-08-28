# Владелец: условные эксперименты

## Владелец

У экспериментов нет общего «владельца техдолга». Каждый вопрос остаётся у механизма, который создаёт возможное следствие. `TextDocumentViewportController` владеет viewport callbacks и polling; text presentation lifecycle — finalize; `TextDocumentWebView` — background composition; native test runner — стоимость изоляции; package boundary — import/build связи; OSLog owner — диагностика.

## Механизм

Эксперимент начинается с одного вопроса и двух различимых исходов. GREEN означает, что текущий механизм укладывается в контракт, поэтому новый слой не создаётся. RED показывает точный отказ или превышенный budget; тогда появляется самое малое исправление у существующего владельца и тот же court доказывает следствие.

| Вопрос | Владелец | Различающий опыт | Механизм только при RED |
|---|---|---|---|
| Может ли held WebKit callback повредить следующую viewport-транзакцию? | `TextDocumentViewportController` | удержать callback до и после native mutation; проверить bounded exit, rollback и следующий zoom | общий terminal budget: forward deadline, зарезервированный recovery slice, отдельный bounded rollback, revision-guard late callback |
| Удерживает ли failed finalize предыдущий `EditorState`? | text presentation lifecycle | удержать finalize после commit B и проверить освобождение previous state | observable idempotent cleanup, максимум одна новая попытка с новым deadline |
| Можно ли убрать KVC `drawsBackground` без изменения вида? | `TextDocumentWebView` | public API на min/current OS для light, dark и material text/SVG | заменить KVC только при visual parity; иначе оставить trigger на смену OS/SDK |
| Тратят ли 119 попыток каждые 16 ms заметные CPU/energy? | viewport measurement lifecycle | фиксированный failure workload: attempts, CPU, idle wakeups, time to recovery | observer/event completion плюс один watchdog, если budget нарушен |
| Окупается ли цена отдельного процесса для каждой native suite? | native test runner | process startup, wall time, CPU-minutes, first-run failure и rerun rate | direct `.xctest` или sharding только с тем же isolation verdict и измеренным выигрышем |
| Нужен ли новый Swift target? | package boundary owner | найти реальное вредное import-ребро, отдельного consumer или измеримую build цену | извлечь ровно один seam и удалить заменённое ребро |
| Нужен ли diagnostics bundle? | существующий OSLog owner | назвать support case и человека, которому локального лога не хватило | минимальный export для этого читателя и зафиксированного набора полей |

Числа `119 × 16 ms` и 13-минутный CI — baselines frozen-аудита, а не вечные свойства ветки. Перед выводом опыт повторно измеряет их на своём clean SHA.

## Действия

1. Перед запуском записать workload, baseline, защищаемое свойство, RED threshold и правило остановки.
2. Удерживать continuations управляемо; временные `sleep` и случайные rerun не служат доказательством.
3. Менять один фактор, сохранять host/toolchain/profile и сравнивать физические метрики владельца.
4. При GREEN закрывать гипотезу в этом документе без нового механизма. При RED создавать отдельный малый срез, оставляя прежний gate side-by-side до доказанной замены.
5. Вносить эксперимент в критический путь только после воспроизведённого пользовательского отказа, превышенного budget или изменения заявленной OS/threat boundary.

## Приёмка

У каждого опыта остаётся receipt с exact SHA, host/toolchain, workload, входами, измерениями и исходом GREEN или RED. RED воспроизводится до исправления и становится GREEN после него без rerun-зависимости. Замена старого механизма принимается лишь тогда, когда сохраняет тот же failure set, OS/engine/profile boundary, диагностическую точность и не ухудшает canonical feedback.

Для performance-утверждения фиксируются wall time, CPU-minutes, physical bytes или wakeups, а также parity результата. Reduced smoke служит быстрым preflight, а полный gate остаётся verdict до side-by-side доказательства равной силы.

## Защищаемые от регрессий свойства

- Текущий успешный путь остаётся простым, пока измерение не показало цену.
- Timeout всегда заканчивается bounded состоянием и рабочим следующим действием.
- Очистка не освобождает active state и не удерживает retired state.
- Визуальный вид text/SVG сохраняется на поддерживаемой OS при замене WebKit API.
- Ускорение CI не теряет process isolation, historical fault detection и диагностическую точность.
- Новый target запрещает доказанное вредное ребро; diagnostics имеет реального читателя.
- GREEN-результат удаляет вопрос из очереди вместо создания вечного precautionary слоя.
