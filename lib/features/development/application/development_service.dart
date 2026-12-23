import 'dart:convert';

import '../../connections/application/ssh_connection_service.dart';
import '../../connections/domain/ssh_models.dart';
import '../../copilot/domain/copilot_models.dart';
import '../../tmux/domain/tmux_models.dart';
import '../domain/agent_dialog.dart';
import '../domain/development_models.dart';

/// Pause for the agent to redraw after a key, before the screen is read
/// again.
const devRedrawDelay = Duration(milliseconds: 350);

/// Python 3 program, sent on stdin to `python3 - list` or
/// `python3 - observe <tmux session>`, that reads agent sessions for the
/// Desarrollo tab. `list` prints the AgentDeck tmux sessions that run an
/// agent: `ad_agent_*` sessions and `ad_*` shells where Claude Code runs.
/// `observe` prints the session's screen and, for Claude Code, its status
/// and recent conversation. Claude Code records each interactive session in
/// `~/.claude/sessions/<pid>.json` (its `tmux` field is
/// `<session>:@<window>.%<pane>`) and the conversation in
/// `~/.claude/projects/<cwd with non-alphanumerics as ->/<sessionId>.jsonl`.
/// Only `.json` files are opened in `sessions`; output stays under the SSH
/// output limit. Exit code 2 means a bad request, 3 a missing session.
const developmentProgram = r'''
import glob, json, os, re, subprocess, sys

NAME = re.compile(r"^(ad_[a-f0-9]{16}|ad_agent_[A-Za-z0-9_-]{4,64})$")
HOME = os.path.expanduser("~")
BUDGET = 56000
SKIP = ("<command-", "<local-command", "<system-reminder", "<bash-", "Caveat:")


def stamp(data):
    value = data.get("updatedAt", 0)
    return value if isinstance(value, (int, float)) else 0


def alive(path):
    pid = os.path.basename(path)[:-5]
    if not pid.isdigit() or not os.path.isdir("/proc"):
        return True
    return os.path.isdir("/proc/" + pid)


def claude_sessions():
    found = {}
    for path in glob.glob(os.path.join(HOME, ".claude", "sessions", "*.json")):
        try:
            with open(path, encoding="utf-8") as handle:
                data = json.load(handle)
        except Exception:
            continue
        if not isinstance(data, dict) or not alive(path):
            continue
        name = str(data.get("tmux", "")).split(":", 1)[0]
        if not NAME.match(name):
            continue
        if name not in found or stamp(data) > stamp(found[name]):
            found[name] = data
    return found


def tmux(*args):
    result = subprocess.run(["tmux"] + list(args), stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, timeout=8)
    return result.returncode, result.stdout.decode("utf-8", "replace")


def number(text):
    try:
        return int(text)
    except Exception:
        return 0


def status(info):
    return str(info.get("status", ""))[:20]


def list_sessions():
    code, out = tmux("list-sessions", "-F",
                     "#{session_name}\t#{session_path}\t#{session_activity}\t#{session_attached}")
    claude = claude_sessions()
    rows = []
    for line in (out.splitlines() if code == 0 else []):
        parts = line.split("\t")
        if len(parts) != 4 or not NAME.match(parts[0]):
            continue
        info = claude.get(parts[0])
        if info is None and not parts[0].startswith("ad_agent_"):
            continue
        row = {"name": parts[0], "path": parts[1][:1024],
               "activity": number(parts[2]), "attached": number(parts[3])}
        if info is not None:
            row["status"] = status(info) or "unknown"
            cwd = str(info.get("cwd", ""))
            if cwd.startswith("/"):
                row["cwd"] = cwd[:1024]
        rows.append(row)
    sys.stdout.write(json.dumps({"sessions": rows[:100]}, ensure_ascii=False))


def clip(text, limit):
    text = str(text).strip()
    if limit < 1000:
        text = " ".join(text.split())
    return text if len(text) <= limit else text[:limit] + "..."


def transcript(info):
    sid = str(info.get("sessionId", ""))
    if not re.fullmatch(r"[A-Za-z0-9-]{8,64}", sid):
        return [], None
    folder = re.sub(r"[^A-Za-z0-9]", "-", str(info.get("cwd", "")))
    path = os.path.join(HOME, ".claude", "projects", folder, sid + ".jsonl")
    if not os.path.isfile(path):
        found = glob.glob(os.path.join(HOME, ".claude", "projects", "*", sid + ".jsonl"))
        if not found:
            return [], None
        path = found[0]
    size = os.path.getsize(path)
    with open(path, "rb") as handle:
        if size > 2000000:
            handle.seek(size - 2000000)
            handle.readline()
        raw = handle.read().decode("utf-8", "replace")
    entries = []
    turn = None
    for line in raw.splitlines():
        try:
            entry = json.loads(line)
        except Exception:
            continue
        if not isinstance(entry, dict) or entry.get("type") not in ("user", "assistant"):
            continue
        if entry.get("isMeta") or entry.get("isSidechain"):
            continue
        message = entry.get("message")
        content = message.get("content") if isinstance(message, dict) else None
        if isinstance(content, str):
            content = [{"type": "text", "text": content}]
        if not isinstance(content, list):
            continue
        who = "owner" if entry.get("type") == "user" else "agent"
        for part in content:
            if not isinstance(part, dict):
                continue
            kind = part.get("type")
            if kind == "text":
                text = str(part.get("text", "")).strip()
                if text and not text.startswith(SKIP):
                    entries.append({"k": who, "t": clip(text, 4000)})
            elif kind == "tool_use":
                args = part.get("input")
                detail = ""
                if isinstance(args, dict):
                    for key in ("command", "file_path", "path", "pattern", "url", "description"):
                        if args.get(key):
                            detail = args[key]
                            break
                entries.append({"k": "tool", "n": clip(part.get("name", "?"), 60),
                                "t": clip(detail, 300)})
            elif kind == "tool_result":
                result = part.get("content")
                if isinstance(result, list):
                    result = " ".join(str(item.get("text", "")) for item in result
                                      if isinstance(item, dict))
                entries.append({"k": "error" if part.get("is_error") else "result",
                                "t": clip(result or "", 400)})
        uid = str(entry.get("uuid", ""))
        if uid:
            turn = uid[:64]
    return entries[-80:], turn


def observe(name):
    if not NAME.match(name):
        sys.exit(2)
    code, out = tmux("capture-pane", "-p", "-J", "-t", "=" + name + ":", "-S", "-80")
    if code != 0:
        sys.exit(3)
    lines = out.split("\n")
    while lines and not lines[-1].strip():
        lines.pop()
    screen = "\n".join(line.rstrip() for line in lines)
    if len(screen) > 8000:
        screen = screen[-8000:]
        screen = screen[screen.find("\n") + 1:] if "\n" in screen[:400] else screen
    data = {"screen": screen}
    info = claude_sessions().get(name)
    if info is not None:
        data["status"] = status(info) or "unknown"
        entries, turn = transcript(info)
        data["entries"] = entries
        if turn:
            data["turn"] = turn
    text = json.dumps(data, ensure_ascii=False)
    while len(text.encode("utf-8")) > BUDGET and data.get("entries"):
        data["entries"] = data["entries"][max(1, len(data["entries"]) // 4):]
        text = json.dumps(data, ensure_ascii=False)
    sys.stdout.write(text)


mode = sys.argv[1] if len(sys.argv) > 1 else ""
if mode == "list":
    list_sessions()
elif mode == "observe" and len(sys.argv) > 2:
    observe(sys.argv[2])
else:
    sys.exit(2)
''';

