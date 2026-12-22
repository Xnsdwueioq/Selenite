// TimerCoreTests.swift
// FocusCoreTests

@testable import FocusCore
import Foundation
import Testing

struct TimerCoreTests {
  // MARK: - Фикстуры (детерминированные: фиксированное время + конфиг)

  static let now = Date(timeIntervalSince1970: 1_720_000_000)
  static let config = TimerConfig(
    sessionCount: 4,
    sessionDuration: 25, // в тестах трактуем как секунды — цифры удобные
    shortBreaksEnabled: true,
    shortBreakDuration: 30,
    longBreaksEnabled: true,
    longBreakDuration: 60,
  )

  /// Свежее состояние в простое.
  var idle: TimerState { TimerState(config: Self.config) }

  /// Работа №0 идёт, кусок открыт в `start`.
  func running(start: Date) -> TimerState {
    var state = idle
    state.phase = .work(index: 0)
    state.currentIntervalStart = start
    return state
  }

  /// Фиксированный id цикла — детерминизм вместо случайного `UUID()`.
  static let cycleID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

  /// Контекст с зафиксированными «сейчас» и фабрикой id.
  func ctx(_ now: Date = TimerCoreTests.now) -> TimerContext {
    TimerContext(now: now, makeID: { TimerCoreTests.cycleID })
  }

  // MARK: - start

  @Test func `start from idle enters work and opens interval`() {
    let (nextState, effects) = TimerCore.reduce(idle, .start, context: ctx(Self.now))

    #expect(nextState.phase == .work(index: 0))
    #expect(nextState.currentIntervalStart == Self.now) // кусок открыт «сейчас»
    #expect(nextState.workedIntervals.isEmpty) // закрытых кусков ещё нет
    #expect(!nextState.isPaused)
    // веер эффектов на старте
    #expect(effects.contains(.persistSnapshot(nextState)))
    #expect(effects.contains(.reloadWidgets))
    #expect(effects.contains(.pushToWatch(nextState)))
  }

  // MARK: - pause

  @Test func `pause closes interval and freezes remaining`() {
    let state = running(start: Self.now)
    let pauseAt = Self.now.addingTimeInterval(10) // поработали 10 сек

    let (nextState, effects) = TimerCore.reduce(state, .pause, context: ctx(pauseAt))

    #expect(nextState.currentIntervalStart == nil) // открытого куска больше нет
    #expect(nextState.isPaused)
    #expect(nextState.workedIntervals == [DateInterval(start: Self.now, end: pauseAt)])
    #expect(effects.contains(.cancelNotifications))

    // на паузе remaining заморожен: 25 − 10 = 15, независимо от now
    #expect(nextState.remaining(at: pauseAt.addingTimeInterval(9999)) == 15)
  }

  // MARK: - resume

  @Test func `resume opens new interval and pause is not counted`() {
    var paused = running(start: Self.now)
    paused.workedIntervals = [DateInterval(start: Self.now, end: Self.now.addingTimeInterval(10))]
    paused.currentIntervalStart = nil // на паузе
    #expect(paused.isPaused)

    let resumeAt = Self.now.addingTimeInterval(300) // вернулись через 5 минут паузы
    let (nextState, _) = TimerCore.reduce(paused, .resume, context: ctx(resumeAt))

    #expect(nextState.currentIntervalStart == resumeAt) // открыт новый кусок
    #expect(!nextState.isPaused)
    // пауза (5 мин) НЕ съела время фазы: отработано только 10 закрытых сек → осталось 15
    #expect(nextState.remaining(at: resumeAt) == 15)
  }

  // MARK: - перерыв тоже паузится и резюмится (проверка симметрии pause/resume)

  @Test func `short break can be paused and resumed`() {
    var breakState = idle
    breakState.phase = .shortBreak(afterIndex: 0)
    breakState.currentIntervalStart = Self.now

    let (paused, _) = TimerCore.reduce(breakState, .pause, context: ctx(Self.now.addingTimeInterval(5)))
    #expect(paused.isPaused)
    #expect(paused.currentIntervalStart == nil)

    let (resumed, _) = TimerCore.reduce(paused, .resume, context: ctx(Self.now.addingTimeInterval(100)))
    #expect(!resumed.isPaused)
    #expect(resumed.currentIntervalStart == Self.now.addingTimeInterval(100))
  }

  // MARK: - неподходящие события ничего не делают

