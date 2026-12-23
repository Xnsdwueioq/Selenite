# Контракт истории V0

История открывается из главного экрана через NavigationStack. Список использует
стандартные List, Section, searchable и экран деталей. Заголовок дня показывает
сумму всех подходящих сессий этого дня. Дата определяется по началу сессии.
Фильтр даты отдельный от текста поиска. В деталях доступны переименование и
удаление с подтверждением. См. [правила выборки](HISTORY_AND_STATISTICS.md).

Общие типы располагаются в HistoryTypes.swift в приложении. API LocalStore имеет
синхронные изолированные актором реализации, TimerEngine — асинхронные на
MainActor. Оба предоставляют одинаковые входы и выходы.

```swift
history(_ query: HistoryQuery) -> HistoryPage
sessionRecord(id: SessionID) -> SessionRecord?
recentTitles(matching search: String, limit: Int) -> RecentTitles
renameSession(id: SessionID, expectedVersion: Int64, title: String?) -> Int64
deleteSession(id: SessionID, expectedVersion: Int64) -> Int64
```

Все методы throws. Вызовы записи возвращают общую версию истории.
Устаревшая версия записи даёт versionConflict, исчезнувшая запись —
sessionMissing. Следующая страница передаёт expectedRevision первой
страницы. Если версия изменилась, возвращается historyChanged и UI
начинает заново. Offset относится к отфильтрованным результатам.
Сессии отсортированы по startedAt и ключу ID по убыванию. Недавние названия
ищутся по endedAt, сравниваются Unicode-ключом DisciplineName, показывают
актуальное написание. Общая версия TimerEngine.historyRevision растёт
монотонно при записи таймера и изменениях истории. SwiftData-объекты
не пересекают границу актора.

Имена компонентов: SessionHistoryView() для списка и деталей,
TimerMainView для ссылки и подсказок. Подсказки живут только рядом
с редактируемым полем, выбор заполняет текущий черновик, а подтверждение
использует существующие правила ввода названия.
