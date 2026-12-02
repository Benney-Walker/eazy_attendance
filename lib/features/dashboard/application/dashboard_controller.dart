import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/core_providers.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/utils/date_utils.dart';
import '../data/data_providers.dart';
import '../data/level_models.dart';

class DashboardState {
  const DashboardState({
    this.classes = const [],
    this.selectedClassId,
    required this.date,
    this.loadingClasses = true,
    this.offlineNotice = false,
    this.classesError,
  });

  final List<LevelModel> classes;
  final String? selectedClassId;
  final String date;
  final bool loadingClasses;
  final bool offlineNotice;

  /// The backend's message when it refused the class list (e.g. "Institution
  /// has no class yet"); null otherwise.
  final String? classesError;

  bool get hasSelection =>
      selectedClassId != null && selectedClassId!.isNotEmpty;

  DashboardState copyWith({
    List<LevelModel>? classes,
    String? selectedClassId,
    String? date,
    bool? loadingClasses,
    bool? offlineNotice,
    String? classesError,
  }) {
    return DashboardState(
      classes: classes ?? this.classes,
      selectedClassId: selectedClassId ?? this.selectedClassId,
      date: date ?? this.date,
      loadingClasses: loadingClasses ?? this.loadingClasses,
      offlineNotice: offlineNotice ?? this.offlineNotice,
      classesError: classesError ?? this.classesError,
    );
  }
}

const _prefSelectedClass = 'selected_level_id';
const _prefSelectedDate = 'selected_date';

/// Auto-dispose: the dashboard lives inside HomeShell, which is torn down on
/// sign-out, so the next sign-in rebuilds this from scratch instead of showing
/// the previous teacher's classes.
class DashboardController extends AutoDisposeAsyncNotifier<DashboardState> {
  @override
  Future<DashboardState> build() async {
    final db = ref.read(appDatabaseProvider);
    final repo = ref.read(levelsRepositoryProvider);

    // Restore prior selection.
    final savedClass = await db.getPref(_prefSelectedClass);
    final savedDate = await db.getPref(_prefSelectedDate);
    final date = (savedDate != null && savedDate.isNotEmpty)
        ? savedDate
        : todayIso();

    // Show cached classes immediately.
    final cached = await repo.getCached();

    var result = DashboardState(
      classes: cached,
      selectedClassId: _validSelection(savedClass, cached),
      date: date,
      loadingClasses: cached.isEmpty, // only "loading" if nothing to show yet
    );

    // Refresh from the network. The cache stands in only when the server
    // can't be reached.
    try {
      final fresh = await repo.refresh();
      result = result.copyWith(
        classes: fresh,
        selectedClassId: _validSelection(result.selectedClassId, fresh),
        loadingClasses: false,
        offlineNotice: false,
      );
    } on NetworkException {
      result = result.copyWith(
        loadingClasses: false,
        offlineNotice: cached.isNotEmpty,
      );
    } on ApiException catch (e) {
      // The backend refused the list: show its message, not the cached classes
      // it contradicts.
      result = DashboardState(
        classes: const [],
        date: date,
        loadingClasses: false,
        classesError: e.message,
      );
    }

    return result;
  }

  /// Keep a selection only if it still exists in the available classes.
  String? _validSelection(String? id, List<LevelModel> classes) {
    if (id == null || id.isEmpty) return null;
    return classes.any((c) => c.id == id) ? id : null;
  }

  Future<void> selectClass(String? classId) async {
    final current = state.valueOrNull;
    if (current == null) return;
    state = AsyncData(current.copyWith(selectedClassId: classId));
    if (classId != null && classId.isNotEmpty) {
      await ref.read(appDatabaseProvider).setPref(_prefSelectedClass, classId);
    }
  }

  Future<void> selectDate(DateTime date) async {
    final current = state.valueOrNull;
    if (current == null) return;
    final iso = toIsoDate(date);
    state = AsyncData(current.copyWith(date: iso));
    await ref.read(appDatabaseProvider).setPref(_prefSelectedDate, iso);
  }
}

final dashboardControllerProvider =
    AsyncNotifierProvider.autoDispose<DashboardController, DashboardState>(
        DashboardController.new);
