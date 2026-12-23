import 'package:flutter/foundation.dart';

import '../domain/copilot_models.dart';
import 'copilot_service.dart';

/// The owner's exchange with the copilot about one agent session. It lives in
/// memory for the app's lifetime (never on disk), so closing and reopening
/// the panel, or a request still running when the panel closes, keeps the
/// conversation.
class CopilotConversation extends ChangeNotifier {
  CopilotConversation._();

  static final Map<String, CopilotConversation> _open = {};

  static CopilotConversation forTarget(CopilotTarget target) =>
      _open.putIfAbsent(
          '${target.serverId}/${target.sessionName}', CopilotConversation._);

  @visibleForTesting
  static void resetAll() => _open.clear();

  final List<CopilotMessage> _messages = [];
  final Set<String> _sent = {};
  bool _busy = false;
  bool _sending = false;
  String? _error;

  List<CopilotMessage> get messages => List.unmodifiable(_messages);
  bool get busy => _busy;
  bool get sending => _sending;
  String? get error => _error;

  /// Whether option [option] of message [index] was already sent.
  bool wasSent(int index, [int option = 0]) => _sent.contains('$index/$option');

  Future<void> ask(
      CopilotService service, CopilotTarget target, String request) async {
    final text = request.trim();
    if (_busy || text.isEmpty) return;
    final history = List<CopilotMessage>.of(_messages);
    _messages.add(CopilotMessage(CopilotRole.owner, text));
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      _messages.add(await service.ask(target, history, text));
    } on CopilotFailure catch (failure) {
      _error = copilotFailureMessage(failure);
    } catch (_) {
      _error = copilotFailureMessage(
          const CopilotFailure(CopilotFailureKind.badReply));
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Asks again after a failure, without repeating the owner's message.
  Future<void> retry(CopilotService service, CopilotTarget target) async {
    if (_busy || _messages.isEmpty) return;
    final last = _messages.last;
    if (last.role != CopilotRole.owner) return;
    _messages.removeLast();
    await ask(service, target, last.text);
  }

  /// Sends [prompt] (possibly edited by the owner) for option [option] of
  /// message [index]. Returns null on success, or the message to show.
  Future<String?> send(
      CopilotService service, CopilotTarget target, int index, String prompt,
      {int option = 0}) async {
    if (_sending) return null;
    _sending = true;
    notifyListeners();
    try {
      await service.sendToAgent(target, prompt);
      _sent.add('$index/$option');
      return null;
    } on CopilotFailure catch (failure) {
      return copilotFailureMessage(failure);
    } catch (_) {
      return copilotFailureMessage(
          const CopilotFailure(CopilotFailureKind.sendFailed));
    } finally {
      _sending = false;
      notifyListeners();
    }
  }

  void clear() {
    if (_busy) return;
    _messages.clear();
    _sent.clear();
    _error = null;
    notifyListeners();
  }
}