  @Test func `pause from idle is no op`() {
    let (nextState, effects) = TimerCore.reduce(idle, .pause, context: ctx(Self.now))
    #expect(nextState == idle) // состояние не изменилось
    #expect(effects.isEmpty) // поручений нет
  }

  @Test func `resume while running is no op`() {
    let state = running(start: Self.now) // идёт, не на паузе
    let (nextState, effects) = TimerCore.reduce(state, .resume, context: ctx(Self.now.addingTimeInterval(5)))
    #expect(nextState == state)
    #expect(effects.isEmpty)
  }

  // MARK: - boundaryReached: переходы по границе фазы

  /// Ручной режим (умолчание): работа кончилась → ждём play перед следующей фазой.
  @Test func `work boundary manual goes to awaiting short break`() {
    let state = running(start: Self.now) // work(0) идёт
    let (nextState, _) = TimerCore.reduce(state, .boundaryReached, context: ctx(Self.now.addingTimeInterval(25)))

    #expect(nextState.phase == .awaiting(next: .shortBreak(afterIndex: 0)))
    #expect(nextState.completedIndices == [0])
    #expect(nextState.workedIntervals.isEmpty) // сброшены для следующей фазы
    #expect(nextState.currentIntervalStart == nil) // не тикаем, ждём play
  }

  // Авто-режим: работа кончилась → сразу стартует короткий перерыв.
  @Test func `work boundary auto starts short break`() {
    var cfg = Self.config
    cfg.autoAdvance = true
    var state = TimerState(config: cfg)
    state.phase = .work(index: 0)
    state.currentIntervalStart = Self.now
    let boundary = Self.now.addingTimeInterval(25)

    let (nextState, _) = TimerCore.reduce(state, .boundaryReached, context: ctx(boundary))

    #expect(nextState.phase == .shortBreak(afterIndex: 0))
    #expect(nextState.currentIntervalStart == boundary) // новый кусок открыт сразу
    #expect(nextState.workedIntervals.isEmpty)
  }

  /// Последняя сессия (index == sessionCount-1) → длинный перерыв.
  @Test func `last work boundary goes to long break`() {
    var state = idle
    state.phase = .work(index: 3) // sessionCount == 4 → последняя
    state.currentIntervalStart = Self.now
    let (nextState, _) = TimerCore.reduce(state, .boundaryReached, context: ctx(Self.now.addingTimeInterval(25)))

    #expect(nextState.phase == .awaiting(next: .longBreak))
    #expect(nextState.completedIndices.contains(3))
  }

  /// Короткий перерыв кончился → следующая работа.
  @Test func `short break boundary goes to next work`() {
    var state = idle
    state.phase = .shortBreak(afterIndex: 0)
    state.currentIntervalStart = Self.now
    let (nextState, _) = TimerCore.reduce(state, .boundaryReached, context: ctx(Self.now.addingTimeInterval(30)))

    #expect(nextState.phase == .awaiting(next: .work(index: 1)))
  }

  /// Длинный перерыв кончился → finished, БЕЗ открытия куска (фиксируем фикс longBreak).
  @Test func `long break boundary finishes without opening interval`() {
    var cfg = Self.config
    cfg.autoAdvance = true // даже в авто — не тикаем
    var state = TimerState(config: cfg)
    state.phase = .longBreak
    state.currentIntervalStart = Self.now
    let (nextState, _) = TimerCore.reduce(state, .boundaryReached, context: ctx(Self.now.addingTimeInterval(60)))

    #expect(nextState.phase == .finished)
    #expect(nextState.currentIntervalStart == nil) // терминальная фаза не тикает
    #expect(nextState.workedIntervals.isEmpty)
  }

  /// Последняя сессия + длинный перерыв выключен → сразу finished.
  @Test func `last work boundary finishes when long break disabled`() {
    var cfg = Self.config
    cfg.longBreaksEnabled = false
    var state = TimerState(config: cfg)
    state.phase = .work(index: 3)
    state.currentIntervalStart = Self.now
    let (nextState, _) = TimerCore.reduce(state, .boundaryReached, context: ctx(Self.now.addingTimeInterval(25)))

    #expect(nextState.phase == .finished)
    #expect(nextState.currentIntervalStart == nil)
  }

  // MARK: - skipForward: всегда в awaiting (autoAdvance игнорируется), индикатор заполняется

