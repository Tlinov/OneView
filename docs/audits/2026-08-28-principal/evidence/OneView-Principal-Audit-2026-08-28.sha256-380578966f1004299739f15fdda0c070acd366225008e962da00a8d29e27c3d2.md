# OneView — глубокий аудит уровня principal engineer

**Дата среза:** 28 августа 2026 года.  
**Репозиторий:** `/Users/amir/Documents/projects/OneView`  
**Ветка:** `codex/text-editor-interface`  
**Current audited HEAD:** `1e9e400f3034911d75ffa2fe29257fdc244296e5`  
**Неподвижная основа полного прохода:** `13f17769d66dd0b44714f241d79a0d1515847f16`; дельта `13f17769… → 1e9e400…` переаудирована отдельно.  
**База `origin/main`:** `824c262a48bf83f37a936685274b8fae62e87321`  
**Отставание/опережение:** ветка на 17 commit впереди `origin/main`, отставания нет.

**Пересмотр рекомендаций:** после первичного аудита каждая мера повторно проверена на сохранение функциональности, удобства и эффективности. Устройство, которое не даёт различимого пользовательского или операционного выигрыша, больше не является обязательной работой.

## Короткий вердикт

У OneView сильный фундамент. В проекте хорошо названы владельцы сложных вещей: подготовка файла, точный кадр, память, нативный движок, замена презентации и откат. Это не обычный «набор экранов вокруг WebView». Здесь уже есть настоящая инженерная система.

Текущий срез нельзя считать готовым к выпуску. `NO-GO` создают четыре наблюдаемые причины:

1. Глобальное меню файла способно переименовать или отправить в Корзину **не тот файл, который человек видит**.
2. В current HEAD `1e9e400…` два законных отказа text-window commit оставляют скрытый zoom intent: следующий Zoom Out способен стать Zoom In.
3. Current audited HEAD не имеет зелёного canonical source gate: targeted text suites локально зелёные, но current CI красный в двух text suites и SVG window/viewport suite.
4. Release workflow не располагает обязательными данными и доверенной promotion-дверью: он не может нотарифицировать/опубликовать сборку и сейчас открывается произвольным release tag.

Та же свежая text-дельта добавила меньший, но реальный долг владения: три scaler closure удерживают `NSWindow` сильно через сохранённый в WebView scaler. Это чинится weak capture существующего образца, а не новым lifetime-слоем.

До публичного распространения нужен ещё один проверяемый инвариант: обычный push или tag не должен автоматически открывать signing keys, а promotion обязан быть привязан к exact проверенному SHA. Если threat model включает компрометацию GitHub-owner session, approval должен жить в независимом trust domain: у второго доверенного аккаунта, внешнего secret manager либо offline signing owner.

Для первого публичного release соразмерная рекомендация уже выбрана: сохранить текущую unsandboxed Developer ID distribution и, при зелёном heavy-script recovery case, authored JavaScript в SVG внутри существующей isolated WebKit-границы. Аудит не доказал exploit, а немедленное включение Sandbox или отключение script сейчас способно сломать sibling navigation, drag-and-drop и интерактивные SVG. Это явное принятие ограниченной модели угроз, а не утверждение абсолютной безопасности; условия остановки и пересмотра зафиксированы ниже.

Итоговый статус — **NO-GO для release текущего среза**, но не приговор архитектуре. Сначала возвращается единая видимая файловая правда, text transaction снова считает действие от последнего принятого масштаба, а source gate становится зелёным. Затем выбранные public-release contracts реализуются и доказываются настоящим bootstrap → stable update. Архитектурная перестройка начинается там, где маленький опыт покажет реальную цену текущего устройства.

## Правило соразмерности

Каждое изменение должно назвать пять вещей: защищаемый пользовательский инвариант, владельца поведения, самый малый цельный механизм, различающий court и измеримую цену. Новое состояние заменяет старое, новый gate ловит уникальный отказ, новый модуль запрещает доказанно вредное ребро, а новая защита сохраняет существующий путь пользователя.

Рекомендации ниже разделены на четыре класса:

1. **Доказанный дефект.** Пользовательское следствие уже воспроизведено; его исправляем и закрепляем одним court.
2. **Физическая предпосылка.** Без неё операция не может завершиться; пример — отсутствующие release credentials.
3. **Решение риска.** Есть несколько корректных контрактов; продукт выбирает один и доказывает сохранение нужного поведения.
4. **Рабочая гипотеза.** Сначала измеряется отдельное следствие. Реализация появляется только после положительного опыта.

Так архитектура остаётся инструментом поведения. Количество targets, tests, rules и документов само по себе не является результатом.

## Граница аудита

Аудит начался на committed `8a32b377…` рядом с 33 незакоммиченными путями. Первый неподвижный срез был собран и отправлен как `13f17769…` (`fix: make text document camera transitions atomic`). Поэтому прежний dirty state ниже используется только как исторический fault receipt.

Во время red-team проверки следующая viewport/geometry работа стала чистым pushed commit `1e9e400…` (`fix: keep text zoom at readable floor`). Current audited HEAD и `origin/codex/text-editor-interface` совпадают на нём. Дельта меняет только text-scale owners и их tests; FileTruth, SVG и release paths она не затрагивает. Её focused floor/window suites прошли локально 37/37, `TextDocumentWindowZoomIntegrationTests` — четыре последовательных isolated запуска, 68/68, и 17/17 в current CI. Успешный путь теперь насыщается на читаемом минимуме, немедленно отвечает на обратный zoom и в full screen оставляет frame владельцу AppKit.

Единица публикации аудита — immutable pushed `1e9e400…`, а не движущийся worktree. На этом commit CI получил clean checkout. После его проверки параллельно появилась новая незакоммиченная test/runtime работа, не созданная аудитом. На контрольной точке 13:36 MSK это 16 modified, один deleted и три новых code paths плюс прежний `проблемы.md`; набор продолжал двигаться во время подготовки отчёта. Он затрагивает `MEMORY.md`, generated renderer и native test infrastructure, поэтому механически переносить на него verdict нельзя; аудит его не stash-ит, не коммитит и не перемещает. Полный cross-domain проход принадлежит основе `13f17769…`, а весь clean diff до `1e9e400…` прочитан и проверен отдельно. Он сохранил прежние FileTruth/release выводы, усилил успешный text-scale контракт и обнаружил два собственных failure/lifetime долга, описанных ниже.

Статические находки про timeout, failed transaction и finalize сначала сверены через `git show 13f17769:<path>`, затем затронутые Driver/State повторно прочитаны на current `1e9e400…`. Шесть current committed blobs имеют receipts:

- `TextDocumentViewportController+DocumentTransaction.swift` — `8669df79a359c3abd75dd2f3c5cd13be9a4d0a96f54450d51c4ca62fee801a96`;
- `TextDocumentWebView.swift` — `ca704cba3afa83bacb7c9fd8bf8f2a92170587649e72fe2fd7a1351fdcdea641`;
- `TextDocumentViewportDriver.swift` — `a93fd028f990d4da4912837d8b0767fda756fcb52f1575c386f98ba3fb0236d5`;
- `TextDocumentViewportState.swift` — `8d4c15e42bd8c9c730143ff9dc960542ee146bf65b9064c64aa5b48407950184`;
- `TextDocumentPresentationSurface.swift` — `4bc7d57f7052fefe45c1e35cd009a1fc1cd3eba603bc8ea061919795f580cb0f`;
- `TextDocumentTransactionLifecycle.js` — `7a29c2890542ff1d3b98152b7de0e14a1fc196e93037b179b2c51af44af14900`.

Если любой из этих committed хэшей изменится в следующем clean SHA, соответствующая находка потребует повторного чтения, а не механического переноса verdict.

Размер проекта на момент аудита:

- 696 tracked-файлов;
- 232 Swift-файла в `Sources`, 29 700 строк;
- 201 Swift-файл тестов, 36 729 строк;
- 673 обнаруживаемых теста;
- 98 native suite, каждая запускается в отдельном процессе;
- 174 Swift-файла и 20 810 строк внутри одного target `OneView`.

Linear был проверен отдельно. Проектов или задач с именем OneView там не найдено, поэтому фактическое состояние в Linear обновлять было негде.

---

# Карта состояния

| Область | Статус | Почему |
|---|---:|---|
| Presentation lifecycle | **Сильная** | Один committed surface, один pending candidate, prepare/commit/retire и mount receipt имеют явных владельцев. |
| Файловые команды | **Красная** | Видимое состояние и navigation intent смешаны; File menu действует на intent. |
| Text viewport | **Успешный путь усилен; terminal failure красный** | Current affected suites green, но два законных `commit == nil` оставляют скрытый intent; held-callback после native mutation остаётся отдельным опытом. |
| Тестовая стратегия | **Сильная, общий gate красный** | Покрытие и fault tests широкие; current CI падает в application text zoom, text camera staging и SVG viewport expectations. |
| Release readiness | **Красная** | Не хватает обязательных секретов, фактического release нет, current HEAD CI red. |
| Release trust boundary | **Контракт выбран; ещё не реализован** | Manual promotion exact green SHA открывает Environment keys. Owner-session compromise остаётся вне solo-границы до появления независимого trust domain. |
| Parser confinement | **Явно принятый риск первого release** | Unsandboxed Developer ID сохраняет текущий UX и isolation courts; Sandbox включается по зафиксированному trigger после compatibility proof. |
| Публичная библиотечная граница | **Сильная** | OneViewKit мал, Sparkle остаётся в executable target, consumer court существует. |
| Внутренняя модульность | **Наблюдение** | Один target допускает обратные зависимости, но аудит не доказал пользовательский или build-time ущерб от самого числа targets. |
| Диагностика | **Малый точечный долг** | Stable bridge code и phase стоит сохранить в существующем OSLog; export bundle требует реального потребителя. |
| CI feedback | **Измеряемая стоимость** | Изоляция сильная; 13 минут — baseline, из которого сначала выделяется цена process startup и flake rate. |

