import 'dart:async';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../core/domain/agents.dart';
import '../core/domain/remote_contracts.dart';
import '../core/infrastructure/json_file_store.dart';
import '../features/agents/application/agent_coordinator.dart';
import '../features/agents/infrastructure/file_agent_instance_repository.dart';
import '../features/connections/application/ssh_connection_service.dart';
import '../features/connections/domain/ssh_models.dart';
import '../features/connections/infrastructure/dart_ssh_transport.dart';
import '../features/connections/infrastructure/file_known_host_repository.dart';
import '../features/connections/infrastructure/platform_secure_credential_store.dart';
import '../features/forja/application/forja_service.dart';
import '../features/forja/infrastructure/file_forja_address_repository.dart';
import '../features/forja/infrastructure/http_forja_api.dart';
import '../features/notifications/application/notification_coordinator.dart';
import '../features/notifications/application/push_registration_service.dart';
import '../features/notifications/application/push_relay_pairing_service.dart';
import '../features/notifications/domain/relay_config_repository.dart';
import '../features/notifications/infrastructure/file_relay_config_repository.dart';
import '../features/notifications/domain/companion_cursor_repository.dart';
import '../features/notifications/domain/event_repository.dart';
import '../features/notifications/domain/remote_companion_client.dart';
import '../features/notifications/infrastructure/file_companion_cursor_repository.dart';
import '../features/notifications/infrastructure/file_event_repository.dart';
import '../features/notifications/infrastructure/ssh_companion_client.dart';
import '../features/panel_sync/application/panel_sync_service.dart';
import '../features/panel_sync/domain/panel_sync_repositories.dart';
import '../features/panel_sync/infrastructure/file_panel_sync_repositories.dart';
import '../features/panel_sync/infrastructure/http_panel_client.dart';
import '../features/projects/domain/project_profile_repository.dart';
import '../features/projects/infrastructure/file_project_profile_repository.dart';
import '../features/servers/domain/server_profile_repository.dart';
import '../features/servers/infrastructure/file_server_profile_repository.dart';
import '../features/tmux/domain/tmux_models.dart';
import '../features/tmux/infrastructure/file_tmux_session_repository.dart';
import '../features/transfer/application/transfer_service.dart';

import '../core/domain/installation_identity.dart';
import '../core/infrastructure/file_installation_identity_repository.dart';
import '../features/notifications/domain/push_device_registration.dart';
import '../features/notifications/domain/push_notification_service.dart';
import '../features/notifications/domain/push_relay_client.dart';
import '../features/notifications/infrastructure/file_push_registration_repository.dart';
import '../features/notifications/infrastructure/http_push_relay_client.dart';
import '../features/notifications/infrastructure/method_channel_push_notification_service.dart';
import '../features/notifications/infrastructure/push_notification_service_impl.dart';

class AgentDeckServices {
  AgentDeckServices._({
    required this.profiles,
    required this.projects,
    required this.credentials,
    required this.knownHosts,
    required this.tmuxReferences,
    required this.instances,
    required this.events,
    required this.notifications,
    required this.connection,
    required this.agents,
    required this.companionCursors,
    required this.companionClient,
    required this.installationIdentity,
    required this.pushRegistrations,
    required this.pushService,
    required this.pushRelayClient,
    required this.pushRelayPairing,
    required this.relayConfig,
    required this.pushRegistration,
    required this.panelSync,
    required this.transfer,
    required this.forja,
  });

  final ServerProfileRepository profiles;
  final ProjectProfileRepository projects;
  final SecureCredentialStore credentials;
  final KnownHostRepository knownHosts;
  final TmuxSessionRepository tmuxReferences;
  final AgentInstanceRepository instances;
  final EventRepository events;
  final NotificationCoordinator notifications;
  final SshConnectionService connection;
  final AgentCoordinator agents;
  final CompanionCursorRepository companionCursors;
  final RemoteCompanionClient companionClient;
  final InstallationIdentityRepository installationIdentity;
  final PushRegistrationRepository pushRegistrations;
  final PushNotificationService pushService;
  final PushRelayClient pushRelayClient;
  final PushRelayPairingService pushRelayPairing;
  final RelayConfigRepository relayConfig;
  final PushRegistrationService pushRegistration;
  final PanelSyncService panelSync;
  final TransferService transfer;
  final ForjaService forja;

  final _pushReady = Completer<void>();

  /// Once it is known whether a notification tap launched the app.
  Future<void> get pushReady => _pushReady.future;