  /// Скип работы → ждём следующую фазу, текущая сессия помечена завершённой.
  @Test func `skip work goes to awaiting and marks session`() {
    let state = running(start: Self.now) // work(0) идёт
    let (nextState, _) = TimerCore.reduce(
      state,
      .skipForward(saveCurrent: false),
      context: ctx(Self.now.addingTimeInterval(5)),
    )

    #expect(nextState.phase == .awaiting(next: .shortBreak(afterIndex: 0)))
    #expect(nextState.completedIndices == [0]) // индикатор заполнен
    #expect(nextState.currentIntervalStart == nil) // не тикаем
    #expect(nextState.workedIntervals.isEmpty)
  }

  /// Скип работы даже при autoAdvance = true всё равно уходит в awaiting (не авто-стартует).
  @Test func `skip ignores auto advance`() {
    var cfg = Self.config
    cfg.autoAdvance = true
    var state = TimerState(config: cfg)
    state.phase = .work(index: 0)
    state.currentIntervalStart = Self.now

    let (nextState, _) = TimerCore.reduce(
      state,
      .skipForward(saveCurrent: false),
      context: ctx(Self.now.addingTimeInterval(5)),
    )

    #expect(nextState.phase == .awaiting(next: .shortBreak(afterIndex: 0)))
    #expect(nextState.currentIntervalStart == nil) // именно awaiting, а не запуск
  }

  /// Скип короткого перерыва → ждём следующую работу.
  @Test func `skip short break goes to awaiting next work`() {
    var state = idle
    state.phase = .shortBreak(afterIndex: 0)
    state.currentIntervalStart = Self.now
    let (nextState, _) = TimerCore.reduce(
      state,
      .skipForward(saveCurrent: false),
      context: ctx(Self.now.addingTimeInterval(5)),
    )

    #expect(nextState.phase == .awaiting(next: .work(index: 1)))
  }

  /// Скип последней работы (длинный перерыв выключен) → finished, без awaiting(next: .finished).
  @Test func `skip last work finishes when long break disabled`() {
    var cfg = Self.config
    cfg.longBreaksEnabled = false
    var state = TimerState(config: cfg)
    state.phase = .work(index: 3)
    state.currentIntervalStart = Self.now
    let (nextState, _) = TimerCore.reduce(
      state,
      .skipForward(saveCurrent: false),
      context: ctx(Self.now.addingTimeInterval(5)),
    )

    #expect(nextState.phase == .finished)
    #expect(nextState.currentIntervalStart == nil)
  }

  /// Скип из ожидания длинного перерыва → finished (а НЕ awaiting(next: .finished)) — фиксируем finished-guard.
  @Test func `skip from awaiting long break finishes`() {
    var state = idle
    state.phase = .awaiting(next: .longBreak)
    let (nextState, _) = TimerCore.reduce(state, .skipForward(saveCurrent: false), context: ctx(Self.now))

    #expect(nextState.phase == .finished)
  }

  /// Скип из ожидания работы помечает пропущенную сессию (её индекс, не index-1).
  @Test func `skip from awaiting work marks that session`() {
    var state = idle
    state.phase = .awaiting(next: .work(index: 2))
    state.completedIndices = [0, 1]
    let (nextState, _) = TimerCore.reduce(state, .skipForward(saveCurrent: false), context: ctx(Self.now))

    #expect(nextState.completedIndices == [0, 1, 2]) // помечена именно работа 2
    #expect(nextState.phase == .awaiting(next: .shortBreak(afterIndex: 2)))
  }

  // MARK: - edge-cases: одна сессия и выключенные перерывы

  /// idle + skip (обычный конфиг) → ждём короткий перерыв, сессия 0 помечена.
  @Test func `skip from idle goes to awaiting short break`() {
    let (nextState, _) = TimerCore.reduce(idle, .skipForward(saveCurrent: false), context: ctx(Self.now))
    #expect(nextState.phase == .awaiting(next: .shortBreak(afterIndex: 0)))
    #expect(nextState.completedIndices == [0])
  }

  /// Одна сессия + длинный перерыв ВКЛ: idle + skip → ждём длинный перерыв.
  @Test func `skip from idle single session goes to long break`() {
    var cfg = Self.config
    cfg.sessionCount = 1
    let (nextState, _) = TimerCore.reduce(
      TimerState(config: cfg),
      .skipForward(saveCurrent: false),
      context: ctx(Self.now),
    )
    #expect(nextState.phase == .awaiting(next: .longBreak))
    #expect(nextState.completedIndices == [0])
  }

