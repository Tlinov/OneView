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

## Квитанция GUI-130: held viewport callback и failed finalize

**Вердикт: RED → GREEN.** Входом был `d636a6c69d4eff6733c7c28f7148ec70b2b9a15a`, а принятым исправлением стал `e8ac024133c284c37825b8d1e26dcd6413008aec`. Опыт выполнен на arm64, macOS 27.0 (26A5421a), Xcode 27.0 (27A5237l), Swift 6.4. Управляемый `WebKitFrameProbe` удерживал точный prepare/commit callback и отдавал поздний receipt по команде теста; отдельный Bridge fault удерживал или отклонял finalize. Фиксированные задержки и оценка памяти WebKit в court не использовались.

На входном механизме held prepare не имел собственного конечного срока, held commit мог оставить уже изменённое native-окно без доказанного восстановления, а единственный failed finalize поглощался без новой попытки освобождения предыдущего `EditorState`. Это различимый отказ: следующий пользовательский zoom мог ждать старого callback, native frame и камера CodeMirror могли разойтись, а завершённая замена документа могла удерживать retired state.

`TextDocumentViewportController` теперь выдаёт запросу один forward deadline и один terminal deadline с заранее оставленным recovery slice. До native mutation отказ отклоняет непринятое намерение; после mutation более новая recovery revision возвращает точный исходный frame, viewport и камеру, а поздний callback старой revision остаётся инертным. Если такое восстановление доказать нельзя, surface получает один terminal `viewport_recovery_failed`. Window scaler слабо держит окно и WebView и при retirement становится инертным. Finalize одного уже установленного revision идемпотентен и получает ровно одну повторную попытку с новым cleanup deadline.

Узкие courts на принятом SHA прошли: `PresentationReadinessDeadlineTests` — 6/6, `TextDocumentViewportRetirementTests` — 9/9, `TextPresentationCommitFaultTests` — 7/7, `TextDocumentWindowZoomIntegrationTests` — 14/14. Повторные проверки fault/lifetime дали 27/27, а текущий window-zoom court прошёл ещё 28 повторов. Один ранний неканонический нагруженный прогон window-zoom показал расхождение 113 px; тот же case сразу прошёл изолированно, затем прошёл полный suite, 20 повторов на исправлении и 10 повторов на исходном SHA. Это наблюдение не приписано исправлению и остаётся входом для измерения test-runner jitter в GUI-132.

Канонический `ONEVIEW_EXPECT_SOURCE_COMMIT=e8ac024133c284c37825b8d1e26dcd6413008aec make verify` выполнен из чистого detached worktree и прошёл с первой попытки: core 185/185, application 91/91, все изолированные native suites, strict lint/concurrency/architecture, release-tool self-tests, development package, codesign, English/Russian runtime journey и diagram renderer protocol 7. Исходный audit journal после проверки сохранил SHA-256 `380578966f1004299739f15fdda0c070acd366225008e962da00a8d29e27c3d2`.

Приёмка защищает одно простое следствие: завершившийся zoom либо целиком принят, либо целиком возвращён; следующая команда всегда принадлежит живому состоянию. Завершившаяся замена документа сохраняет новый active state и освобождает предыдущий state в ограниченное время.

## Квитанция GUI-131: причинная identity текстового отказа

**Вердикт: RED → GREEN.** Владелец остался прежним: `PresentationInstrumentation` пишет в существующую категорию OSLog `PointsOfInterest`, а text presentation lifecycle сообщает ему исход своей транзакции. На входе локализованная пользовательская строка скрывала различие между prepare, first frame, commit и terminal recovery. На принятом `39d6a35a369c72444bc14204e50994578ff419ca` одна запись содержит только стабильные `code`, `family`, `phase` и `recoveryOutcome`; Bridge допускает свой конечный словарь кодов, а typed preparation errors отдают код без пути, текста документа и измеренных размеров файла. Пользователь по-прежнему получает прежнюю локализованную ошибку.

Управляемые faults удержали prepare, first-frame receipt и commit acknowledgement, отдельно сломали rollback и завершили WebKit process. Они доказали точные исходы `bridge_timed_out/text/prepare/restored`, `presentation_timed_out/text/first_frame/restored`, `bridge_timed_out/text/commit/restored`, `bridge_timed_out/text/commit/terminal` и `web_process_terminated/text/recovery/terminal`. Cold shell даёт `shell_load_failed/text/recovery/terminal`. Cancellation записи не создаёт, terminal runtime failure записывается один раз, а неизвестный Bridge payload сворачивается в `bridge_internal`. Узкие courts прошли с первой попытки: `PresentationInstrumentationTests` — 4/4, `TextPresentationCommitFaultTests` — 7/7, `MarkdownShellFailureIntegrationTests` — 2/2.

Канонический `ONEVIEW_EXPECT_SOURCE_COMMIT=39d6a35a369c72444bc14204e50994578ff419ca make verify` выполнен из чистого detached worktree на arm64, macOS 27.0 (26A5421a), Xcode 27.0 (27A5237l), Swift 6.4 и завершился GREEN с первой попытки. Core прошёл 189/189, application — 91/91, затем прошли все изолированные native suites, строгие lint/concurrency/architecture gates, release-tool self-tests, development packaging и codesign, English/Russian runtime journey и renderer protocol 7.

Защищаемое свойство теперь простое: один текстовый отказ оставляет одну безопасную причинную метку, по которой видно место отказа и судьбу прежней поверхности, а содержимое пользовательского файла остаётся у владельца документа. Диагностический интерфейс этого среза — локальный OSLog; export bundle получит форму вместе с первым названным support-потребителем.
