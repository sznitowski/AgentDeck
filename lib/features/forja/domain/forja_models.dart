/// Records of Forja's API (`/api/v1`). Parsing is strict on what the app uses
/// and ignores everything else, so a newer Forja keeps working.
library;

typedef Json = Map<String, dynamic>;

T _field<T>(Json json, String key) {
  final value = json[key];
  if (value is T) return value;
  throw FormatException('Unexpected value for $key');
}

DateTime _date(Json json, String key) =>
    DateTime.parse(_field<String>(json, key));

DateTime? _optionalDate(Json json, String key) {
  final value = json[key];
  return value is String ? DateTime.tryParse(value) : null;
}

class ForjaProject {
  const ForjaProject({
    required this.id,
    required this.name,
    this.description = '',
    this.kind = 'site',
  });

  factory ForjaProject.fromJson(Json json) => ForjaProject(
        id: _field(json, 'id'),
        name: _field(json, 'name'),
        description: json['description'] as String? ?? '',
        kind: json['kind'] as String? ?? 'site',
      );

  final String id;
  final String name;
  final String description;

  /// `landing`, `site` or `app`.
  final String kind;

  String get kindLabel => switch (kind) {
        'landing' => 'Landing',
        'site' => 'Sitio',
        'app' => 'Aplicación',
        _ => kind,
      };
}

class ForjaTemplate {
  const ForjaTemplate({
    required this.id,
    required this.name,
    this.description = '',
    this.kind = 'site',
  });

  factory ForjaTemplate.fromJson(Json json) => ForjaTemplate(
        id: _field(json, 'id'),
        name: _field(json, 'name'),
        description: json['description'] as String? ?? '',
        kind: json['kind'] as String? ?? 'site',
      );

  final String id;
  final String name;
  final String description;
  final String kind;
}

enum ForjaSourceType { blank, template, project, git }

/// What a new project starts from.
class ForjaSource {
  const ForjaSource.blank()
      : type = ForjaSourceType.blank,
        id = null,
        url = null;
  const ForjaSource.template(String this.id)
      : type = ForjaSourceType.template,
        url = null;
  const ForjaSource.project(String this.id)
      : type = ForjaSourceType.project,
        url = null;
  const ForjaSource.git(String this.url)
      : type = ForjaSourceType.git,
        id = null;

  final ForjaSourceType type;
  final String? id;
  final String? url;

  Json toJson() => {
        'type': type.name,
        if (id != null) 'id': id,
        if (url != null) 'url': url,
      };
}

/// An agent Forja can run.
class ForjaRunner {
  const ForjaRunner({
    required this.id,
    required this.name,
    this.description = '',
    this.available = true,
    this.unavailableReason,
  });

  factory ForjaRunner.fromJson(Json json) => ForjaRunner(
        id: _field(json, 'id'),
        name: _field(json, 'name'),
        description: json['description'] as String? ?? '',
        available: json['available'] as bool? ?? false,
        unavailableReason: json['unavailableReason'] as String?,
      );

  /// The simulated agent: it writes a sample page, not what it is asked.
  static const testId = 'fake';

  final String id;
  final String name;
  final String description;
  final bool available;
  final String? unavailableReason;
}

enum ForjaTaskStatus {
  queued,
  running,
  succeeded,
  failed,
  cancelled;

  bool get isActive => this == queued || this == running;
}

class ForjaTask {
  const ForjaTask({
    required this.id,
    required this.projectId,
    required this.goal,
    required this.runner,
    required this.status,
    required this.createdAt,
    this.inspiration = '',
    this.progress = 0,
    this.summary,
    this.error,
    this.hasChanges = false,
    this.revertedAt,
  });

  factory ForjaTask.fromJson(Json json) => ForjaTask(
        id: _field(json, 'id'),
        projectId: _field(json, 'projectId'),
        goal: _field(json, 'goal'),
        runner: _field(json, 'runner'),
        status: ForjaTaskStatus.values.asNameMap()[json['status']] ??
            (throw const FormatException('Unexpected task status')),
        createdAt: _date(json, 'createdAt'),
        inspiration: json['inspiration'] as String? ?? '',
        progress: (json['progress'] as num?)?.round() ?? 0,
        summary: json['summary'] as String?,
        error: json['error'] as String?,
        hasChanges: json['hasChanges'] as bool? ?? false,
        revertedAt: _optionalDate(json, 'revertedAt'),
      );

  final String id;
  final String projectId;
  final String goal;
  final String runner;
  final ForjaTaskStatus status;
  final DateTime createdAt;
  final String inspiration;

  /// 0 to 100. Agents that cannot estimate it stay at 0.
  final int progress;
  final String? summary;
  final String? error;
  final bool hasChanges;

  /// When the project was put back as it was before this task.
  final DateTime? revertedAt;

  ForjaTask withProgress(int value) => ForjaTask(
        id: id,
        projectId: projectId,
        goal: goal,
        runner: runner,
        status: status,
        createdAt: createdAt,
        inspiration: inspiration,
        progress: value,
        summary: summary,
        error: error,
        hasChanges: hasChanges,
        revertedAt: revertedAt,
      );
}

/// One entry of Forja's event log. [id] grows and works as a cursor.
class ForjaEvent {
  const ForjaEvent({
    required this.id,
    required this.type,
    this.projectId,
    this.taskId,
    this.data = const {},
  });

  factory ForjaEvent.fromJson(Json json) => ForjaEvent(
        id: _field(json, 'id'),
        type: _field(json, 'type'),
        projectId: json['projectId'] as String?,
        taskId: json['taskId'] as String?,
        data: json['data'] is Json ? json['data'] as Json : const {},
      );

  final int id;
  final String type;
  final String? projectId;
  final String? taskId;
  final Json data;

  int? get progress => type == 'task.progress' && data['progress'] is num
      ? (data['progress'] as num).round()
      : null;
}

/// The preview of a project, or what is published of it.
class ForjaSite {
  const ForjaSite({required this.state, this.error});

  factory ForjaSite.fromJson(Json json) => ForjaSite(
      state: json['state'] as String, error: json['error'] as String?);

  /// `stopped`, `starting`, `running` or `failed`.
  final String state;
  final String? error;
  bool get isRunning => state == 'running';
}

/// Which of a project's sites, with Forja's names.
enum ForjaTarget { preview, live }

class ForjaDiff {
  const ForjaDiff({required this.diff, this.truncated = false});

  factory ForjaDiff.fromJson(Json json) => ForjaDiff(
        diff: _field(json, 'diff'),
        truncated: json['truncated'] as bool? ?? false,
      );

  final String diff;
  final bool truncated;
}