  /// Одна сессия + длинный перерыв ВЫКЛ: idle + skip → сразу finished.
  @Test func `skip from idle single session no long break finishes`() {
    var cfg = Self.config
    cfg.sessionCount = 1
    cfg.longBreaksEnabled = false
    let (nextState, _) = TimerCore.reduce(
      TimerState(config: cfg),
      .skipForward(saveCurrent: false),
      context: ctx(Self.now),
    )
    #expect(nextState.phase == .finished)
    #expect(nextState.completedIndices == [0])
  }

  /// Короткие перерывы выключены: граница работы → сразу следующая работа (перерыв пропущен).
  @Test func `work boundary skips short break when disabled`() {
    var cfg = Self.config
    cfg.shortBreaksEnabled = false
    var state = TimerState(config: cfg)
    state.phase = .work(index: 0)
    state.currentIntervalStart = Self.now
    let (nextState, _) = TimerCore.reduce(state, .boundaryReached, context: ctx(Self.now.addingTimeInterval(25)))
    #expect(nextState.phase == .awaiting(next: .work(index: 1)))
  }

  /// Одна сессия: граница единственной работы → длинный перерыв.
  @Test func `single session work boundary goes to long break`() {
    var cfg = Self.config
    cfg.sessionCount = 1
    var state = TimerState(config: cfg)
    state.phase = .work(index: 0)
    state.currentIntervalStart = Self.now
    let (nextState, _) = TimerCore.reduce(state, .boundaryReached, context: ctx(Self.now.addingTimeInterval(25)))
    #expect(nextState.phase == .awaiting(next: .longBreak))
    #expect(nextState.completedIndices == [0])
  }

  // MARK: - restartCycle: выход из тупика в свежий цикл

  /// finished + restartCycle → чистый idle, настройки сохранены.
  @Test func `restart cycle from finished resets everything`() {
    var state = TimerState(config: Self.config)
    state.phase = .finished
    state.completedIndices = [0, 1, 2, 3]
    state.sessionTitle = "Эссе"
    state.workedIntervals = [DateInterval(start: Self.now, end: Self.now.addingTimeInterval(25))]

    let (nextState, effects) = TimerCore.reduce(state, .restartCycle(saveCurrent: false), context: ctx(Self.now))

    #expect(nextState.phase == .idle)
    #expect(nextState.completedIndices.isEmpty)
    #expect(nextState.sessionTitle == "Selenite")
    #expect(nextState.workedIntervals.isEmpty)
    #expect(nextState.currentIntervalStart == nil)
    #expect(nextState.config == Self.config) // настройки не сбрасываются
    #expect(effects.contains(.cancelNotifications))
  }

  /// Рестарт из середины цикла (идущей работы) тоже даёт чистый idle.
  @Test func `restart cycle from running work resets`() {
    let state = running(start: Self.now) // work(0) идёт
    let (nextState, _) = TimerCore.reduce(state, .restartCycle(saveCurrent: false), context: ctx(Self.now))
    #expect(nextState.phase == .idle)
    #expect(nextState.currentIntervalStart == nil)
    #expect(nextState.completedIndices.isEmpty)
  }

  /// finished + skipForward → свежий idle нового цикла (UI прячет остальные кнопки в finished).
  @Test func `skip forward from finished resets to fresh idle`() {
    var state = TimerState(config: Self.config)
    state.phase = .finished
    state.completedIndices = [0, 1, 2, 3]

    let (nextState, effects) = TimerCore.reduce(state, .skipForward(saveCurrent: true), context: ctx(Self.now))

    #expect(nextState.phase == .idle)
    #expect(nextState.completedIndices.isEmpty)
    #expect(nextState.config == Self.config)
    #expect(effects.contains(.cancelNotifications))
  }

  // MARK: - skipBackward: рестарт текущей / шаг назад / no-op

  /// Идущая работа → рестарт текущей (awaiting той же), попытка отброшена, прогресс не тронут.
  @Test func `skip back from running work restarts current`() {
    var state = idle
    state.phase = .work(index: 2)
    state.currentIntervalStart = Self.now
    state.completedIndices = [0, 1]
    let (nextState, _) = TimerCore.reduce(
      state,
      .skipBackward(saveCurrent: false),
      context: ctx(Self.now.addingTimeInterval(10)),
    )

    #expect(nextState.phase == .awaiting(next: .work(index: 2))) // та же сессия, ждём play
    #expect(nextState.currentIntervalStart == nil)
    #expect(nextState.workedIntervals.isEmpty) // текущая попытка отброшена
    #expect(nextState.completedIndices == [0, 1]) // прогресс не меняется
  }