/// Reads agent sessions on the connected server for the Desarrollo tab and
/// answers an agent's question with the arrow keys and Enter, only when the
/// owner taps a choice.
class DevelopmentService {
  DevelopmentService({
    required this.connection,
    Future<void> Function(Duration)? delay,
  }) : _delay = delay ?? Future<void>.delayed;

  final SshConnectionService connection;
  final Future<void> Function(Duration) _delay;

  void _checkServer(String serverId) {
    if (connection.connectedProfileId != serverId) {
      throw const DevFailure(DevFailureKind.disconnected);
    }
  }

  void _checkTarget(CopilotTarget target) {
    _checkServer(target.serverId);
    if (!validTmuxName(target.sessionName)) {
      throw const DevFailure(DevFailureKind.sessionGone);
    }
  }

  Future<Map<String, dynamic>> _program(List<String> arguments) async {
    final RemoteCommandResult result;
    try {
      result = await connection.runRemoteCommandWithInput(
          ['python3', '-', ...arguments], utf8.encode(developmentProgram),
          timeout: const Duration(seconds: 20));
    } on SshFailure {
      throw const DevFailure(DevFailureKind.disconnected);
    }
    if (result.exitCode == 127) throw const DevFailure(DevFailureKind.noPython);
    if (result.exitCode == 3) {
      throw const DevFailure(DevFailureKind.sessionGone);
    }
    if (result.exitCode != 0) throw const DevFailure(DevFailureKind.badReply);
    try {
      final decoded = jsonDecode(result.stdout);
      if (decoded is Map<String, dynamic>) return decoded;
    } on FormatException {
      // Falls through to the failure below.
    }
    throw const DevFailure(DevFailureKind.badReply);
  }