  static Future<AgentDeckServices> bootstrap({
    Directory? directory,
    SecretValueBackend? secretBackend,
    SshTransport? transport,
    PushNotificationService? pushNotificationService,
    PushRelayClient? pushRelay,
    RelayConfigRepository? relayConfigRepository,
    PanelClient? panelClient,
    ServerProfileRepository? serverProfileRepository,
    ProjectProfileRepository? projectProfileRepository,
    KnownHostRepository? knownHostRepository,
    AgentInstanceRepository? agentInstanceRepository,
    ForjaApiFactory? forjaApi,
  }) async {
    final root = directory ?? await getApplicationSupportDirectory();
    final profiles = serverProfileRepository ??
        FileServerProfileRepository(JsonFileStore(File(
            '${root.path}${Platform.pathSeparator}agentdeck_profiles.json')));
    final projects = projectProfileRepository ??
        FileProjectProfileRepository(JsonFileStore(File(
            '${root.path}${Platform.pathSeparator}agentdeck_projects.json')));
    final fileHosts = knownHostRepository == null
        ? FileKnownHostRepository(JsonFileStore(File(
            '${root.path}${Platform.pathSeparator}agentdeck_known_hosts.json')))
        : null;
    final KnownHostRepository hosts = knownHostRepository ?? fileHosts!;
    final tmuxReferences = FileTmuxSessionRepository(JsonFileStore(File(
        '${root.path}${Platform.pathSeparator}agentdeck_tmux_references.json')));
    final instances = agentInstanceRepository ??
        FileAgentInstanceRepository(JsonFileStore(File(
            '${root.path}${Platform.pathSeparator}agentdeck_agent_instances.json')));
    final events = FileEventRepository(JsonFileStore(
        File('${root.path}${Platform.pathSeparator}agentdeck_events.json')));
    final companionCursors = FileCompanionCursorRepository(JsonFileStore(File(
        '${root.path}${Platform.pathSeparator}agentdeck_companion_cursors.json')));
    final installationIdentity = FileInstallationIdentityRepository(
        JsonFileStore(File(
            '${root.path}${Platform.pathSeparator}agentdeck_installation.json')));
    final pushRegistrations = FilePushRegistrationRepository(JsonFileStore(File(
        '${root.path}${Platform.pathSeparator}agentdeck_push_registration.json')));
    final relayConfig = relayConfigRepository ??
        FileRelayConfigRepository(JsonFileStore(File(
            '${root.path}${Platform.pathSeparator}agentdeck_push_relay_config.json')));
    final panelLinks = FilePanelLinkRepository(JsonFileStore(File(
        '${root.path}${Platform.pathSeparator}agentdeck_panel_links.json')));
    final panelConnections = FilePanelConnectionRepository(JsonFileStore(File(
        '${root.path}${Platform.pathSeparator}agentdeck_panel_connection.json')));
    final forjaAddress = FileForjaAddressRepository(JsonFileStore(
        File('${root.path}${Platform.pathSeparator}agentdeck_forja.json')));
    final credentials = PlatformSecureCredentialStore(secretBackend ??
        const FlutterSecureStorageBackend(FlutterSecureStorage(
          iOptions: IOSOptions(
            accessibility: KeychainAccessibility.unlocked_this_device,
            synchronizable: false,
          ),
        )));

    // Fail closed on corrupt/unsupported local data. Never silently reset trust.
    await profiles.all();
    await projects.all();
    await fileHosts?.readCheck();
    await tmuxReferences.readCheck();
    await instances.readCheck();
    await events.readCheck();
    await companionCursors.getLastSequence('__check__');
    await installationIdentity.getIdentity();
    await relayConfig.readCheck();
    await panelLinks.readCheck();
    await panelConnections.readCheck();
    await forjaAddress.readCheck();

    final connection = SshConnectionService(
      credentials: credentials,
      knownHosts: hosts,
      transport: transport ?? const DartSshTransport(),
    );

    final agents = AgentCoordinator(
      connection: connection,
      tmuxReferences: tmuxReferences,
      instanceRepository: instances,
    );

    final companionClient = SshCompanionClient(connection: connection);

    final notifications = NotificationCoordinator(
      repository: events,
      companionClient: companionClient,
      companionCursorRepository: companionCursors,
    );

    final pushService = pushNotificationService ??
        (Platform.isIOS
            ? MethodChannelPushNotificationService()
            : const UnavailablePushNotificationService());
    final pushRelayClient = pushRelay ?? const HttpPushRelayClient();
    // The installation token lives only in the Keychain-backed credential store.
    final pushRelayPairing = PushRelayPairingService(
      client: pushRelayClient,
      credentials: credentials,
      identity: installationIdentity,
    );

    return AgentDeckServices._(
      profiles: profiles,
      projects: projects,
      credentials: credentials,
      knownHosts: hosts,
      tmuxReferences: tmuxReferences,
      instances: instances,
      events: events,
      notifications: notifications,
      connection: connection,
      agents: agents,
      companionCursors: companionCursors,
      companionClient: companionClient,
      installationIdentity: installationIdentity,
      pushRegistrations: pushRegistrations,
      pushService: pushService,
      pushRelayClient: pushRelayClient,
      pushRelayPairing: pushRelayPairing,
      relayConfig: relayConfig,
      pushRegistration: PushRegistrationService(
        push: pushService,
        pairing: pushRelayPairing,
        identity: installationIdentity,
        relayConfig: relayConfig,
        registrations: pushRegistrations,
      ),
      panelSync: PanelSyncService(
        client: panelClient ?? const HttpPanelClient(),
        credentials: credentials,
        connections: panelConnections,
        links: panelLinks,
        servers: profiles,
        projects: projects,
      ),
      transfer: TransferService(
        servers: profiles,
        projects: projects,
        credentials: credentials,
        knownHosts: hosts,
        connection: connection,
      ),
      forja: ForjaService(
        addresses: forjaAddress,
        credentials: credentials,
        connect: forjaApi ??
            (origin, token) => HttpForjaApi(origin: origin, token: token),
      ),
    );
  }

  /// Starts push work that needs the running app: reads a notification tap
  /// that launched the app, registers the APNs token at launch and on every
  /// rotation. Never throws (network/relay problems surface in Settings).
  Future<void> startPushServices() async {
    try {
      final push = pushService;
      if (push is MethodChannelPushNotificationService) await push.initialize();
      if (!_pushReady.isCompleted) _pushReady.complete();
      pushRegistration.start();
    } catch (_) {}
  }

  Future<void> dispose() async {
    await pushRegistration.dispose();
    await notifications.dispose();
    await connection.dispose();
  }
}