---

# Критические находки

## P1. File menu может изменить не тот файл, который показан

### Владелец и устройство

SwiftUI выбирает presentation и chrome из `viewer.state`, но новый native surface считается принятым только после `presentationDidMount`; до этого `presentationHandoff.previousState` удерживает исходящего владельца:

- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/UI/ViewerScreen.swift:33-39`
- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/UI/ViewerScreen.swift:83-109`
- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/Model/ViewerCandidateCommitHandoff.swift:39-58`

Начало перехода сразу меняет `selectedIndex`, то есть намерение перейти к B, ещё до подготовки B:

- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/Model/ViewerCommands.swift:122-143`

Старый A намеренно остаётся на экране до готовности кандидата:

- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/Model/ViewerCandidateLifecycle.swift:5-31`
- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/Model/ViewerCandidateLifecycle.swift:53-95`

Глобальное File menu берёт уже новый `selectedAsset`:

- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/App/OneViewMenuController+Actions.swift:86-99`
- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/App/OneViewMenuController.swift:52-66`

Window title и root accessibility label тоже подписаны прямо на `viewer.$state`, поэтому способны назвать B до принятого mount:

- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/App/ViewerWindowBinding.swift:39-47`
- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/App/ViewerWindowBinding.swift:130-205`

`canManageFile` подтверждает только совпадение с selection, после чего Trash удаляет этот URL:

- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/Model/ViewerFileLifecycle.swift:5-19`
- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/UI/MediaFileActionController.swift:149-163`

### Действие и следствие

Последовательность полностью достижима:

1. A виден.
2. Пользователь переходит к медленному или повреждённому B.
3. `selectedIndex` уже указывает на B, но `viewer.state` продолжает показывать A.
4. Если B падает, A остаётся видимым постоянно, а selection остаётся B.
5. File → Rename, Reveal или Trash действует на B.

Для человека это выглядит так: на экране написано A, а команда применяется к B. Trash восстанавливаем из Корзины, но это всё равно ошибка класса user-data.

Нижний бар подтверждает ту же трещину. Имя приходит из committed A, а `N/total` — из pending selection B:

- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/UI/ViewerBottomBar.swift:68-75`
- `/Users/amir/Documents/projects/OneView/Tests/OneViewTests/Application/ViewerChromeTests.swift:7-11`

Текущий тест даже закрепляет неверное правило «позиция немедленно следует selection».

### Исправляемая форма

File-команды должны принадлежать **последнему surface, принятому mount receipt**. Обычно это `.presented` или `.failed` из `viewer.state`, но во время `presentationHandoff` модель уже публикует B до принятия его native mount, а человек ещё видит A. Поэтому `visibleFileContext` вычисляется из `presentationHandoff.previousState`, пока handoff не принят, иначе — из `viewer.state`. Это вычисление, а не второй сохранённый `fileActionAsset`.

Контекст содержит `ImageAsset` с его `presentationSessionID`, отдельно захваченный `ViewerModel.browsingSessionID` и ordinal. Ordinal сначала ищется по session identity, затем по единственному совпадающему standardized URL: folder refresh сейчас может пересоздать невыбранный A с новым session ID. Если URL неоднозначен, destructive action недоступен. Один URL не становится session identity: rename его меняет, а `ImageAsset.Equatable` намеренно сравнивает только URL. `selectedIndex` остаётся navigation intent и становится `private(set)`. Меню, validation, chrome name/ordinal, window title, root accessibility label и action adapter читают один immutable context; до mount receipt они все остаются A, после receipt одновременно становятся B. Geometry/mount owners продолжают читать lifecycle state и не получают file-context dependency.

Команда захватывает context при нажатии. После каждого `await` она продолжает действовать на эту цель, а не заново спрашивает текущий `selectedIndex`. После успешного `moveItem` или `trashItem` файловая система уже изменилась, поэтому outcome больше не может быть отвергнут условным `Bool`. URL-keyed memory и app-level Recent применяют один `FileMutation.moved` или `.removed` всегда. Catalog, visible state и active controller меняются только когда текущая browsing session всё ещё содержит точную target session либо единственный неизменившийся source URL; если пользователь уже открыл другую session C, её catalog остаётся C.

`Rename A` при pending B сохраняет B. Видимое состояние или `handoff.previousState` становится A′ с тем же session ID, reading/playback state и window fit; catalog, memory, active controller, text bridge и Open Recent получают новый URL. Если B затем успешен, видим B; если B падает, видим A′. Перезапуск B здесь только выбросил бы полезную работу. `TextDocumentViewportMemory` переносит offset ровно один раз; bridge лишь retarget-ит `loadedDocumentURL`, `loadedBaseURL` и pending leaving/arriving references, не повторяя перенос.

`Trash A` требует другой переход, потому что удалённый A больше нельзя публиковать как файловую правду. После успешной filesystem операции модель заново классифицирует B на MainActor и во всех ветках удаляет A из catalog/URL-владельцев. Если mount B уже принят, B остаётся state без `.empty`, cleanup и B₂. Если известен failed B, модель атомарно переходит в `.failed(B,error)` и retire-ит A без повторной загрузки. Если successor нет, результат `.empty`.

Только для ещё непринятого B модель повышает operation epoch, публикует `.empty` и передаёт controller A локальному removal owner. Cleanup имеет двух разных владельцев. Pre-commit B₁ завершает `PresentationRetirementBarrier`: это нужно text B, который мог установить EditorState через controller A. Committed B₁ в `presentationHandoff` candidate уже не может discard-ить; handoff owner снимает handoff **без повторной публикации A**, очищает pending candidate и инвалидирует interrupted B₁. Лишь после соответствующего cleanup инвалидируется удержанный A и запускается не больше одного B₂ по сохранённой session identity. Ошибка самой файловой системы оставляет epoch, candidate, catalog, state, memory и Recent без изменений.

Один `FileTruthCourt` удерживает candidate и mount receipt управляемыми continuations, а не `sleep`. В одной parameterized таблице живут B failure/success, Rename A, Trash с B pre-commit/committed-handoff/accepted/failed, installed text B под cover A, folder refresh, уход в другую browsing session во время команды и filesystem failure. Court читает также window title и accessibility label, отдельно доказывает `barrier discard` и `handoff removal`, отсутствие late commit и согласованное переключение file truth только на принятом mount receipt.

---

## BLOCKER. Текущий код не имеет зелёного доказанного среза

### Current audited HEAD

GitHub Actions run [`33162467750`](https://github.com/AmirTlinov/OneView/actions/runs/33162467750) на current `1e9e400…` завершился RED в трёх isolated suites:

- `OneViewApplicationLaunchIntegrationTests`: fixed «два zoom-out обязательно уменьшают» не достигается на runner; round-trip закончил на `0.9988116459×` вместо математического `1×`, а warm switch один раз не получил новый source receipt;
- `SVGWindowMorphViewportIntegrationTests`: прежние canvas `330×677` против fixture `390×800` и root/viewport delta `0.3125`;
- `TextPresentationStagingTests`: после команды `scrollTop=900` реально возвращённый camera receipt равен `850`, а тест требует `>=899`.

Это один доказанный verdict — canonical gate красный — и три разных причины, которые нельзя лечить общим повышением timeout или допуска.

SVG failure находится в:

- `/Users/amir/Documents/projects/OneView/Tests/OneViewTests/Native/SVGWindowMorphViewportIntegrationTests.swift:37`
- `/Users/amir/Documents/projects/OneView/Tests/OneViewTests/Native/SVGWindowMorphViewportIntegrationTests.swift:163`

CI получил canvas `330×677` вместо жёстко ожидаемых `390×800`, а затем WebKit root/viewport delta `0.3125` при допуске `0.01`.

Это похоже на ошибку владельца тестовой геометрии: fixture размер принят за достигнутый AppKit viewport, а субпиксельная WebKit-геометрия сравнена как математически точная. Исправление должно вывести ожидание из фактически принятого viewport и backing scale. Canvas совпадает с принятым native viewport; root/visual viewport расходятся не больше чем на один физический пиксель; aspect ratio, все четыре цветовых квадранта и target/settled revision сохраняются. Fixed `sleep` заменяется уже существующим settlement receipt. Если GREEN требует большего допуска, удаления quadrant assertion или нового sleep, меняется не тест, а SVG surface owner.

Два text expectation также используют command/fixture вместо принятого результата. На маленьком display читаемый floor может наступить раньше второго fixed шага; round-trip к pixel-aligned окну может дать масштаб, отличающийся от `1` примерно на один физический пиксель; `scrollTop=900` законно clamp-ится к фактическому максимуму `850`. Tests должны сначала получить accepted floor/window/camera receipt, а затем сравнить поверхность и возврат с ним. Удалять coverage нельзя: extra zoom-out обязан не создавать revision, round-trip обязан вернуть исходную документную геометрию в пределах одного физического пикселя, а camera staging — вернуть тот самый ранее захваченный clamped scroll.

Warm-switch timeout пока не списывается на test. Сначала устраняется доказанный strong-window scaler cycle из P2 и suite повторяется в том же CI profile. Если matching source receipt всё ещё теряется, owner чинит navigation/presentation lifecycle. Простое увеличение пятисекундного ожидания не различает эти причины.

Локальный application suite на **обоих** `13f17769…` и `1e9e400…` отдельно воспроизводит ещё одну, отличающуюся границу: DOM root/body короче renderer surface на 32 физических пикселя, тогда как native viewport, renderer surface и editor остаются согласованы. Значит, это не regression свежей дельты. Equality root/body переносится в accepted composition contract только если visual court показывает открытую полосу; иначе тест охраняет покрытие фактической renderer surface, прозрачность и один физический пиксель, а не случайную safe-area геометрию host.

Важно: `origin/main` на `824c262…` имеет зелёный CI. Красная именно текущая feature-ветка.

### Исторический viewport fault и новый commit

До commit `13f17769…` полный локальный `make test` завершался RED на `TextDocumentWindowZoomIntegrationTests`, а exact isolated suite многократно воспроизводил camera/zoom failures.

Последний отдельно проверенный стабильный renderer source имел SHA-256 `59cccc1fb75163eb630dced754d8adedbf48c9a50ad5b80a5117e4ab4614c610`. На нём exact `--no-parallel` проверка получила:

- `horizontalScrollRange = 15`;
- `scrollRemainderX = 14.51`;
- `scrollRemainderY = 1654.10`;
- pointer round-trip error `62.27` и `50.26` физических пикселя при допустимом одном.

Контракты:

- `/Users/amir/Documents/projects/OneView/Tests/OneViewTests/Native/TextDocumentViewportGeometryIntegrationTests.swift:56-60`
- `/Users/amir/Documents/projects/OneView/Tests/OneViewTests/Native/TextDocumentViewportTransactionIntegrationTests.swift:38-66`

В том снимке renderer ограничивал целочисленный scroll краем, а весь недостижимый остаток переносил в CSS camera remainder. Поэтому CSS становился вторым владельцем целых пикселей камеры.

Commit `13f17769…` заменил эту camera staging механику. В его CI все запущенные text suites прошли, включая `TextDocumentViewportGeometryIntegrationTests`, `TextDocumentViewportTransactionIntegrationTests` и `TextDocumentWindowZoomIntegrationTests`. Поэтому прежний camera-staging fault остаётся историческим свидетельством исправленного механизма. На current `1e9e400…` общий gate снова RED по трём причинам из раздела выше; их нельзя приписывать старому fault без отдельного различения.

---

## P1. Отвергнутый text zoom остаётся владельцем следующего действия

### Владелец и устройство

Current `1e9e400…` правильно разделил proposed, resolved и committed scale. Geometry owner теперь насыщает запрос на читаемом минимуме, а `TextDocumentViewportState` принимает фактический committed scale только после успешного receipt. На обычном пути это убирает скрытый undershoot.

Failure transition остался незавершённым. `requestMagnification` записывает intent до commit, geometry законно может отвергнуть план при изменившемся frame или переходе full-screen ownership, Driver повторяет запрос один раз и после второго отказа заканчивает без reconciliation:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentViewportState.swift:60-79`
- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/App/ViewerPresentationGeometryController+Zoom.swift:155-160`
- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentViewportDriver.swift:97-101`
- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentViewportDriver.swift:134-140`
- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentViewportDriver.swift:186-194`