  /// Agent sessions on [serverId], most recently active first.
  Future<List<DevSessionInfo>> listSessions(String serverId) async {
    _checkServer(serverId);
    final reply = await _program(['list']);
    final rows = reply['sessions'];
    if (rows is! List) throw const DevFailure(DevFailureKind.badReply);
    final sessions = <DevSessionInfo>[];
    for (final row in rows) {
      if (row is! Map) continue;
      final name = row['name'];
      if (name is! String || !validTmuxName(name)) continue;
      final cwd = row['cwd'];
      final path = row['path'];
      final folder = cwd is String && validWorkingDirectory(cwd)
          ? cwd
          : path is String
              ? path
              : '';
      final status = row['status'];
      final activity = row['activity'];
      final attached = row['attached'];
      sessions.add(DevSessionInfo(
        name: name,
        path: folder,
        providerId: status is String ? 'claude' : providerOfSession(name),
        claudeStatus: status is String ? status : null,
        activityAt: activity is int && activity > 0
            ? DateTime.fromMillisecondsSinceEpoch(activity * 1000, isUtc: true)
            : null,
        attachedClients: attached is int ? attached : 0,
      ));
    }
    sessions.sort((a, b) =>
        (b.activityAt ?? DateTime(0)).compareTo(a.activityAt ?? DateTime(0)));
    return sessions;
  }

  /// The agent's screen, status and recent conversation.
  Future<DevObservation> observe(CopilotTarget target) async {
    _checkTarget(target);
    return parseObservation(await _program(['observe', target.sessionName]));
  }