  /// Идущий короткий перерыв → рестарт текущего перерыва.
  @Test func `skip back from running short break restarts current`() {
    var state = idle
    state.phase = .shortBreak(afterIndex: 1)
    state.currentIntervalStart = Self.now
    let (nextState, _) = TimerCore.reduce(
      state,
      .skipBackward(saveCurrent: false),
      context: ctx(Self.now.addingTimeInterval(5)),
    )
    #expect(nextState.phase == .awaiting(next: .shortBreak(afterIndex: 1)))
    #expect(nextState.currentIntervalStart == nil)
  }

  /// Идущий длинный перерыв → рестарт текущего.
  @Test func `skip back from running long break restarts current`() {
    var state = idle
    state.phase = .longBreak
    state.currentIntervalStart = Self.now
    let (nextState, _) = TimerCore.reduce(
      state,
      .skipBackward(saveCurrent: false),
      context: ctx(Self.now.addingTimeInterval(5)),
    )
    #expect(nextState.phase == .awaiting(next: .longBreak))
  }

  // awaiting(next: work) → шаг назад на предыдущий перерыв; work-индекс НЕ снимаем (возвращаемся к перерыву).
  @Test func `skip back from awaiting work goes to previous break`() {
    var state = idle
    state.phase = .awaiting(next: .work(index: 1))
    state.completedIndices = [0]
    let (nextState, _) = TimerCore.reduce(state, .skipBackward(saveCurrent: false), context: ctx(Self.now))
    #expect(nextState.phase == .awaiting(next: .shortBreak(afterIndex: 0)))
    #expect(nextState.completedIndices == [0])
  }

  // awaiting(next: shortBreak) → шаг назад на работу; её индекс снимается (будем переделывать).
  @Test func `skip back from awaiting break goes to work and unmarks`() {
    var state = idle
    state.phase = .awaiting(next: .shortBreak(afterIndex: 0))
    state.completedIndices = [0]
    let (nextState, _) = TimerCore.reduce(state, .skipBackward(saveCurrent: false), context: ctx(Self.now))
    #expect(nextState.phase == .awaiting(next: .work(index: 0)))
    #expect(nextState.completedIndices.isEmpty) // work 0 снята с индикатора
  }

  /// Короткие перерывы выключены: awaiting(next: work) → шаг назад прямо на предыдущую работу.
  @Test func `skip back no short breaks steps between work`() {
    var cfg = Self.config
    cfg.shortBreaksEnabled = false
    var state = TimerState(config: cfg)
    state.phase = .awaiting(next: .work(index: 2))
    state.completedIndices = [0, 1]
    let (nextState, _) = TimerCore.reduce(state, .skipBackward(saveCurrent: false), context: ctx(Self.now))
    #expect(nextState.phase == .awaiting(next: .work(index: 1)))
    #expect(nextState.completedIndices == [0]) // work 1 снята
  }

  // awaiting(next: longBreak) → шаг назад на последнюю работу, её индекс снимается.
  @Test func `skip back from awaiting long break goes to last work`() {
    var state = idle
    state.phase = .awaiting(next: .longBreak)
    state.completedIndices = [0, 1, 2, 3]
    let (nextState, _) = TimerCore.reduce(state, .skipBackward(saveCurrent: false), context: ctx(Self.now))
    #expect(nextState.phase == .awaiting(next: .work(index: 3)))
    #expect(nextState.completedIndices == [0, 1, 2]) // work 3 снята
  }

  // Край: awaiting(next: work(0)) → предыдущей нет (nil) → no-op.
  @Test func `skip back from awaiting first work is no op`() {
    var state = idle
    state.phase = .awaiting(next: .work(index: 0))
    let (nextState, effects) = TimerCore.reduce(state, .skipBackward(saveCurrent: false), context: ctx(Self.now))
    #expect(nextState == state)
    #expect(effects.isEmpty)
  }

  /// idle + skipBackward → no-op.
  @Test func `skip back from idle is no op`() {
    let (nextState, effects) = TimerCore.reduce(idle, .skipBackward(saveCurrent: false), context: ctx(Self.now))
    #expect(nextState == idle)
    #expect(effects.isEmpty)
  }

  /// finished + skipBackward → no-op.
  @Test func `skip back from finished is no op`() {
    var state = idle
    state.phase = .finished
    let (nextState, effects) = TimerCore.reduce(state, .skipBackward(saveCurrent: false), context: ctx(Self.now))
    #expect(nextState == state)
    #expect(effects.isEmpty)
  }