### Действие и следствие

Если видимый и последний принятый масштаб остался `1×`, а запрос `2×` дважды получил `commit == nil`, скрытый `desiredMagnification` остаётся `2×`. Следующий Zoom Out с factor `0.8` рассчитывается от него и просит `1.6×`. Человек нажал «уменьшить», а текст увеличился. Это уже конкретный terminal-failure механизм, а не общая гипотеза о WebKit timeout; неизвестна только его полевая частота.

Минимальный срез не вводит новую state machine. Deterministic court дважды отвергает `2×`, затем требует, чтобы Zoom Out просил `0.8×`. До native mutation terminal failure возвращает intent к последнему принятому receipt только для той же revision и только при отсутствии более нового pending intent. Отказ после native mutation принадлежит отдельному rollback court ниже: подменять его простым присваиванием нельзя.

### Свидетельство сохранённого успешного пути

Affected floor/window suites current HEAD прошли 37/37, а `TextDocumentWindowZoomIntegrationTests` — 68/68 в четырёх isolated повторах. Поэтому чинится только terminal branch. Readable floor, немедленный reverse после успешного saturation и AppKit-owned full-screen frame сохраняются как обязательные assertions.

---

## P2. Text scaler сильно удерживает окно

### Владелец и устройство

`TextDocumentWebView` хранит `TextDocumentWindowScaler`, а все три current closure этого scaler захватывают `NSWindow` сильно:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentWebView.swift:14-16`
- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/App/ViewerPresentationGeometryController+Scalers.swift:31-58`

Получается цикл `NSWindow → view tree → TextDocumentWebView → scaler → NSWindow`. `invalidate()` освобождает renderer resources, но scaler на `.inert` не заменяет. Соседний media scaler уже показывает нужную границу через `[weak self, weak window]` в том же файле, строки 15–21.

### Действие и следствие

Активное единственное viewer window намеренно живёт долго, поэтому это не hot-path regression и не причина новой lifetime-архитектуры. Но закрытое окно и integration fixture с одним `orderOut` способны остаться удержанными вместе с WebView/WebContent resources.

Малое исправление повторяет существующий media pattern: все три text closure захватывают и проверяют `window` weak; invalidation обнуляет scaler как явный разрыв активной capability. Один deallocation court удерживает weak window/webView, закрывает и инвалидирует surface, затем требует освобождения без sleep. Отдельный owner или registry не создаётся.

---

## Рабочая гипотеза. Viewport deadline может не владеть нижним WebKit callback

Статика повторно подтверждена на receipts current `1e9e400…`; эта дельта не изменила нижние WebKit callback owners. Зависший viewport callback во время аудита не инъецировался. Focused viewport suites green, но canonical text integration остаётся RED по отдельно классифицированным причинам выше.

`TextDocumentViewportController` проверяет внешний deadline, затем вызывает `captureViewport()`:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentViewportController+DocumentTransaction.swift:14-29`
- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentViewportController+DocumentTransaction.swift:166-181`

Но viewport-операции используют сырой `WKWebView.callAsyncJavaScript` без timeout:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentWebView.swift:331-383`

Готовый bounded callback owner уже есть в:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/WebKitFrameProbe.swift:142-159`

Рабочая модель такова: если WebContent не вернёт callback, Swift deadline уже не владеет завершением. Checkpoint, prepare, commit или restore способны зависнуть; отмена Swift Task сама по себе не доказывает завершение WebKit callback.

Вторая половина проблемы — неявный отказ. `prepareViewport` превращает error в `false`, `commitViewport` — в `nil`. Driver делает одну повторную попытку, затем способен объявить settlement, хотя `desiredMagnification` уже изменён, а native window и CodeMirror могли разойтись:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentViewportDriver.swift:46-51`
- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentViewportDriver.swift:89-140`
- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentViewportDriver.swift:186-203`
- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentViewportState.swift:60-83`

Сначала таблица held-callback удерживает две смысловые точки на текущем владельце: до native mutation и после неё. Если обе завершаются bounded, сохраняют последнее подтверждённое состояние и пропускают следующий zoom, работа закрывается без новой архитектуры.

Только красный court оправдывает механизм: существующий `TextDocumentViewportController` получает один общий terminal budget, но делит его на два bounded этапа. Forward bridge call получает absolute deadline, который заранее оставляет recovery slice. Если отказ случился после native mutation, rollback получает отдельный, более поздний absolute recovery deadline, всё ещё не выходящий за terminal deadline; повторно использовать уже истёкший forward deadline нельзя. Revision и typed receipt отсекают late callback. Последнее подтверждённое native/renderer состояние остаётся правдой до receipt; terminal presentation failure возникает лишь при неудачном восстановлении. Отдельный test case появляется для нового recovery outcome, а не для каждого имени bridge-функции.

---

## BLOCKER. Release workflow не имеет всех обязательных секретов

Live GitHub Actions Secrets API показал четыре repo-level имени:

- `ONEVIEW_DEVELOPER_ID_P12_BASE64`;
- `ONEVIEW_DEVELOPER_ID_P12_PASSWORD`;
- `ONEVIEW_SPARKLE_PRIVATE_KEY`;
- `ONEVIEW_SPARKLE_PUBLIC_KEY`.

Workflow дополнительно требует:

- `ONEVIEW_NOTARY_API_KEY_BASE64`;
- `ONEVIEW_NOTARY_KEY_ID`;
- `ONEVIEW_NOTARY_ISSUER_ID`;
- `ONEVIEW_RELEASE_REPOSITORY_TOKEN`.

Места использования:

- `/Users/amir/Documents/projects/OneView/.github/workflows/release.yml:99-112`
- `/Users/amir/Documents/projects/OneView/.github/workflows/release.yml:149-169`

GitHub Environments отсутствуют. Репозиторий принадлежит личному аккаунту. По доступной Actions-конфигурации другого источника этих `secrets.*` нет.

Следствие простое: notarization получит пустой key, а publish — пустой token. Release не завершится даже после починки тестов.

Исправляемая форма: release secret store содержит полный набор значений и открывается только привилегированным signing/publish jobs. Дешёвый preflight до сборки перечисляет отсутствующие имена. Release token является fine-grained и пишет только в `OneView-Releases`. GitHub Environment — естественное устройство этого store, но required reviewer добавляет настоящую границу только при наличии второго доверенного человека.

---

## Решение до публичного release. Кто выбирает SHA и кто открывает signing keys

Live GitHub API подтвердил:

