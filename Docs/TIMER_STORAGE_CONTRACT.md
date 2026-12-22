# Контракт ядра, движка и записи V0

Опирается на [правила таймера](TIMER.md), [модели](MODELS.md) и
[гарантии записи](ARCHITECTURE.md). Этот контракт задаёт Swift-интерфейсы
для первых двух этапов [плана перехода](MIGRATION.md).

## FocusCore

Публичные доменные значения `Sendable, Equatable`. Значения для записи
`Codable`, инварианты проверяются при создании и при декодировании.
Числа фаз начинаются с единицы. Даты в публичном API — `Date`,
длительности — секунды `TimeInterval`. При вводе округляем до ближайшей
миллисекунды, а арифметику и сериализацию времени ведём в целых
миллисекундах. Неконечные, непредставимые значения и переполнение
отклоняем. Технический предел — 1000 занятий на цикл и абсолютная
величина времени до 2⁵¹ миллисекунд. Границы сравниваем после приведения к общей точности.

```swift
enum Phase { case work(number: Int), shortBreak(afterNumber: Int), longBreak }
enum CyclePosition {
  case ready(Phase)
  case running(Attempt, intervalStartedAt: Date)
  case paused(Attempt, pausedSince: Date)
}
struct TimerConfig {
  init(sessionCount: Int, sessionDuration: TimeInterval,
       shortBreaksEnabled: Bool, shortBreakDuration: TimeInterval,
       longBreaksEnabled: Bool, longBreakDuration: TimeInterval) throws
}
struct SessionDraft { init(title: String? = nil) }
struct WorkInterval { init(start: Date, end: Date) throws }
struct ResumedPause { init(pausedAt: Date, resumedAt: Date) throws }
struct Attempt {
  init(phase: Phase, startedAt: Date, closedActiveSpans: [WorkInterval] = [],
       resumedPauses: [ResumedPause] = []) throws
}
struct Cycle {
  init(id: UUID, plan: TimerConfig, position: CyclePosition,
       skippedWorkNumbers: Set<Int> = []) throws
}
struct TimerState {
  init(defaults: TimerConfig, autoAdvance: Bool = false,
       draft: SessionDraft = SessionDraft(), cycle: Cycle? = nil)
}
struct TimerSnapshot { init(revision: Int64, state: TimerState) throws }
enum SessionID { case timer(cycleID: UUID, number: Int) }
enum SessionCompletion { case natural, finishedEarly, cycleEnded }
struct Session {
  init(id: SessionID, title: String?, startedAt: Date, endedAt: Date,
       completion: SessionCompletion, work: [WorkInterval], pauses: [ResumedPause]) throws
}
```

Поля этих значений доступны для чтения под именами параметров.
Длительности участников проверяются независимо от их флагов. Проекции
`TimerState.currentBoundaryDate: Date?` и
`TimerState.remaining(at: Date) -> TimeInterval` доступны приложению.
Ноль в отрезке активности отбрасывается. При мгновенном Resume
нулевой промежуток тоже не добавляется в список пауз. Начало
отсчёта и паузы нормализуется в цикле. Допустимое завершение на паузе
может содержать только часть всей попытки в метриках работы.

```swift
enum TimerTitleEdit { case set(String), clear }
enum TimerEvent {
  case start, pause, resume, cancel, finishEarly, skipWork, skipBreak, endCycle, updateTitle
  case setAutoAdvance(Bool)
  case updateDefaults(TimerConfig)
}
struct TimerCommand {
  init(event: TimerEvent, expectedRevision: Int64, titleEdit: TimerTitleEdit? = nil)
}
struct TimerContext {
  init(now: Date, appActiveSince: Date?, makeID: @escaping @Sendable () -> UUID)
}
enum TimerDisposition { case accepted, reconciled, stale, unavailable, invalidTime }
enum TimerEffect {
  case commitTimer(expectedRevision: Int64, nextState: TimerState, sessions: [Session])
  case replaceNotifications([PhaseBoundary])
}
struct Transition { let disposition: TimerDisposition; let effects: [TimerEffect] }
struct PhaseBoundary {
  init(endingPhase: Phase, completionAt: Date, nextPhase: Phase?, cycleID: UUID)
}
TimerCore.reduce(_ snapshot: TimerSnapshot, _ command: TimerCommand?,
                 context: TimerContext) -> Transition
TimerCore.notificationPlan(for state: TimerState) -> [PhaseBoundary]
```

Сверка всегда предшествует команде. Смена позиции на границе делает команду
устаревшей. Ошибка времени оставляет подтверждённое состояние. При переводе
часов назад Cancel может отбросить активную попытку с правильной версией.
Эффект записи при изменении идёт первым, использует исходную версию
и включает все новые сессии по порядку. План содержит максимум одну границу.
Замена плана может быть пустой и отменять расписание. Сверка отдельно
вызывается при запуске, активации и восстановлении разрешения.

## Selenite

Один экземпляр `LocalStore` сериализует запись. Контракт хранилища нужен
для тестов движка и принимается через существующую точку подмены записи.

```swift
nonisolated struct TimerReceipt: Sendable, Equatable {
  let snapshot: TimerSnapshot
  let historyRevision: Int64
}
nonisolated enum TimerStoreError: Error, Sendable, Equatable {
  case revisionConflict
  case duplicateSession
  case legacyContainerUnavailable
  case legacyReadFailed
  case unsupportedLegacyVersion
  case invalidLegacySnapshot
  case invalidStoredData
}
nonisolated protocol TimerStoring: Sendable {
  func load(initialState: TimerState) async throws -> TimerReceipt
  func commitTimer(expectedRevision: Int64, nextState: TimerState,
                   sessions: [Session]) async throws -> TimerReceipt
}
```

`LocalStore` использует `ModelActor` с синхронными изолированными
реализациями этих методов. Открывается через
`LocalStore.open(inMemory: Bool = false, legacyURL: @escaping @Sendable () throws -> URL?, makeID: @escaping @Sendable () -> UUID) throws -> LocalStore`.
`nil` от поставщика URL означает, что источник импорта отсутствует.
Недоступный App Group в приложении выражается ошибкой. Первый load
атомарно записывает начальный или импортированный снимок с версией 0,
версию истории 0 и отметку импорта. После этого источник больше не читается.
Ошибки чтения и импорта сохраняют исходный файл. Начать заново после
ошибки импорта позволяет явный вызов
`LocalStore.startFresh(initialState:) throws -> TimerReceipt`, допустимый
только пока база не инициализирована. Он не удаляет старый файл.
Фаза истории пока предоставляет проверяемое сохранение сессий и
`LocalStore.session(id: SessionID) throws -> Session?`. Запросы, изменения
истории и интерфейс будут отдельными этапами.

Успешный commit увеличивает версию таймера один раз. Версия истории
увеличивается один раз на непустой пакет. Дубликаты внутри пакета или в базе,
конфликт версии и ошибки записи отклоняют весь переход. Любые ошибки
SwiftData передаются движку. Контекст принадлежит только хранилищу.

`TimerEngine` принимает `send(_ command: TimerCommand)`, `reconcile()`
и `retry()`, все возвращают `CommandResult` асинхронно. Движок публикует
снимок только после подтверждения, очередь команд переживает отмену
вызывающей задачи. Повтор записи использует неизменённый переход.
При конфликте движок перечитывает данные и сверяет время, не повторяя
устаревшую команду. Контекст времени создаётся с моментом вызова команды,
а непрерывная активность отслеживается общей фазой сцен. Обработка
уведомлений идёт в отдельной последовательной очереди после публикации;
новый план заменяет ожидающий, в том числе когда он пустой.