  // MARK: - cycleID: рождается на старте цикла, живёт весь цикл

  /// start из idle чеканит новый cycleID (детерминированно из контекста).
  @Test func `start mints cycle ID`() {
    let (nextState, _) = TimerCore.reduce(idle, .start, context: ctx())
    #expect(nextState.cycleID == Self.cycleID)
  }

  /// cycleID не меняется на границе фазы — вся цепочка одного цикла несёт один id.
  @Test func `cycle ID survives boundary`() {
    let (started, _) = TimerCore.reduce(idle, .start, context: ctx())
    let (afterBoundary, _) = TimerCore.reduce(started, .boundaryReached, context: ctx(Self.now.addingTimeInterval(25)))
    #expect(afterBoundary.cycleID == Self.cycleID)
  }

  /// restartCycle обнуляет cycleID — следующий start отчеканит новый.
  @Test func `restart cycle clears cycle ID`() {
    let (started, _) = TimerCore.reduce(idle, .start, context: ctx())
    let (restarted, _) = TimerCore.reduce(started, .restartCycle(saveCurrent: false), context: ctx())
    #expect(restarted.cycleID == nil)
  }

  /// Достаёт `CompletedSession` из эффекта `.saveCompleted`, если он есть.
  private func savedSession(in effects: [TimerEffect]) -> CompletedSession? {
    for effect in effects {
      if case let .saveCompleted(session) = effect { return session }
    }
    return nil
  }

  /// Фабрика РАЗНЫХ id по очереди — чтобы отличить «отчеканен на старте»
  /// от «отчеканен заново при сохранении». (`@unchecked` — тест однопоточный.)
  private final class SequentialIDs: @unchecked Sendable {
    private let ids: [UUID]
    private var nextIndex = 0
    init(_ ids: [UUID]) { self.ids = ids }
    func next() -> UUID {
      defer { nextIndex += 1 }
      return ids[Swift.min(nextIndex, ids.count - 1)]
    }
  }

  /// ГЛАВНЫЙ инвариант: две завершённые сессии ОДНОГО цикла несут один cycleID —
  /// тот, что отчеканен на старте. Фабрика отдаёт РАЗНЫЕ id, поэтому баг
  /// `context.makeID()` вместо `state.cycleID` дал бы двум сессиям разные id → красный.
  @Test func `sessions of same cycle share cycle ID`() throws {
    let idA = try #require(UUID(uuidString: "00000000-0000-0000-0000-0000000000AA"))
    let idB = try #require(UUID(uuidString: "00000000-0000-0000-0000-0000000000BB"))
    let idC = try #require(UUID(uuidString: "00000000-0000-0000-0000-0000000000CC"))
    let gen = SequentialIDs([idA, idB, idC])
    func c(_ now: Date) -> TimerContext {
      TimerContext(now: now, makeID: { gen.next() })
    }

    // start → work(0); cycleID чеканится ЕДИНОЖДЫ здесь → idA
    let (started, _) = TimerCore.reduce(idle, .start, context: c(Self.now))
    // граница work(0) → первая сессия
    let (afterFirstSession, firstSessionEffects) = TimerCore.reduce(
      started,
      .boundaryReached,
      context: c(Self.now.addingTimeInterval(25)),
    )
    // play → перерыв идёт (awaiting+start id НЕ чеканит)
    let (runningBreak, _) = TimerCore.reduce(afterFirstSession, .start, context: c(Self.now.addingTimeInterval(25)))
    // граница перерыва → work(1) ожидает (перерыв сессию НЕ замораживает)
    let (afterBreak, _) = TimerCore.reduce(runningBreak, .boundaryReached, context: c(Self.now.addingTimeInterval(55)))
    // play → work(1) идёт
    let (runningSecondSession, _) = TimerCore.reduce(afterBreak, .start, context: c(Self.now.addingTimeInterval(55)))
    // граница work(1) → вторая сессия
    let (_, secondSessionEffects) = TimerCore.reduce(
      runningSecondSession,
      .boundaryReached,
      context: c(Self.now.addingTimeInterval(80)),
    )

    let first = savedSession(in: firstSessionEffects)
    let second = savedSession(in: secondSessionEffects)

    #expect(first?.cycleID == idA) // id со старта, не заново
    #expect(second?.cycleID == idA)
    #expect(first?.cycleID == second?.cycleID) // один цикл — один id
    #expect(first?.sessionIndex == 0)
    #expect(second?.sessionIndex == 1)
  }
}