- `main` не защищена;
- rulesets отсутствуют;
- Environments отсутствуют;
- Actions policy разрешает любые actions;
- обязательный SHA pinning выключен;
- release срабатывает от любого тега `v*.*.*`.

Ссылки на код:

- `/Users/amir/Documents/projects/OneView/.github/workflows/release.yml:3-5`
- `/Users/amir/Documents/projects/OneView/.github/workflows/release.yml:50-112`
- `/Users/amir/Documents/projects/OneView/scripts/release-common.sh:150-169`

Manifest и `assert_release_tag` проверяют друг друга внутри того же commit. Они не доказывают, что SHA принадлежит защищённому `main`. Субъект с write-token может изменить workflow/manifest, поставить подходящий tag и получить Developer ID или Sparkle private key.

`OneView-Releases/main` также не защищён. Immutable releases там включены — это сильная граница для опубликованного артефакта, но Pages, appcast и `latest` до этой границы всё ещё доступны прямому push.

Требуемый результат зависит от выбранной threat model. В минимальной модели личного репозитория обычный push/tag не открывает secrets: владелец отдельным действием продвигает exact SHA, уже прошедший canonical gate. Компрометация самой owner session здесь явно остаётся вне границы.

Если owner-session compromise входит в модель, approval и signing credential должны жить в другом trust domain: у второго доверенного аккаунта, внешнего secret manager либо offline/local signing owner, который принимает hash проверенного артефакта. Один и тот же GitHub credential такую границу создать не может.

Для текущего личного репозитория соразмерный исполнимый контракт таков:

1. Release запускается только через `workflow_dispatch` на `refs/heads/main`; push и `v*` tag перестают быть release triggers. Отдельный `source_sha` input в первом срезе не вводится: текущий workflow связывает checkout, artifact names и receipts с `github.sha`, а tag assertions — с `GITHUB_REF_NAME`, поэтому второй SHA создал бы две identity.
2. В начале задаётся единственный `PROMOTION_SHA=${{ github.sha }}`. Непривилегированный job получает `origin/main`, требует `PROMOTION_SHA == origin/main`, делает checkout ровно этого SHA, проверяет clean tree и проходит canonical release gate. Ни одного signing/publish secret у него нет. Все checkout, artifact names, receipts и job outputs читают `PROMOTION_SHA`; release tag читается из manifest, а не из `GITHUB_REF_NAME`.
3. После GREEN workflow резервирует manifest tag только на `PROMOTION_SHA`. Существующий tag принимается лишь тогда, когда уже указывает на тот же commit; force-update запрещён. Сам tag ничего не разблокирует.
4. `sign-notarize` и `publish` получают Environment `production-release`, разрешённый только branch `main`. Все восемь текущих inputs — P12/password, notary p8/key ID/issuer ID, Sparkle private/public key и release-repository token — атомарно переносятся туда и удаляются с repo level **до первого privileged rehearsal**; recovery copy остаётся offline. `verify-release-tools` доказывает, что только dispatch release workflow ссылается на Environment. Environment ограничивает values jobs, которые на него ссылаются; protection rules проходят до доступа к secrets. [GitHub — deployments and environments](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments).
5. Все `uses:` во всём `release.yml`, включая checkout/upload/download непривилегированного gate, закрепляются полными commit SHA: mutable gate action способен подделать evidence даже без доступа к keys. Скрипты приходят только из `PROMOTION_SHA`.
6. `ONEVIEW_RELEASE_REPOSITORY_TOKEN` имеет `contents:write` только для `AmirTlinov/OneView-Releases`. Notary credential и publish token ротируются независимо.
7. Signing job заново строит приложение из `PROMOTION_SHA` и доказывает receipt identity, signature, Team ID, Hardened Runtime и notarization. Publish принимает только этот ZIP/hash и до публичной двери аутентифицированно сверяет draft assets. Role ветвит последний court: bootstrap проходит clean launch без predecessor; stable сначала проходит draft fresh launch, затем открывает явную public-canary Pages дверь для реального update с manifest predecessor. Production Pages здесь не называется staging.
8. Один concurrency lock `production-release` исключает две одновременные promotion. Transient failure можно безопасно продолжить на том же draft/tag, только если SHA, manifest и bytes те же. Новый build/version/tag нужен, когда изменились source/bytes либо release уже immutable. [GitHub — control deployments](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/control-deployments).

Required reviewer пока не включается: самоодобрение добавляет кнопку, но не нового доверенного субъекта. Независимая граница становится обязательной, когда write к branch/workflow/tag получает второй человек или bot, когда одна захваченная owner-session становится неприемлема из-за установленной базы либо когда signing keys используются несколькими средами. Тогда ключ открывает другой trust domain, а не ещё одна кнопка того же аккаунта.

### One-way doors и один настоящий rehearsal