  /// Answers the agent's question with option [option] of [dialog]: checks
  /// that the agent still shows that question, moves the selection with the
  /// arrow keys, checks that it landed on the option, and only then presses
  /// Enter. Digits are never sent: in some prompts a digit confirms at once.
  Future<void> answerDialog(
      CopilotTarget target, AgentDialog dialog, int option) async {
    _checkTarget(target);
    if (option < 0 || option >= dialog.options.length) {
      throw const DevFailure(DevFailureKind.dialogChanged);
    }
    final pane = '=${target.sessionName}:';
    try {
      final current = await _readDialog(pane);
      if (current == null || current.signature != dialog.signature) {
        throw const DevFailure(DevFailureKind.dialogChanged);
      }
      final moves = option - current.selected;
      if (moves != 0) {
        _expectSent(await connection.runRemoteCommand([
          'tmux',
          'send-keys',
          '-t',
          pane,
          for (var i = 0; i < moves.abs(); i++) moves > 0 ? 'Down' : 'Up',
        ]));
        var landed = false;
        for (var attempt = 0; attempt < 3 && !landed; attempt++) {
          await _delay(devRedrawDelay);
          final after = await _readDialog(pane);
          if (after == null || after.signature != dialog.signature) {
            throw const DevFailure(DevFailureKind.selectFailed);
          }
          landed = after.selected == option;
        }
        if (!landed) throw const DevFailure(DevFailureKind.selectFailed);
      }
      _expectSent(await connection
          .runRemoteCommand(['tmux', 'send-keys', '-t', pane, 'Enter']));
    } on SshFailure {
      throw const DevFailure(DevFailureKind.disconnected);
    }
  }

  /// Presses Escape to stop the agent's current work, as Claude Code's "esc
  /// to interrupt" offers. Refused when the agent shows a question, where
  /// Escape would answer it, or does not look busy.
  Future<void> interrupt(CopilotTarget target) async {
    _checkTarget(target);
    final pane = '=${target.sessionName}:';
    try {
      final observation = await observe(target);
      if (observation.state != DevAgentState.working) {
        throw const DevFailure(DevFailureKind.notWorking);
      }
      _expectSent(await connection
          .runRemoteCommand(['tmux', 'send-keys', '-t', pane, 'Escape']));
    } on SshFailure {
      throw const DevFailure(DevFailureKind.disconnected);
    }
  }

  Future<AgentDialog?> _readDialog(String pane) async {
    final screen = await connection
        .runRemoteCommand(['tmux', 'capture-pane', '-p', '-J', '-t', pane]);
    if (screen.exitCode != 0) {
      throw const DevFailure(DevFailureKind.sessionGone);
    }
    return parseAgentDialog(screen.stdout);
  }

  static void _expectSent(RemoteCommandResult result) {
    if (result.exitCode != 0) throw const DevFailure(DevFailureKind.sendFailed);
  }
}

/// Provider id from an agent session name, `ad_agent_<provider>_…`.
String providerOfSession(String name) {
  if (!name.startsWith('ad_agent_')) return 'generic';
  final rest = name.substring('ad_agent_'.length);
  final cut = rest.indexOf('_');
  return cut <= 0 ? 'generic' : rest.substring(0, cut);
}

/// Name shown for a provider id.
String providerLabel(String providerId) => switch (providerId) {
      'claude' => 'Claude Code',
      'codex' => 'OpenAI Codex',
      'opencode' => 'OpenCode',
      'antigravity' => 'Antigravity',
      'fake-agent' => 'Agente de prueba',
      _ => 'Agente',
    };

/// Builds a [DevObservation] from the `observe` reply.
DevObservation parseObservation(Map<String, dynamic> reply) {
  final screen = reply['screen'];
  if (screen is! String) throw const DevFailure(DevFailureKind.badReply);
  final status = reply['status'];
  final turn = reply['turn'];
  final rows = reply['entries'];
  final entries = <DevFeedEntry>[];
  if (rows is List) {
    for (final row in rows) {
      if (row is! Map) continue;
      final text = row['t'];
      final kind = switch (row['k']) {
        'owner' => DevFeedKind.owner,
        'agent' => DevFeedKind.agent,
        'tool' => DevFeedKind.tool,
        'result' => DevFeedKind.result,
        'error' => DevFeedKind.error,
        _ => null,
      };
      if (kind == null || text is! String) continue;
      final name = row['n'];
      entries
          .add(DevFeedEntry(kind, text, title: name is String ? name : null));
    }
  }
  return DevObservation(
    screen: screen,
    claudeStatus: status is String ? status : null,
    entries: entries,
    turnKey: turn is String ? turn : null,
    dialog: parseAgentDialog(screen),
  );
}
