import 'assistant_protocol.dart';

/// One assistant conversation: its history and the unsent draft.
class AssistantConversation {
  final turns = <AssistantTurn>[];
  String draft = '';

  bool get isEmpty => turns.isEmpty && draft.isEmpty;

  void clear() {
    turns.clear();
    draft = '';
  }
}

/// Assistant conversations by server profile, kept only in memory for the
/// life of the app (never written to disk), so leaving the assistant to
/// reconnect in Servers does not lose them and each server has its own.
class AssistantSessions {
  final _byProfile = <String, AssistantConversation>{};

  AssistantConversation forProfile(String profileId) =>
      _byProfile.putIfAbsent(profileId, AssistantConversation.new);
}