Первый установленный public build помещает к пользователям bundle ID, Team ID, feed URL и Sparkle public key; их дальнейшая смена уже требует совместимого migration update. Для **текущей OneView-цепи** Sparkle private key является жёсткой one-way door: `scripts/app-bundle-builder.sh:270-271` включает `SUVerifyUpdateBeforeExtraction=true`, `scripts/verify-app.sh:356-357` закрепляет это в verifier, а artifact является ZIP. Sparkle разрешает ротацию EdDSA key при этом режиме только через Developer ID–signed DMG, которого текущий release contract не создаёт. Поэтому до bootstrap обязательны зашифрованная offline backup-копия и фактическая проверка восстановления подписью тестового ZIP; потеря key обрывает нынешнюю ZIP update chain. Альтернатива — отдельный переход на signed DMG и заранее отрепетированная rotation fallback, прежде чем считать Apple identity достаточной. [Sparkle — documentation and key rotation](https://sparkle-project.org/documentation/).

Текущий `Resources/ReleaseManifest.json` задаёт `v0.9.0-bootstrap.1`, а scripts делают этот bootstrap одноразовым: `release-common.sh:88-96` принимает только `.1`; `BootstrapPublication.sh:1-9` требует отсутствия stable appcast/latest; вызванные из `BootstrapPublication.sh:51-53` проверки `PublicationArtifacts.sh:77-97` требуют пустой release/site/tag history; stable verifier также ожидает именно `.1`. Это опасная one-way door до первого stable. Если draft launch или реальный update обнаружит исправляемый defect, новый bootstrap сейчас опубликовать нельзя.

До D2 schema/publication owner должен разрешить монотонные `v0.9.0-bootstrap.N` с растущим build, сохраняя прежние attempts immutable и не создавая stable appcast/latest. Stable manifest pin-ит один exact verified predecessor N по tag, role, version, build и `archiveSHA256`; предыдущие не подменяются. Court намеренно делает первый draft RED, выпускает исправленный bootstrap N+1 и доказывает update именно с него. Так failed attempt становится свидетельством, а не тупиком.

Затем exact green SHA публикуется как immutable prerelease bootstrap: ZIP подписывается, notarizes, проходит clean install/launch, после publication анонимно сверяется, но ещё не становится stable feed. Перед stable SHA manifest меняется на `releaseRole=stable`, `releaseTag=v1.0.0`, build выше выбранного predecessor и получает его exact `requiredPredecessor`.

Stable проверяется двумя независимыми путями: fresh install и настоящий Sparkle update из установленного bootstrap. Один и тот же ZIP на GitHub, versioned Pages, update и latest surfaces должен иметь один SHA-256. Установленный `.app` — уже распакованный directory, поэтому он доказывает version/build/source receipt, Team ID, signature и code identity, а не равен ZIP hash.

Текущий publisher для update court сначала push-ит signed appcast/ZIP в **публичный** GitHub Pages, затем скачивает production feed. Это не staging. Для первого release этот шаг принимается как public-canary дверь, предназначенная knowingly prerelease bootstrap cohort, но технически доступная всему интернету. До неё draft artifact уже проходит fresh launch. После push выполняется настоящий update: при GREEN release становится immutable; при RED workflow немедленно восстанавливает предыдущий Pages commit, оставляет GitHub release draft и никогда не переиспользует exposed version/build/hash. Fault stable candidate получает новый clean stable SHA/version/tag; fault самого predecessor/updater требует bootstrap N+1 по протоколу выше. Сразу после immutable publication workflow анонимно сверяет все public ZIP surfaces; опубликованные bytes не заменяются. Если даже краткая публичная canary неприемлема, owner создаёт действительно изолированный feed; production Pages нельзя переименовать в staging на бумаге.

---

## Решение модели угроз. Distribution app работает без App Sandbox

Distribution signer передаёт entitlements только development build:

- `/Users/amir/Documents/projects/OneView/scripts/app-bundle-signer.sh:115-119`

Distribution verifier отвергает любой entitlement key:

- `/Users/amir/Documents/projects/OneView/scripts/verify-app.sh:378-382`

Значит `com.apple.security.app-sandbox` в release отсутствует. Hardened Runtime и notarization подтверждают происхождение и целостность кода, но не ограничивают обычные файловые и сетевые права процесса.

OneView по назначению принимает непроверенные SVG, PDF, image, video, text и system-preview файлы. Доказанного exploit или пользовательского ущерба в аудите нет; WebKit имеет собственный process sandbox, TCC тоже остаётся. Поэтому это P2/high security hardening и решение threat model, а не фактическая поломка release. Риск — размер последствий: in-process parser bug получает права пользователя.

Здесь есть два честных контракта, но для первого release рекомендация одна.

**Контракт A — sandboxed distribution.** Сначала compatibility court проходит существующий путь Finder/open panel, drag-and-drop, sibling navigation, Open Recent, save, rename, Trash и настоящее Sparkle update. Лишь после сохранения этого поведения один browsing-session owner получает security scope и bookmark. Пользовательский путь задаёт устройство доступа, а не наоборот.

**Контракт B — unsandboxed Developer ID distribution.** Владелец записывает adversary и принимаемое последствие. Network block, unique origin, nonpersistent WebKit store и descriptor-safe subordinate resources ограничивают SVG/WebKit путь; они не ограничивают in-process PDFKit, ImageIO и другие parser bugs. Такой bug получает права пользователя. Более узкая parser process boundary становится отдельным опытом, если этот ущерб выходит за принятую границу.

Первый release принимает контракт B: текущий source-level пользовательский путь доказан в этой форме, а дешёвая sandbox-форма ещё не доказана; полный packaged unsandboxed journey должен пройти release rehearsal. Решение пересматривается, когда App Store/customer contract требует Sandbox, продукт становится массовым просмотрщиком недоверенных файлов либо compatibility court показывает путь без лишних prompts и потери Finder/open/drag-and-drop/save/rename/Trash/Sparkle. Advisory в используемом parser без доступного patch или безопасного отключения формата является stop-release trigger, а не отложенной заметкой. Само наличие entitlement не является результатом; результатом служит ограниченный ущерб при сохранённом пользовательском пути.

Официальные основы: [Apple — доступ к файлам из App Sandbox](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox), [Sparkle 2 — sandboxing](https://sparkle-project.org/documentation/sandboxing/).

---

## P2/compatibility. `WKWebView` управляется через неподдерживаемый KVC key

`TextDocumentWebView` читает и записывает `drawsBackground` через KVC:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentWebView.swift:34-45`

В установленном macOS SDK публичный `WKWebView` имеет `underPageBackgroundColor`, но `drawsBackground` объявлен только у старого `WebView`, не у `WKWebView`. На текущей поддерживаемой системе путь работает. Риск будущий: после изменения WebKit unknown KVC key способен завершить процесс Objective-C exception.

Сначала существующие text/SVG appearance assertions запускаются с публичным `underPageBackgroundColor` и прозрачной page/layer композиционной веткой. Если они сохраняют light, dark и material на минимальном macOS и новой SDK, KVC удаляется тем же срезом. Если публичный compositor пока меняет вид, текущий release не блокируется недоказанным будущим риском: fallback остаётся compatibility-задачей с зафиксированным OS/SDK trigger. Замена принимается только вместе с визуальным паритетом.

---

# Средний технический долг

## P2. Rename/Trash не доходят до всех владельцев URL

`ViewerModel` вручную обновляет catalog, page memory и несколько family controllers:

- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/Model/ViewerModel.swift:148-178`
- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/Model/ViewerModel.swift:212-228`

Но `TextDocumentViewportMemory` — URL-keyed словарь без `rename` и `forget`:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentViewportTransition.swift:3-18`

`TextDocumentBridgeCoordinator.loadedDocumentURL` меняется только при новом candidate, но не в `updateActive`:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentBridgeCoordinator.swift:220-245`
- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentBridgeCoordinator.swift:388-409`

`RecentDocumentsStore` умеет добавить путь, но не moved/removed:

- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/App/RecentDocumentsStore.swift:21-31`

Следствие: после rename reading position остаётся у старого URL, новый документ может открыться сверху, а Open Recent хранит уже известные приложению мёртвые пути.

Исправляемая форма: `MediaFileActionController`, как владелец реальной filesystem side effect, создаёт один одноразовый `FileMutation.moved(target,destination)` или `.removed(target)`. `target` несёт исходный URL, asset session и browsing session. После успеха outcome всегда принят: URL-keyed page/text memory и отдельный app-level sink для `RecentDocumentsStore` применяют его независимо от текущего catalog. `ViewerModel` согласует catalog, visible state, navigation intent и active family/text coordinator только при совпавшей target session либо однозначном source URL внутри той же browsing session. Отсутствующая target означает успешный no-op для текущего viewer, а не возврат `false` и не добавление файла в новую session. NotificationCenter/Combine bus и второй file-identity service не появляются.

При rename intent B заново находится по `presentationSessionID`, поэтому изменение URL A не сдвигает выбранную цель. `TextDocumentViewportMemory` ровно один раз переносит сохранённый offset old → new. Text bridge не трогает memory второй раз: он только retarget-ит `loadedDocumentURL`, `loadedBaseURL` и pending leaving/arriving references; active text controller обновляет representation тем же URL. При remove старый URL забывают page memory, text viewport memory и Open Recent, а все late receipts удалённой session становятся недействительными.

Вторая таблица `FileTruthCourt` проверяет `moved(A,A2)` и `removed(A2)`: rename сохраняет reading position, remove очищает прежний ключ, а Open Recent не показывает известный мёртвый путь. Так один малый контракт одновременно закрывает неправильную команду и fan-out файловой идентичности.

---

## Наблюдение. Один target разрешает связи, но сам по себе не доказывает долг

`Package.swift` собирает `Domain`, `Documents`, `Imaging`, `Model`, `UI` и `Embedding` одним target `OneView`:

- `/Users/amir/Documents/projects/OneView/Package.swift:13-22`

Поэтому компилятор разрешает Model создавать и хранить presentation controllers, UI монтировать их canvas, а Domain принимать широкий `ViewerBehaviorSnapshot`:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/Model/PresentationCandidateFactory.swift:111-188`;
- `/Users/amir/Documents/projects/OneView/Sources/OneView/Model/PreparedPresentation.swift:24-31`;
- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/PresentationPreparationHostView.swift:19-40`;
- `/Users/amir/Documents/projects/OneView/Sources/OneView/Domain/FolderCatalogDiscovery.swift:3-15` и `:58-80`.

Это доказывает permissiveness, но не пользовательский ущерб. Factory по роли создаёт presentation controllers, а `PreparedPresentation` по роли ими владеет. Механическое разделение способно породить forwarding protocols, `package/public` шум и более долгую сборку, сохранив те же отношения.

Ближайшее полезное действие мало: при следующем изменении folder discovery передать ему только `folderNavigationMode`. Существующая граница `OneView` / `OneViewApplication` уже защищает публичный продукт.

Новый target заслуживает место, когда назван независимый consumer или change cadence, измерена цена текущей сборки и существует конкретный import, который должен перестать компилироваться. Один экспериментальный seam сначала доказывает это мутацией запрещённого import. Квота «2–3 модуля» удалена: количество модулей не является результатом.

---

## P2. Viewer lifecycle допускает лишние комбинации состояния

`state`, `pendingAsset`, `pendingCandidate`, `replacementFailure`, `selectedIndex` и operation identity живут параллельно:

- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/Model/ViewerModel.swift:9-17`
- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/Model/ViewerModel.swift:47-65`
- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/Model/ViewerModel.swift:98-112`

Некоторые комбинации нужны: committed A и pending B — правильная staged replacement. Доказанная ошибка возникает там, где command target читается из navigation intent.

Соразмерное исправление сначала вводит вычисляемый `visibleFileContext`, делает `selectedIndex private(set)` и оставляет все переходы выбора внутри `ViewerModel`. Это закрывает воспроизведённую незаконную комбинацию без переписывания lifecycle.

Большой atomic session snapshot становится оправданным после второго независимого класса illegal-state ошибок. Тогда он должен **заменить** параллельные поля, а не завернуть их в новый слой. Court по-прежнему охраняет наблюдаемую единую правду, а не имя enum.

---

## Решение модели угроз. Authored JavaScript в SVG включён по умолчанию

Default behavior выбирает `.isolated`:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/Model/ViewerBehavior.swift:46-55`

Проект уже уменьшает поверхность: unique origin, nonpersistent store, custom resource route и network block rule:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/SVGWebEnvironment.swift:22-64`
- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/SVGWebIsolation.swift:17-31`
- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/SVGPresentationController.swift:345-364`

Аудит не доказал обход этих границ или exfiltration. Поэтому первый release условно сохраняет текущий default: выключение scripts сейчас удалило бы authored interaction у поддерживаемого формата без доказанного выигрыша.

Существующие tests уже проверяют network isolation, script policy, pointer interaction и bounded first compositor frame. Отдельного heavy/infinite authored-script responsiveness/recovery case сейчас нет. Один новый различающий case доказывает, что OneView остаётся управляемым и способен остановить/восстановить документ. Он не ограничивает время жизни валидной интерактивности. `.disabled` или explicit opt-in становится default, если продукт отказывается от authored interaction, isolation court воспроизводит обход либо responsiveness/recovery остаётся RED и дешёвая termination/isolation невозможна. Так функция сохраняется только вместе с доказанным способом вернуть управление.

---

## P2/release. Tracked renderer требует одного чистого provenance court

`npm run verify` проверяет metadata, source receipts и generated checksums, но не пересобирает runtime byte-for-byte:

- `/Users/amir/Documents/projects/OneView/Makefile:155-164`
- `/Users/amir/Documents/projects/OneView/scripts/diagram-renderer/verify.mjs:83-97`

Поэтому согласованно изменённые generated bytes, metadata и checksums могут пройти без доказательства `reviewed source → shipped bytes`.

Соразмерная форма: когда меняются renderer inputs, lockfile или release candidate, чистый CI checkout выполняет `npm ci`, build и `git diff --exit-code` для tracked artifacts. Быстрый локальный verify остаётся быстрым. Дорогая пересборка не становится ритуалом каждого изменения, не затрагивающего renderer.

---

## P2/release. Evidence должен доказать verdict, а не размножить identity

`package-release-evidence.sh` хорошо связывает файлы с commit и hash, но signing job повторно проверяет оболочку receipt, а не family-specific verdict/schema:

- `/Users/amir/Documents/projects/OneView/scripts/package-release-evidence.sh:65-90`
- `/Users/amir/Documents/projects/OneView/scripts/package-release-evidence.sh:177-200`
- `/Users/amir/Documents/projects/OneView/.github/workflows/release.yml:65-71`

Первый court подаёт receipt с `passed=false`, отсутствующим verdict и чужим source SHA. Если signing всё равно начинается, существующий owner усиливается: packaging вызывает family verifier и требует минимальные `version`, `family`, `passed`, `sourceCommit` и hash реально упакованного corpus или budget.

Clean SHA и hashes фактических входов/выходов являются одной identity. Универсальная schema platform, tree hash до/после каждого измерения и новый environment passport появляются только после воспроизведённой неоднозначности, которую минимальный verifier не различает.

---

## P3. Ошибка должна сохранить код и фазу у существующего владельца

`PresentationInstrumentation` хранит signpost intervals:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/Model/PresentationInstrumentation.swift:3-27`

Presentation failure затем превращается в локализованную строку:

- `/Users/amir/Documents/projects/OneView/Sources/OneViewApplication/Model/ViewerCandidateLifecycle.swift:96-111`

Bridge уже имеет stable codes. Полезное малое изменение сохраняет code, family, phase и recovery outcome в существующем privacy-safe OSLog без пути и содержимого файла. Это позволяет восстановить причинную цепочку, не создавая telemetry service.

Экспортируемый diagnostics bundle получает владельца после первого support-сценария, где локального лога оказалось недостаточно и назван человек, который bundle читает. До этого bundle был бы интерфейсом без потребителя.

---

## Измеряемая стоимость. Тестовое доказательство сильно, но занимает около 13 минут

Проект имеет 673 теста, 98 native suites с отдельными HOME/TMP/cache и около 13 минут source gate. Найдены 46 локальных `waitUntil`, 172 `Task.sleep` и ожидания 250–800 ms:

- `/Users/amir/Documents/projects/OneView/scripts/run-test-gates.py:70-88`
- `/Users/amir/Documents/projects/OneView/scripts/run-test-gates.py:141-155`
- `/Users/amir/Documents/projects/OneView/scripts/run-test-gates.py:219-227`

Эти числа являются leads, а не доказательством flakes. Feedback budget измеряет wall time, CPU-minutes, first-run failure rate и число reruns, после которых тест неожиданно зеленеет. Первая гипотеза — цена запуска 98 SwiftPM suites; runner уже собирает один раз и использует `--skip-build`.

Три уровня сохраняют доказательство соразмерным:

- во время изменения запускается затронутый model court и один real-engine adapter;
- завершённый integration SHA проходит canonical source gate; `main` или nightly несёт всю family matrix, real AppKit/WebKit, TSan и performance trend;
- release tag несёт signing, notarization и настоящий update court.

Direct `.xctest` или CI sharding выбирается после профиля startup. Процессная изоляция сохраняется владельцам глобального AppKit/WebKit state. Ожидание переносится на receipt владельца там, где fixed sleep доказал flakiness; цель «объединить все 46 helpers» самостоятельной пользы не имеет.

---

## Рабочая гипотеза. Failure-path polling может тратить CPU и энергию

Current audited HEAD `1e9e400…` по-прежнему задаёт 119 повторов каждые 16 ms и на каждом вызывает CodeMirror measurement:

- `/Users/amir/Documents/projects/OneView/scripts/diagram-renderer/src/TextDocumentViewportLifecycle.js:3-4`
- `/Users/amir/Documents/projects/OneView/scripts/diagram-renderer/src/TextDocumentViewportLifecycle.js:166-175`

Это доказывает механизм, но не пользовательский ущерб. Один одинаковый workload измеряет measurement attempts, CPU time, wakeups после settlement и idle energy. Если versioned budget нарушен, geometry receipt или observer становится основным сигналом, а редкий bounded timer — watchdog. Если бюджет не нарушен, замена механизма не получает приоритет.

---

## Рабочая гипотеза. Неудачная финализация может удерживать предыдущий EditorState

Swift проглатывает `finalizeInstalled` через `try?`:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/UI/TextDocumentPresentationSurface.swift:258-278`

До finalize JS хранит `previous`, включая старый EditorState, diagram results и viewport:

- `/Users/amir/Documents/projects/OneView/scripts/diagram-renderer/src/TextDocumentTransactionLifecycle.js:45-66`
- `/Users/amir/Documents/projects/OneView/scripts/diagram-renderer/src/TextDocumentTransactionLifecycle.js:81-87`
- `/Users/amir/Documents/projects/OneView/scripts/diagram-renderer/src/TextDocumentTransactionLifecycle.js:155-171`
- `/Users/amir/Documents/projects/OneView/scripts/diagram-renderer/src/TextDocumentTransactionLifecycle.js:206-208`

Реальный finalize failure во время аудита не инъецировался. `ResourceBoundednessCourt` удерживает finalize и измеряет installed-document count, previous-state liveness, active timers и способность следующей замены завершиться.

Положительный результат требует observable idempotent cleanup и не больше одной повторной попытки с **новым bounded cleanup deadline**; уже истёкший deadline не переиспользуется. WebKit memory остаётся непрозрачной, поэтому общий memory budget не получает выдуманное число; суд читает структурную liveness и фактический settled delta.

---

# Низкий долг и ясность инструмента

- `README.md:87-93` всё ещё говорит Bridge v6. Он обновляется вместе с принятым v7 commit; отдельный regression gate для текста не нужен.
- `make release` notarizes, затем запускает `publish-release.sh --dry-run` (`Makefile:169-173`). Сначала один rehearsal должен показать, ошибается ли оператор. Имена targets меняются только если различают реально смешанные действия.
- Runbook начинается с rehearsal-derived happy path и восстановления фактически встреченной ошибки. Автоматические шаги остаются в скриптах; key rotation и редкие partial failures добавляются после появления соответствующей операции.
- Memory reservation owner заново сортирует waiter dictionary для каждого grant (`PresentationMemoryBudget+Reservations.swift:75-107`). Профиль сначала записывает максимальную глубину очереди, actor time и sort cost. FIFO получает приоритет только при нарушенном budget.

---

# Что сделано действительно хорошо

## 1. Presentation replacement имеет правильную причинную форму

`PresentationCandidateFactory` — один family switch. Candidate сначала готовится, затем commit передаёт владение. Committed surface остаётся видимым до готовности замены. Mount receipt отделяет публикацию модели от фактического появления native view.

Это сильнее обычного «поменяли enum и надеемся, что WebKit успел».

## 2. Форматные движки принадлежат своим нативным владельцам

PDFKit, WebKit, AVKit, QuickLook и raster playback не размазаны по SwiftUI. View монтирует уже существующий canvas, а controller владеет жизненным циклом движка.

## 3. Source admission и локальные ресурсы защищены серьёзно

Точные bytes и filesystem identity захватываются вместе. Локальные subordinate resources открываются через descriptor-safe путь с `openat(O_NOFOLLOW)`, проверкой regular/non-executable file и защитой от symlink swap:

- `/Users/amir/Documents/projects/OneView/Sources/OneView/Documents/EmbeddedDocumentResourceRoot.swift:70-105`
- `/Users/amir/Documents/projects/OneView/Sources/OneView/Documents/EmbeddedDocumentResourceRoot.swift:151-179`

## 4. Память — механизм, а не число

Process-wide budget различает visible work, warm neighbors и passive artifacts; pressure сначала отменяет менее важное. Native opaque engines и контролируемые bytes разведены явно. Это зрелая основа.

## 5. Concurrency contract силён

Swift 6.2, `strict-concurrency=complete`, warnings-as-errors, запрет `nonisolated(unsafe)`, manifest и evidence для `@unchecked Sendable` — высокий стандарт.

## 6. OneViewKit имеет малую публичную поверхность

`OneViewApplication` зависит от `OneView`, Sparkle остаётся только в executable target. Отдельный external consumer court доказывает, что библиотека не вытягивает updater/app внутрь клиента.

## 7. Release court богаче обычной упаковки

Скрипты умеют проверять exact commit, подпись вложенных Sparkle-компонентов, notarization, archive, appcast, реальное Sparkle update и публичные download surfaces. Механика сильная; ей нужна защищённая операционная дверь и полный набор секретов.

## 8. Legacy rename завершён чисто

В tracked non-Markdown исходниках нет `Imagen`. Заменённый бренд не поддерживается параллельным compatibility path.

---

# Инварианты, которые изменения должны усиливать

1. **Одна принятая файловая правда.** Имя, ordinal, chrome, window title, accessibility label, menu validation и файловая команда относятся к одному mount-accepted asset; published state без receipt ещё принадлежит handoff A.
2. **Атомарная замена.** При обычной замене, пока mount B не принят, A остаётся целым и интерактивным. Receipt одновременно переводит принятую поверхность и файловую правду на целый B. Успешный destructive Trash является явным исключением: accepted B сохраняется, known failure становится `.failed`, а непринятый successor публикует `.empty`, завершает owner-specific cleanup B₁ и только затем начинает B₂. Удалённый A больше не публикуется.
3. **Неподвижная камера.** Zoom сохраняет документную точку под указателем с ошибкой не больше одного физического пикселя и заканчивается commit либо точным rollback.
4. **Цельная файловая мутация.** Rename/Trash один раз возвращает `moved` или `removed`, после чего все существующие URL-владельцы согласованы.
5. **Ограниченный отказ.** Потерянный WebKit callback заканчивается известным состоянием за deadline, а следующее действие работает.
6. **Ограниченные ресурсы одной viewer session/surface.** В покое живёт одна active presentation; во время замены — committed и candidate. После settlement старый EditorState, timers и reservations этой транзакции освобождены. Budgeted warm/passive artifacts, другие окна и embedding consumers считаются своими владельцами и не уничтожаются этим правилом.
7. **Правдивый артефакт.** Установленное приложение происходит из одного clean SHA, подписано, notarized, запускается и действительно обновляется.

`SessionSnapshot`, новый module, observer, schema и GitHub rule являются возможными устройствами. Court охраняет инвариант, поэтому реализацию можно улучшать без переписывания доказательства.

# Шесть решающих courts

Это не шесть новых параллельных test systems. Это шесть смысловых владельцев, вокруг которых существующие тесты объединяются только при одинаковом различимом отказе. Court является именованным verdict, а не отдельным executable или последовательным CI job. Один запуск и один trace могут дать verdict нескольким courts. Новый court сначала входит в существующий canonical lane; отдельный gate появляется только при уникальной среде или privilege boundary.

## 1. `FileTruthCourt`

A принят mount receipt и виден, B удерживается управляемой continuation. Court отдельно завершает B failure, state commit до mount и accepted mount. Он читает имя, ordinal, window title, root accessibility label, menu validation и URL, фактически переданный file-action adapter. До accepted mount всё указывает на A, после receipt всё одновременно указывает на B.

Таблица `moved(A,A′)` удерживает B и доказывает: A′ сохраняет session identity, controller, reading/playback state и window fit; B не перезапускается; после B failure виден A′, после accepted mount B — B. Таблица `removed(A)` различает B pre-commit, committed-with-unconsumed-handoff, accepted и failed. Installed text B под cover A проходит barrier rollback до invalidation A; committed native B проходит handoff removal без повторной публикации A и без бесполезного candidate discard. В обеих ветках B₂ начинается только после cleanup, late commit игнорируется. В ту же parameterized таблицу входят filesystem failure, folder refresh и уход в новую browsing session во время команды. Catalog/current session меняются только при точном target, а URL-memory и Recent принимают успешный outcome всегда.

## 2. `AtomicReplacementCourt`

Один управляемый candidate проходит четыре смысловые точки: отказ до изменения renderer, отказ после install до acknowledgement, успешный commit и потеря cleanup после commit. Суд читает committed asset, mounted surface, exact-frame receipt, live candidate count и итог операции.

Generic candidate один раз доказывает общую phase machine. Для каждого отличающегося family adapter сохраняется существующий conformance case: подготовка не меняет committed surface, cancellation/failure переводится в общий typed outcome, retire освобождает владельца. Полная четырёхфазная матрица для каждого family не повторяется. Один настоящий WebKit adapter test доказывает перевод его bridge receipts в общую машину.

## 3. `TextViewportCourt`

Три real-WebKit сценария различают механизм:

- pointer round-trip через рост окна и detail zoom держит `anchorErrorPhysicalPx <= 1`;
- шесть zoom пересекают window/detail boundary с настоящим horizontal overflow;
- burst из быстрых событий публикует только последний viewport revision.

Детерминированная terminal-строка дважды отвергает pre-mutation `2×` plan, затем требует, чтобы Zoom Out от видимого `1×` запросил `0.8×`, а не скрытые `1.6×`. Lifetime-строка закрывает/инвалидирует text surface и доказывает освобождение weak window/WebView; она защищает weak-capture boundary, а не считает число retain/release.

Таблица held-callback содержит две смысловые точки: `beforeNativeMutation` доказывает bounded checkpoint/prepare и неизменность A; `afterNativeMutation` доказывает точный rollback native/CodeMirror и рабочий следующий zoom. Отдельный case на каждую bridge-функцию не создаётся. Профили данных нужны там, где меняется layout-механизм: wrapped Markdown, editable plain text и один unwrapped code profile.

## 4. `ResourceBoundednessCourt`

Большой A заменяется большим B внутри одной viewer session/surface. Court отдельно удерживает finalize и отдельно measurement completion. Held-finalize trace переиспользуется из `AtomicReplacementCourt`: тот же запуск доказывает committed B и освобождение previous state. Measurement case отдельно доказывает bounded timers и рабочую следующую замену. PR court читает детерминированные active/candidate counts и liveness; physical bytes принадлежат performance lane. Budgeted warm/passive artifacts и другие sessions не входят в эти counts.

## 5. `FamilyCapabilityMatrix`

По одному representative fixture принадлежит реальному движку: PDFKit, raster, AVKit, SVG/WebKit, text/WebKit и QuickLook fallback. Каждая строка выполняет `prepare → first exact frame → главное взаимодействие → retire`. Расширения одного parser profile проверяются catalog/parser unit test, а не отдельным окном для каждого suffix.

Existing suffix/family test объединяется с matrix только после доказательства, что он проходит тот же parser, readiness и interaction branch. Одинаковое расширение или похожий fixture само по себе эквивалентность не доказывает.

## 6. `ReleaseArtifactCourt`

На любом release SHA чистый checkout выполняет deterministic renderer rebuild и byte parity, упаковывает exact SHA с `sourceDirty=false`, проверяет signature/entitlements/notarization и запускает representative corpus. Role ветвит только реальный пользовательский путь: bootstrap доказывает fresh install/clean launch без predecessor, stable выполняет настоящее обновление с manifest-declared predecessor через Sparkle. Для первого stable predecessor является bootstrap prerelease, а не «previous stable». Recovery case делает bootstrap N RED и доказывает, что N+1 с новым build/SHA может стать exact predecessor без подмены N. В PR тот же provenance verdict запускается при изменении renderer source, lockfile, build configuration, metadata или tracked generated artifact. Secrets completeness и provenance являются preflight этого одного суда.

Существующий тест и его required status сохраняются, пока replacement court на одном clean SHA не воспроизвёл исторический RED либо не убил соответствующую намеренную mutation, не стал GREEN после исправления без rerun, не покрыл тот же failure set и OS/engine/profile boundary, не сохранил диагностическую точность/feedback time и не вошёл в canonical lane. Старый и новый путь сначала проходят side-by-side. Только после этого дублирующий тест или gate удаляется тем же либо следующим проверенным срезом.

# Порядок работы малыми вертикальными срезами

До доказанной side-by-side замены каждый срез проходит существующий canonical gate без сокращения suites. Exact court ускоряет диагностику, но не служит разрешением пропустить прежнее доказательство.

Критический путь выпуска: **0 → A → C → D**. Уже доказанные text failure/lifetime ветки входят в срез 0; условный опыт B начинается параллельно после clean baseline либо после D и не задерживает release, пока его held-callback fault не воспроизведён.

## Срез 0 — сделать current audited commit целиком зелёным

1. Создать отдельный clean worktree/branch ровно от `1e9e400…`; появившуюся после среза параллельную test/runtime WIP и чужой `проблемы.md` не переносить, не stash-ить и не менять.
2. Дважды отвергнуть pre-mutation zoom plan, вернуть terminal intent к последнему принятому scale receipt только для той же revision без нового pending intent; успешные floor/reverse/full-screen assertions сохранить.
3. Захватывать `window` weak во всех трёх text scaler closure и при invalidation заменять capability на `.inert`; deallocation court требует освобождения окна/WebView.
4. Исправить SVG window/viewport expectation через фактически принятый AppKit viewport и backing scale: допуск не больше одного физического пикселя, quadrant/aspect/revision assertions остаются, fixed sleep исчезает в пользу settlement receipt.
5. В application/staging text tests сравнивать с accepted floor/window/camera receipts: extra zoom-out не создаёт revision, round-trip сохраняет геометрию в одном физическом пикселе, remembered camera возвращает фактически clamped scroll. После разрыва scaler cycle повторить warm switch; сохранившийся timeout чинится в lifecycle, а не большей задержкой.
6. При изменении renderer artifacts выполнить clean rebuild и byte parity.
7. Пройти exact affected courts, format/lint и полный canonical `make verify` на clean SHA.

**Выход:** одна воспроизводимая зелёная база current HEAD. Следующий срез начинается с immutable green SHA.

## Срез A — вернуть одну файловую правду

1. Вычислять `visibleFileContext` из mount-accepted truth: `presentationHandoff.previousState` до receipt, иначе `viewer.state`; ordinal искать по session ID, затем по единственному URL.
2. Передавать context menu, validation, bottom bar, window title, root accessibility и file-action adapter; geometry/mount lifecycle остаётся на `state`.
3. Захватывать asset session, browsing session и source URL до `await`; после filesystem success всегда применять URL-memory/Recent outcome, а current viewer менять только при совпавшей target session.
4. При Rename сохранять B и retarget-ить A/handoff без повторного memory move. После Trash заново классифицировать B: accepted оставить, known failure опубликовать как `.failed`, отсутствие successor дать `.empty`. Только непринятый B публикует `.empty`: pre-commit B₁ завершает barrier rollback/discard, committed-handoff B₁ снимает handoff owner без публикации A и инвалидирует B там; затем invalidate A и не больше одного B₂.
5. Пройти `FileTruthCourt`, затем canonical gate среза.

**Выход:** команда действует на то, что человек видел при её запуске; rename сохраняет позицию и полезную подготовку B, Trash никогда не оставляет удалённый A, Open Recent остаётся живым.

## Параллельный условный опыт B — различить held-callback/compatibility risk

1. На текущем владельце удержать callback до и после native mutation.
2. Только при RED дать `TextDocumentViewportController` terminal budget с forward deadline и зарезервированным recovery slice; rollback получает отдельный bounded deadline, revision/typed receipt игнорируют late callback.
3. Отдельно удержать finalize; observable idempotent cleanup появляется только при доказанном retained state.
4. Прогнать публичный WebKit background API через существующие text/SVG appearance assertions; удалить KVC только при visual parity.

**Выход:** красный court получает малое исправление; зелёный court закрывает гипотезу без нового механизма. Этот опыт не блокирует current release, пока не воспроизведён held-callback пользовательский отказ или не изменился поддерживаемый OS/SDK contract. Уже доказанный double-rejection failure закрывается в срезе 0 независимо от результата B.

## Срез C — зафиксировать выбранные public-release risk contracts без потери продукта

1. Сохранить authored SVG JavaScript как функцию первого release только после существующего isolation court и нового heavy-script responsiveness/recovery case.
2. Записать явно принятый unsandboxed parser-risk contract и его triggers пересмотра.
3. Сохранить и усилить доказанные parser/network boundaries без новых prompts.
4. Зафиксировать минимальную solo release threat model: explicit owner promotion exact SHA; owner-session compromise пока вне scope.
5. При срабатывании trigger провести sandbox/independent-trust compatibility court до изменения пользовательского пути или ключевой границы.

Выбранный security contract добавляет assertions в `FamilyCapabilityMatrix` и packaged release journey, а не создаёт параллельную test system.

**Выход:** решение безопасности имеет владельца, принимаемое следствие и зелёный UX/isolation court. Функция не исчезает как побочный эффект hardening.

## Срез D — доказать один настоящий release

Это один release-срез, но не одна команда. Публичный bootstrap физически создаёт receipt/hash, без которого stable manifest ещё нельзя написать.

### D1 — доказать control plane

1. На clean SHA с bootstrap manifest перевести release на dispatch `main`, один `PROMOTION_SHA == origin/main`, manifest tag и resumable draft identity.
2. Заменить одноразовый bootstrap contract на монотонный `v0.9.0-bootstrap.N`; stable pin-ит один exact verified N. Mutation/recovery court делает первый attempt RED и принимает N+1.
3. Закрепить полными commit SHA все `uses:` внутри `release.yml`, включая непривилегированный gate, и проверить malformed receipts существующими family verifiers.
4. Атомарно перенести все восемь release inputs в `production-release`, ограничить Environment веткой `main` и удалить repo-level copies до первого privileged запуска.
5. Пройти canonical gate exact SHA. Если после него release source/bytes не меняются, этот же SHA становится bootstrap candidate; отдельный «ритуальный» commit не нужен.

### D2 — опубликовать bootstrap

1. Проверить восстановление offline backup Sparkle private key.
2. Manual promotion строит/sign/notarize exact green D1 SHA и держит очередной `v0.9.0-bootstrap.N` draft. Аутентифицированно скачать exact draft ZIP, выполнить clean install/launch с clean HOME/VM и сверить receipt.
3. Только после GREEN сделать bootstrap immutable; затем анонимно сверить public ZIP SHA-256/receipt и повторить launch как post-check. Любая source/byte правка создаёт новый SHA, следующий N/build и заново проходит D1 gate.

### D3 — доказать stable update

1. Только после public bootstrap receipt создать новый stable manifest/release notes: `v1.0.0`, build выше predecessor и exact `requiredPredecessor.archiveSHA256`.
2. Новый stable SHA полностью проходит canonical gate; bootstrap GREEN не переносится на него по доверию.
3. Manual promotion держит GitHub release draft, выполняет clean install/launch, затем открывает краткую, но доступную всему интернету public-canary Pages дверь и на этих exact bytes выполняет настоящий Sparkle update из установленного bootstrap.
4. При RED восстановить предыдущий Pages commit и не переиспользовать exposed identity. Только после GREEN сделать stable immutable; сразу затем анонимно сверить один ZIP SHA-256 на GitHub/Pages/update/latest surfaces и version/build/source receipt, Team ID, signature/code identity установленного app.

**Выход:** release не просто собран, а установлен и обновлён; обычный push/tag не открывает keys, promotion связан с exact SHA, а более сильная owner-compromise граница соответствует выбранной threat model.

## Срез E — улучшать только нарушенный budget

1. Измерить CI process startup, flake rate и CPU-minutes.
2. Измерить polling attempts/CPU/idle wakeups и reservation queue depth/sort time.
3. Извлечь один module seam только при доказанном consumer/import/build-cost.
4. Добавить diagnostics export только для названного support consumer.

**Выход:** direct `.xctest`, sharding, observer, FIFO, новый target или bundle появляется вместе с измеримым выигрышем и заменяет прежний путь.

# Приёмка без деградаций

Для смыслового исправления фиксируются fault replay, входы и защищаемый пользовательский инвариант. Host, toolchain, workload и baseline фиксируются, когда изменение заявляет latency, memory, CPU, energy или proof-lane improvement. Каждый срез измеряет метрики владельцев, которых он меняет; полный performance budget проходит один раз на `main` или release SHA.

Защищённые наблюдения:

- `coldFirstExactFrameMs`, `warmFirstExactFrameMs` и `replacementFirstExactFrameMs` по family owner;
- время, пока A остаётся интерактивным при подготовке B, и максимальная MainActor block;
- `viewportCommitMs`, `anchorErrorPhysicalPx` и `nativeRendererViewportErrorPhysicalPx`;
- baseline/peak/settled physical bytes, live presentation count и timer wakeups после settlement;
- wall time, CPU-minutes, first-run failure rate и rerun rate самого proof lane;
- количество дополнительных prompts/clicks в Finder/open/drag-and-drop/update journey.

File-truth изменение не повторяет cold rendering всех family owners. Viewport-срез защищает frame, camera, responsiveness и resource metrics. Security UX защищает число prompts/clicks. Release SHA один раз проверяет весь versioned budget.

Новый gate остаётся, когда ловит уникальный failure. Новый state остаётся, когда заменяет прежнего владельца. Новый prompt остаётся, когда без него невозможно сохранить выбранную security boundary. Так безопасность, архитектура и тесты платят за себя наблюдаемым следствием.

# Проверяемые критерии готовности release candidate

Release candidate цельный, когда одновременно доказаны исходы:

- File menu, имя, ordinal, window title и accessibility label всегда совпадают с URL последнего mount-accepted surface; state commit без receipt ещё остаётся A.
- Обычный slow/failed replacement оставляет A целым и интерактивным; accepted mount одновременно переводит всё на B. После успешного Trash удалённый A не публикуется: accepted B остаётся, known failure становится `.failed`, иначе `.empty` живёт до безопасного successor.
- Camera/zoom courts текущего механизма green и сохраняют точность до одного физического пикселя; terminal plan rejection возвращает intent к последнему принятому scale, а любой воспроизведённый held-callback fault заканчивается рабочим следующим вводом. Закрытый text surface освобождает окно и WebView.
- Один clean SHA проходит canonical source gate.
- Workflow берёт все release values только из `production-release`, pin-ит все `uses:` и подписывает один `PROMOTION_SHA == origin/main`.
- Обычный push/tag не открывает signing keys; promotion связан с exact SHA, а scope owner-session compromise записан честно.
- Тот же SHA реально подписан, notarized, опубликован, установлен и обновлён через Sparkle.
- Выбранные parser/SVG risk contracts записаны; packaged unsandboxed journey, SVG isolation и heavy-script recovery green.

Количество modules, rules, tests, schemas и страниц runbook не является критерием готовности.

---

# Фактические проверки аудита

| Проверка | Результат |
|---|---|
| `git diff --check` | PASS |
| Architecture self-test + actual gate | PASS |
| Isolated Swift runner self-test | PASS |
| Strict concurrency build, warnings-as-errors | PASS |
| Renderer verify | PASS на проверенном generated snapshot |
| SwiftFormat/SwiftLint | исторический moving WIP был RED; current CI прошёл pre-test gates |
| Full local `make test` | исторический dirty snapshot был RED на text viewport |
| Current focused floor/window suites | PASS локально 37/37; window suite ещё 4 isolated повтора, 68/68, и CI 17/17 |
| Current committed GitHub CI | FAIL: `OneViewApplicationLaunchIntegrationTests`, `SVGWindowMorphViewportIntegrationTests`, `TextPresentationStagingTests` (`33162467750`) |
| Text scale delta `13f17769… → 1e9e400…` | прочитана полностью; успешный floor/full-screen путь подтверждён, terminal intent и strong-window capture вынесены как P1/P2 |
| `origin/main` latest CI | PASS (`32794688312`) |
| Branch protection / rulesets | не настроены; это control option, а не самостоятельный verdict |
| Release Environment | не настроен; четыре repo-level secrets существуют, environment-scoped privileged store отсутствует |
| Release secret completeness | FAIL: отсутствуют четыре обязательных имени |
| Open PR / open issues / GitHub releases | 0 / 0 / 0 |
| Legacy `Imagen` в tracked non-Markdown source | 0 hits |
| Linear OneView project/issues | не найдены |

## Что аудит не доказывает

- Я не создавал exploit для parser/WebKit и не называю риск доказанной уязвимостью.
- Я не выполнял реальный release, notarization или публикацию.
- Я считаю прежний text camera fault закрытым в пределах прошедших current suites `1e9e400…`; double-rejection defect доказан логикой перехода, а held-callback после native mutation требует отдельной инъекции.
- Один параллельный viewport run дал `1.100945 px` при бюджете `1 px`, после чего тот же case прошёл 5/5 isolated повторов. Это свидетельство контекстной нестабильности test lane, а не доказанный отдельный product defect.
- Я не изменял рабочие файлы проекта, не коммитил и не отправлял чужой dirty tree.
