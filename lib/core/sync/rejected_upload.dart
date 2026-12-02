/// A saved class/date the backend refused to record, with the backend's reason
/// (for example "Attendance cannot be marked today").
///
/// The marks stay on the device. They are sent again when the teacher re-saves
/// the class or taps Sync now in Settings.
class RejectedUpload {
  const RejectedUpload({
    required this.levelId,
    required this.className,
    required this.date,
    required this.message,
  });

  final String levelId;

  /// The class name from the cached class list, or [levelId] when the class is
  /// no longer cached.
  final String className;

  /// `yyyy-MM-dd`.
  final String date;

  /// The backend's message.
  final String message;
}
